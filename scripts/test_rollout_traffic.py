import unittest

from rollout_traffic import accepted, streams, validate


class Recorder(unittest.TestCase):
    def setUp(self):
        self.records = [
            {
                "route": route,
                "slot": i,
                "start": i / rate,
                "latency": 0.1,
                "ok": True,
                "eventId": f"{route}-{i}",
            }
            for route, rate in streams("internal").items()
            for i in range(2 * rate)
        ]

    def test_on_time(self):
        ids, worst = validate("internal", 2, self.records)
        self.assertEqual((len(ids), worst), (60, 0.1))

    def test_missing(self):
        with self.assertRaises(ValueError):
            validate("internal", 2, self.records[:-1])

    def test_late_burst(self):
        self.records[0]["start"] = 0.1
        with self.assertRaises(ValueError):
            validate("internal", 2, self.records)

    def test_duplicate(self):
        with self.assertRaises(ValueError):
            validate("internal", 2, self.records + self.records[:1])

    def test_partial(self):
        self.assertFalse(accepted("batch", 202, {"accepted": 1, "rejected": [{}]}, None, None))
        self.assertFalse(accepted("beacon", 202, {"accepted": 0, "rejected": []}, None, None))

    def test_timeout_then_success(self):
        with self.assertRaises(ValueError):
            validate("internal", 2, [dict(self.records[0], latency=5.01)] + self.records)


class Qualification(unittest.TestCase):
    def test_shared_context(self):
        from rolling_deployment_acceptance import installation

        with self.assertRaises(ValueError):
            installation({"owner": "abcdefghij", "stack": "production", "namespace": "prod"})

    def test_protocol_and_envelope(self):
        import json
        import tempfile
        from pathlib import Path

        from rollout_fixture import descriptor

        def release(letter):
            return {
                "digest": "gcr.io/tan-ng/kansoku@sha256:" + letter * 64,
                "revision": letter * 40,
                "lock": [726401, 3],
                "readVersions": [3],
                "writeVersion": 3,
                "admissionSha256": "c" * 64,
                "postgresPlanSha256": "d" * 64,
                "clickhousePlanSha256": "e" * 64,
                "server": "/test/" + letter + "/bin/kansoku-server",
            }

        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "fixture.json"
            d = {
                "topology": "replicated",
                "queueVersion": 3,
                "lock": [726401, 3],
                "A": release("a"),
                "B": release("b"),
            }
            path.write_text(json.dumps(d))
            path.chmod(0o600)
            self.assertEqual(descriptor(path), d)
            for damage in (
                {"readVersions": [2]},
                {"lock": None},
                {"writeVersion": 4},
                {"admissionSha256": "f" * 64},
                d["A"],
            ):
                path.write_text(json.dumps(dict(d, B={**d["B"], **damage})))
                with self.assertRaises(ValueError):
                    descriptor(path)
            path.write_text(json.dumps(d))
            path.chmod(0o644)
            with self.assertRaises(ValueError):
                descriptor(path)

    def test_attempts(self):
        from rolling_deployment_acceptance import expected_jobs

        first = expected_jobs("a", "one", "current")
        self.assertEqual(first, expected_jobs("a", "one", "current"))
        self.assertTrue(set(first).isdisjoint(expected_jobs("a", "two", "current")))
        self.assertEqual(list(expected_jobs("a", "one", "postgres-refused").values()), ["failed"])
        self.assertEqual(
            list(expected_jobs("a", "one", "clickhouse-refused").values()), ["succeeded", "failed"]
        )

    def test_exact_logical_rows(self):
        from rolling_deployment_acceptance import reconcile

        d = {"account": "test", "storage": ["one", "two"]}
        records = [{"eventId": "abc", "utc": "2026-01-01", "route": "events"}]
        replica = {
            "account": "test",
            "canonical": ["abc"],
            "dailyPageViews": {"2026-01-01": 1},
            "physical": 2,
        }
        evidence = {
            "queue": 0,
            "archived": 0,
            "drainSeconds": 12,
            "replicas": {"one": replica, "two": replica},
        }
        reconcile(d, records, evidence)
        for damage in (
            {"canonical": ["abc", "abc"]},
            {"dailyPageViews": {"2026-01-01": 2}},
            {"account": "different"},
        ):
            evidence["replicas"]["two"] = {**replica, **damage}
            with self.assertRaises(ValueError):
                reconcile(d, records, evidence)
