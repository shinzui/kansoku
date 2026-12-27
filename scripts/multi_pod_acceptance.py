"""Exercise packaged processes sharing fresh stores. Raw evidence stays private."""

import argparse
import json
import os
import signal
import subprocess
import time
import uuid
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from datetime import UTC, datetime, timedelta
from http.client import HTTPConnection
from types import SimpleNamespace

import clickhouse_buffering_acceptance as buffering
from clickhouse_buffering_acceptance import Case, child, eventually, http
from drain_evidence_fixture import write_evidence
from isolated_clickhouse import free_port
from isolated_postgres import isolated_postgres
from replicated_clickhouse import NativeProxy


def metrics(pod):
    code, body = http(pod.base, "/internal/metrics")
    assert code == 200
    return {
        line.split()[0].removeprefix("kansoku_writer_"): float(line.split()[1])
        for line in body.splitlines()
        if line.startswith("kansoku_writer_") and "{" not in line
    }


def packaged(output=None):
    out = (
        output
        or json.loads(
            subprocess.check_output(
                ["nix", "build", ".#kansoku-server", "--no-link", "--no-write-lock-file", "--json"]
            )
        )[0]["outputs"]["out"]
    )
    return {
        name: out + "/bin/" + name
        for name in ("kansoku-server", "kansoku-admin", "kansoku-migrate", "kansoku-ch-migrate")
    }


class Fleet(Case):
    @contextmanager
    def stores(self):
        direct = self.family == "direct"
        try:
            with (
                buffering.fixture(direct=direct) as fixture,
                isolated_postgres(self.root / "pg") as env,
                ExitStack() as stack,
            ):
                self.data, self.query, _, self.lifecycle = fixture
                self.env, self.stack, self.pods, self.expected = env, stack, [], {}
                self.run([self.binaries["kansoku-migrate"], "up"], env)
                self.ids = self.migrate(self.data, self.query, env, direct)
                admin_proxy = stack.enter_context(NativeProxy(self.data["nativePorts"]))
                env.update(
                    KANSOKU_CLICKHOUSE_HOST="127.0.0.1",
                    CLICKHOUSE_TCP_PORT=str(admin_proxy.port),
                    KANSOKU_QUEUE_NAME="fleet",
                    KANSOKU_QUEUE_POLL_INTERVAL_SEC="1",
                    KANSOKU_READY_MAX_FLUSH_AGE_SEC="2",
                    OTEL_TRACES_EXPORTER="none",
                )
                if self.scenario != "load":
                    env.update(
                        KANSOKU_WRITER_ADAPTER_BATCH="1",
                        KANSOKU_WRITER_MAX_BATCH="1",
                        KANSOKU_WRITER_MAX_LATENCY_MS="50",
                    )
                self.keys = {
                    (account, kind): self.run(
                        [self.binaries["kansoku-server"], "issue-key", "--kind", kind, "--account", account],
                        env,
                    )
                    .strip()
                    .splitlines()[1]
                    for account in ("first", "second")
                    for kind in ("write", "service")
                }
                yield self
                self.check_children()
            self.report["status"] = "passed"
        finally:
            (self.root / "report.private.json").write_text(json.dumps(self.report, indent=2))

    def start(self, binary=None, configure=None):
        proxy = self.stack.enter_context(NativeProxy(self.data["nativePorts"]))
        if configure:
            configure(proxy)
        port = free_port()
        name = "pod-" + str(len(self.pods))
        env = dict(self.env, KANSOKU_SERVER_PORT=str(port), CLICKHOUSE_TCP_PORT=str(proxy.port))
        process = self.stack.enter_context(
            child([binary or self.binaries["kansoku-server"]], env, self.root, name)
        )
        pod = SimpleNamespace(
            base=f"http://127.0.0.1:{port}", proxy=proxy, process=process, name=name, retired=False
        )
        self.pods.append(pod)
        return pod

    def check_children(self):
        for pod in self.pods:
            assert pod.retired or pod.process.poll() is None, pod.name + " exited unexpectedly"
        return True

    def ready(self, *pods):
        for pod in pods:
            eventually(
                lambda pod=pod: self.check_children() and http(pod.base, "/health/ready")[0] == 200, pod.name
            )
            self.health(pod.base)

    def payload(self):
        now = datetime.now(UTC).isoformat()
        return {
            "eventId": uuid.uuid4().hex,
            "eventName": "page_view",
            "source": "web",
            "sourceService": "fleet",
            "occurredAt": now,
            "receivedAt": now,
            "userId": "test",
            "properties": {"url": "https://example.test/"},
            "context": {},
        }

    def send(self, pod, event=None, account="first"):
        event = event or self.payload()
        code, body = http(pod.base, "/v1/events", event, self.keys[account, "write"])
        assert code == 202, (code, body)
        self.expected[account, event["eventId"]] = event
        return event

    def reconcile(self):
        start = time.monotonic()
        eventually(
            lambda: self.check_children() and self.pg("SELECT count(*) FROM pgmq.q_fleet") == "0",
            "drain",
            120,
        )
        assert self.pg("SELECT count(*) FROM pgmq.a_fleet") == "0"
        pairs = sorted(self.expected)
        assert pairs and self.pg(
            "SELECT account_id,event_id FROM kansoku.accepted_events WHERE erased_at IS NULL ORDER BY 1,2"
        ).splitlines() == ["|".join(pair) for pair in pairs]
        counts = Counter((a, e["occurredAt"][:10], e["eventName"]) for (a, _), e in self.expected.items())
        for i, server in enumerate(self.ids):

            def complete(i=i):
                canonical = self.query(
                    i, "SELECT account_id,event_id FROM analytics.events_canonical ORDER BY 1,2"
                )
                totals = self.query(
                    i,
                    "SELECT account_id,day,event_name,uniqExactMerge(events) AS n FROM analytics.daily_event_counts GROUP BY 1,2,3",
                )
                return [(r["account_id"], r["event_id"]) for r in canonical] == pairs and {
                    (r["account_id"], r["day"], r["event_name"]): int(r["n"]) for r in totals
                } == counts

            eventually(complete, "canonical pairs and daily counts", max(0.1, start + 120 - time.monotonic()))
            physical = self.query(i, "SELECT count() AS n FROM analytics.events_raw")[0]["n"]
            self.report["observations"].append(
                {
                    "server": server,
                    "physical": physical,
                    "logical": len(pairs),
                    "drainSeconds": time.monotonic() - start,
                }
            )
        self.report["accepted"] = pairs

    @contextmanager
    def blocked(self):
        paused = []
        try:
            for i in range(2):
                self.query(i, "SYSTEM STOP FETCHES analytics.events_raw")
                paused.append(i)
            yield
        finally:
            for i in paused:
                self.query(i, "SYSTEM START FETCHES analytics.events_raw")

    def load(self, n):
        pods = [self.start() for _ in range(n)]
        self.ready(*pods)
        samples = self.report["samples"] = []
        began = time.monotonic()

        def sample():
            depth, leased, age = self.pg("""SELECT count(*),count(*) FILTER (WHERE vt>now()),
                coalesce(extract(epoch FROM now()-min(enqueued_at)),0) FROM pgmq.q_fleet""").split("|")
            samples.append(
                {
                    "seconds": time.monotonic() - began,
                    "depth": int(depth),
                    "leased": int(leased),
                    "age": float(age),
                    "writers": [metrics(p) for p in pods],
                }
            )
            assert int(leased) <= n * 11003
            for writer in samples[-1]["writers"]:
                assert writer["breaker_state"] == writer["insert_failures_total"] == 0

        def burst(i):
            events = [self.payload() for _ in range(500)]
            result = http(pods[i % n].base, "/v1/batch", events, self.keys["first", "write"])
            assert result == (202, {"accepted": 500, "rejected": []}), result
            for event in events:
                self.expected["first", event["eventId"]] = event

        with ThreadPoolExecutor(12) as workers:
            pending = []
            self.report.update(processes=n, rate=50, duration=300)
            for slot in range(15000):
                time.sleep(max(0, began + slot / 50 - time.monotonic()))
                pending.append(workers.submit(self.send, pods[slot % n]))
                if slot % 25 == 0:
                    pending.append(workers.submit(sample))
            for task in pending:
                task.result()
            sample()
            depths = [min(samples, key=lambda r: abs(r["seconds"] - t))["depth"] for t in range(60, 301, 60)]
            self.report["minuteDepths"] = depths
            self.reconcile()
            sample()
            print("load", n, depths, samples[-1], flush=True)
            if n == 3:
                before = [p.proxy.insert_submissions for p in pods]
                contention = sum(metrics(p)["contention_total"] for p in pods)
                with self.blocked():
                    requests = [workers.submit(burst, i) for i in range(48)]

                    def contending():
                        sample()
                        return (
                            sum(w["contention_total"] for w in samples[-1]["writers"]) > contention
                            and samples[-1]["leased"] >= 15000
                        )

                    eventually(contending, "forced burst contention", 14)
                for r in requests:
                    r.result()
                self.reconcile()
                assert all(p.proxy.insert_submissions > prior for p, prior in zip(pods, before))
            sample()
            assert all(w["batches_total"] == w["batch_flush_seconds_count"] for w in samples[-1]["writers"])
            self.report["peakLeased"] = max(s["leased"] for s in samples)
            self.report["submissions"] = [p.proxy.insert_submissions for p in pods]
            self.report["batchTimings"] = [
                [
                    (
                        s["seconds"],
                        w["batches_total"],
                        w["batch_flush_seconds_count"],
                        w["events_written_total"],
                    )
                    for s in samples
                    for w in [s["writers"][i]]
                ]
                for i in range(n)
            ]
            if n > 1:
                assert not all(a < b for a, b in zip(depths[-4:], depths[-3:])), depths

    def read(self, pod, account="first"):
        today = datetime.now(UTC).date()
        return http(
            pod.base,
            f"/metrics/events?from={today - timedelta(days=1)}&to={today + timedelta(days=1)}",
            bearer=self.keys[account, "service"],
            timeout=10,
        )

    def totals(self, pods):
        for pod in pods:
            for account in ("first", "second"):
                code, body = self.read(pod, account)
                assert code == 200, (code, body)
                assert sum(p["value"] for p in body["points"]) == sum(
                    a == account for a, _ in self.expected
                ), body

    def retire(self, pod, abrupt=False, since=None):
        begin = since or time.monotonic()
        if not since:
            assert pod.process.poll() is None
            pod.process.send_signal(signal.SIGKILL if abrupt else signal.SIGTERM)
        assert pod.process.wait(timeout=65) == (-signal.SIGKILL if abrupt else 0)
        elapsed = time.monotonic() - begin
        assert elapsed < 60
        pod.retired = True
        pod.proxy.close()
        self.report["observations"].append({"retired": pod.name, "abrupt": abrupt, "seconds": elapsed})

    def lock(self):
        return self.pg("""SELECT pid FROM pg_locks WHERE locktype='advisory' AND classid=726401
            AND objid=3 AND objsubid=2 AND granted AND mode='ExclusiveLock'
            AND database=(SELECT oid FROM pg_database WHERE datname=current_database())""")

    def disconnect(self):
        pid = self.lock()
        assert pid.isdecimal() and self.pg("SHOW data_directory") == self.env["KANSOKU_OWNED_POSTGRES_ROOT"]
        assert (
            self.pg(
                f"SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE pid={pid} AND datname=current_database()"
            )
            == "t"
        )
        eventually(lambda: pid not in self.lock().splitlines(), "reservation released", 5)

    def visible(self, event):
        return all(
            int(
                self.query(
                    i,
                    "SELECT count() AS n FROM analytics.events_raw WHERE event_id='" + event["eventId"] + "'",
                )[0]["n"]
            )
            > 0
            for i in range(len(self.ids))
        )

    def handoff(self):
        a = self.start()
        self.ready(a)
        self.send(a)
        self.reconcile()
        b = self.start()
        self.ready(b)
        with self.blocked():
            before = [p.proxy.insert_submissions for p in (a, b)]
            self.send(a)
            eventually(lambda: sum(p.proxy.insert_submissions for p in (a, b)) > sum(before), "holder")
            holder, idle = (a, b) if a.proxy.insert_submissions > before[0] else (b, a)
            eventually(
                lambda: http(holder.base, "/health/pipeline")[1].get("check") == "writer_flush_stale",
                "local stall",
                9,
            )
            self.health(idle.base, pipeline=200)
            for _ in range(6):
                self.send(idle)
                time.sleep(0.4)
                if metrics(idle)["contention_total"]:
                    break
            assert metrics(idle)["contention_total"]
            since = time.monotonic()
            idle.process.terminate()
            self.send(holder)
        self.retire(idle, since=since)
        self.reconcile()
        peer = self.start()
        self.ready(peer)
        with self.blocked():
            before = holder.proxy.insert_submissions, peer.proxy.insert_submissions
            self.send(peer)
            eventually(lambda: self.lock(), "reservation", 5)
            eventually(
                lambda: holder.proxy.insert_submissions + peer.proxy.insert_submissions > sum(before),
                "insert",
                5,
            )
            if peer.proxy.insert_submissions > before[1]:
                holder, peer = peer, holder
            since = time.monotonic()
            holder.process.terminate()
            self.send(peer)
        self.retire(holder, since=since)
        self.reconcile()
        replacement = self.start()
        self.ready(replacement)
        self.inflight(peer, replacement)
        self.reconcile()

    def inflight(self, retiring, peer):
        # Keep the last byte of an admitted body back until the writer exits.
        body = self.payload()
        payload = json.dumps(body).encode()
        conn = HTTPConnection(retiring.base.split("//")[1], timeout=60)
        try:
            conn.putrequest("POST", "/v1/events")
            conn.putheader("Content-Type", "application/json")
            conn.putheader("X-Api-Key", self.keys["first", "write"])
            conn.putheader("Content-Length", str(len(payload)))
            conn.endheaders(payload[:-1])
            eventually(
                lambda: (
                    self.pg(
                        "SELECT count(*) FROM pg_locks WHERE locktype='advisory' AND classid=726401 AND objid=1 AND granted"
                    )
                    == "1"
                ),
                "HTTP admission",
                5,
            )
            begin = time.monotonic()
            retiring.process.terminate()
            self.send(peer)
            log = self.root / (retiring.name + ".private.log")
            eventually(lambda: "kansoku writer stopped" in log.read_text(), "writer drain", 40)
            conn.send(payload[-1:])
            response = conn.getresponse()
            assert response.status == 202 and json.load(response)["accepted"] == 1
            self.expected["first", body["eventId"]] = body
            self.retire(retiring, since=begin)
            eventually(lambda: self.visible(body), "peer delivery", 10)
        finally:
            conn.close()

    def admission(self, pods):
        a, b = pods
        event = self.payload()
        with ThreadPoolExecutor(2) as pool:
            list(pool.map(lambda p: self.send(p, event), pods))
        key = self.keys["first", "write"]
        where = " WHERE message->'event'->>'eventId'='" + event["eventId"] + "'"
        assert self.pg("SELECT count(*) FROM pgmq.q_fleet" + where) == "1"
        assert (
            self.pg("SELECT count(*) FROM kansoku.accepted_events WHERE event_id='" + event["eventId"] + "'")
            == "1"
        )
        changed = dict(event, properties={"url": "https://example.test/changed"})
        code, problem = http(b.base, "/v1/events", changed, key)
        assert code == 400 and "event_id_conflict" in json.dumps(problem), problem
        code, result = http(a.base, "/v1/batch", [event, changed], key)
        assert code == 202 and result["accepted"] == 1 and [r["index"] for r in result["rejected"]] == [1], (
            result
        )
        assert http(b.base, "/v1/beacon", {"writeKey": key, "batch": [event]}) == (
            202,
            {"accepted": 1, "rejected": []},
        )
        assert self.pg("SELECT count(*) FROM pgmq.q_fleet" + where) == "1"
        self.send(b, event, "second")
        self.send(a)
        self.send(b)

    def lost_reply(self, pods, session=False):
        event = self.payload()
        for pod in pods:
            pod.proxy.reply_marker = event["eventId"].encode()
        self.send(pods[0], event)
        eventually(lambda: any(p.proxy.seen.is_set() for p in pods), "held native reply", 12)
        holder = next(p for p in pods if p.proxy.seen.is_set())
        peer = next(p for p in pods if p != holder)
        eventually(lambda: self.visible(event), "confirmed insert", 10)
        assert bool(self.lock()) == (len(self.ids) == 2)
        if session:
            self.disconnect()
            holder.proxy.drop.set()
            assert holder.proxy.dropped.wait(3)
        else:
            self.retire(holder, abrupt=True)
            pods.remove(holder)
        eventually(lambda: not self.lock(), "release after lost reply", 5)
        new = self.send(peer)
        eventually(lambda: self.visible(new), "healthy takeover", 10)
        self.reconcile()
        return pods

    def faults(self):
        pods = [self.start(), self.start()]
        self.ready(*pods)
        for p in pods:
            p.proxy.outage.set()
        self.admission(pods)
        eventually(lambda: any(metrics(p)["breaker_state"] for p in pods), "unavailable")
        for p in pods:
            self.health(p.base, pipeline=503)
        victim = next(p for p in pods if metrics(p)["breaker_state"])
        self.retire(victim, abrupt=True)
        pods.remove(victim)
        self.send(pods[0])
        pods[0].proxy.outage.clear()
        self.reconcile()
        pods.append(self.start())
        self.ready(*pods)
        self.totals(pods)
        pods.append(self.start())
        self.ready(*pods)
        self.lost_reply(pods)
        if len(self.ids) == 2:
            self.lost_reply(pods, session=True)
            with self.blocked():
                before = [p.proxy.insert_submissions for p in pods]
                self.send(pods[0])
                eventually(
                    lambda: sum(p.proxy.insert_submissions for p in pods) > sum(before), "native in flight", 5
                )
                eventually(
                    lambda: any(
                        int(
                            self.query(
                                i,
                                "SELECT count() AS n FROM system.processes WHERE query_kind='Insert' AND position(query,'events_raw')>0",
                            )[0]["n"]
                        )
                        for i in range(2)
                    ),
                    "quorum in flight",
                    5,
                )
                self.disconnect()
                for _ in range(6):
                    self.send(pods[1])
                    time.sleep(0.45)
                    if all(p.proxy.insert_submissions > n for p, n in zip(pods, before)):
                        break
                assert all(p.proxy.insert_submissions > n for p, n in zip(pods, before))
                assert int(self.pg("SELECT count(*) FROM pgmq.q_fleet")) >= 2
            self.reconcile()
        self.maintenance(pods)
        self.totals(pods)

    def drained(self, owner):
        self.pg("SELECT pg_advisory_lock(726401,1)")
        for i, server in enumerate(self.ids):

            def quiet(i=i, server=server):
                row = self.query(
                    i,
                    """SELECT toString(serverUUID()) AS id,
                    (SELECT count() FROM system.processes WHERE query_kind='Insert' AND position(query,'events_raw')>0) AS active,
                    (SELECT count() FROM system.mutations WHERE database='analytics' AND NOT is_done) AS mutations""",
                )[0]
                assert row["id"] == server
                return int(row["active"]) == int(row["mutations"]) == 0

            eventually(quiet, "native drain")
        path = self.root / (uuid.uuid4().hex + ".private")
        env = write_evidence(
            path,
            self.env,
            owner,
            "Owned submitters fenced, exclusive traffic barrier acquired and every native endpoint checked for inserts and mutations. No schedules exist.",
            servers=self.ids,
            owned_fixture=self.data,
        )
        return path, env

    def maintenance(self, pods):
        cli = self.binaries["kansoku-ch-migrate"]
        audit = [
            "--expect-target",
            self.env["KANSOKU_CH_MIGRATION_TARGET"],
            "--actor",
            "fleet",
            "--reason",
            "owned stores",
            "--json",
        ]
        self.send(pods[0])
        begin = json.loads(self.run([cli, "maintenance", "begin", *audit], self.env))
        session = begin["result"]["id"]
        for iteration in range(2):
            before = [p.proxy.insert_submissions for p in pods]
            for p in pods:
                self.health(p.base)
                for code, body in (
                    self.read(p),
                    http(p.base, "/v1/events", self.payload(), self.keys["first", "write"]),
                ):
                    assert code == 503 and body["code"] == "maintenance_unavailable"
            time.sleep(1)
            assert before == [p.proxy.insert_submissions for p in pods]
            if not iteration:
                self.retire(pods.pop(), abrupt=True)
                pods.append(self.start())
                self.ready(*pods)
        evidence, selected = self.drained({"kind": "migration-session", "id": session, "predecessor": 0})
        selected["KANSOKU_CH_MIGRATION_SESSION"] = session
        self.run(
            [
                cli,
                "--drain-evidence",
                str(evidence),
                "--predecessor",
                "0",
                "maintenance",
                "finish",
                "--quiescent",
                "--evidence",
                str(self.root),
                *audit,
            ],
            selected,
        )
        self.send(pods[1])
        self.reconcile()
        admin = self.binaries["kansoku-admin"]
        for takeover in (False, True):
            for p in pods:
                p.proxy.outage.set()
            time.sleep(0.3)
            # The second event must pass the previously applied cutoff and
            # expire at the next job's cutoff, otherwise no insert can fail.
            old = datetime.now(UTC) - timedelta(days=1 if takeover else 2)
            expired = self.send(pods[0], dict(self.payload(), occurredAt=old.isoformat()))
            eventually(lambda: any(metrics(p)["breaker_state"] for p in pods), "retained batch")
            victim = next(p for p in pods if metrics(p)["breaker_state"])
            self.send(pods[1])
            env = dict(self.env, KANSOKU_EVENTS_RETENTION_DAYS="1")
            job = json.loads(self.run([admin, "apply-retention", "--prepare"], env))["job_id"]
            if takeover:
                self.retire(victim, abrupt=True)
                pods.remove(victim)
            attempt = json.loads(self.run([admin, "job-status", "--id", job], env))["next_attempt"]
            evidence, selected = self.drained({"kind": "data-job", "id": job, "attempt": attempt})
            self.run(
                [admin, "resume-job", "--id", job, "--confirm", "--drain-evidence", str(evidence)],
                dict(selected, KANSOKU_EVENTS_RETENTION_DAYS="1"),
            )
            del self.expected["first", expired["eventId"]]
            for p in pods:
                p.proxy.outage.clear()
            eventually(lambda: all(metrics(p)["breaker_state"] == 0 for p in pods), "post-retention retry")
            self.reconcile()
            assert not any(
                int(
                    self.query(
                        i,
                        "SELECT count() AS n FROM analytics.events_raw WHERE event_id='"
                        + expired["eventId"]
                        + "'",
                    )[0]["n"]
                )
                for i in range(len(self.ids))
            )

    def mixed(self, desc):
        def hold(proxy):
            proxy.client_marker = b"INSERT INTO events_raw"
            proxy.client_hold.set()

        def lease(event):
            row = self.pg(
                "SELECT msg_id,read_ct,vt FROM pgmq.q_fleet WHERE message->'event'->>'eventId'='"
                + event["eventId"]
                + "'"
            ).split("|")
            assert len(row) == 3
            return int(row[0]), int(row[1]), row[2]

        self.report["pair"] = [desc[x]["digest"] for x in "AB"]
        for x, y in ("AB", "BA"):
            producer = self.start(desc[x]["server"], hold)
            self.ready(producer)
            event = self.send(producer)
            assert producer.proxy.client_seen.wait(15)
            first = lease(event)
            assert first[1] == 1
            self.retire(producer, abrupt=True)
            assert producer.proxy.idle.wait(3)
            for i in range(len(self.ids)):
                assert (
                    int(
                        self.query(
                            i,
                            "SELECT count() AS n FROM analytics.events_raw WHERE event_id='"
                            + event["eventId"]
                            + "'",
                        )[0]["n"]
                    )
                    == 0
                )

            def arm(proxy, event=event):
                proxy.reply_marker = event["eventId"].encode()

            consumer = self.start(desc[y]["server"], arm)
            self.ready(consumer)
            assert consumer.proxy.seen.wait(90)
            second = lease(event)
            assert first[0] == second[0] and second[1] > first[1], (first, second)
            eventually(lambda event=event: self.visible(event), "replicated held insert", 10)
            consumer.proxy.drop.set()
            assert consumer.proxy.dropped.wait(3)
            self.reconcile()
            assert consumer.proxy.insert_submissions >= 2
            self.report["observations"].append({"direction": x + y, "leases": [first, second]})
            self.retire(consumer)
        a, b = (self.start(desc[x]["server"]) for x in "AB")
        self.ready(a, b)
        for p in (a, b):
            p.proxy.outage.set()
        self.admission([a, b])
        for p in (a, b):
            p.proxy.outage.clear()
        self.reconcile()
        self.totals([a, b])
        self.send(a)
        self.retire(a)
        self.send(b)
        a = self.start(desc["A"]["server"])
        self.ready(a)
        self.send(b)
        self.retire(b)
        self.send(a)
        self.reconcile()
        self.totals([a])

    def checks(self):
        from clickhouse_migrations_acceptance import FaultProxy
        from test_support import execute

        def verify(env, passed):
            result = execute(
                [self.binaries["kansoku-ch-migrate"], "deployment-check", "--json"], env=env, timeout=60
            )
            report = json.loads(result.stdout)
            assert report["schemaVersion"] == 1 and (result.returncode == 0) == passed, report
            assert (report["verdict"] == "current") == passed, report
            if passed:
                assert sorted(report["observedIds"]) == sorted(self.ids)
            self.report["observations"].append(report)

        self.pg("""CREATE TABLE fence_changes(t timestamptz);
                   CREATE FUNCTION observed() RETURNS trigger LANGUAGE plpgsql AS $$
                   BEGIN INSERT INTO fence_changes VALUES(clock_timestamp()); RETURN NULL; END $$;
                   CREATE TRIGGER watch AFTER INSERT OR UPDATE OR DELETE ON kansoku.maintenance_fence
                   FOR EACH STATEMENT EXECUTE FUNCTION observed()""")
        snapshot = """SELECT md5(string_agg(row_to_json(t)::text,',' ORDER BY id)) FROM kansoku.clickhouse_migration_sessions t"""
        before = self.pg(snapshot)
        verify(self.env, True)
        verify(dict(self.env, KANSOKU_CH_MIGRATION_TARGET="kansoku/foreign"), False)
        with subprocess.Popen(
            ["psql", "-XAt", "-v", "ON_ERROR_STOP=1"],
            env=self.env,
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            text=True,
        ) as proc:
            (self.root / "admin.pid").write_text(str(proc.pid))
            proc.stdin.write("SELECT pg_advisory_lock(726401,2);\n")
            proc.stdin.flush()
            eventually(
                lambda: (
                    self.pg("SELECT count(*) FROM pg_locks WHERE classid=726401 AND objid=2 AND granted")
                    == "1"
                ),
                "administrator",
            )
            verify(self.env, False)
            proc.stdin.close()
            assert proc.wait(timeout=5) == 0
        verify(self.env, True)
        if len(self.ids) > 1:
            for fault in ("pinned", "divergent", "truncated"):
                proxy = FaultProxy(self.data["endpoint"])
                seen = []

                def intercept(body, payload, seen=seen, fault=fault, proxy=proxy):
                    if b" AS replica_id" not in body:
                        return payload
                    rows = payload.splitlines()
                    seen.append(json.loads(rows[0])["replica_id"])
                    if fault == "pinned":
                        # Only the explicit ledger SELECT is pinned. Toolkit probes still alternate.
                        if not hasattr(proxy, "held_result"):
                            proxy.held_result = payload
                        return proxy.held_result
                    if fault == "truncated":
                        return b"\n".join(rows[:-1]) + b"\n"
                    if seen[-1] != seen[0]:
                        row = json.loads(rows[0])
                        row["event"] += " "
                        rows[0] = json.dumps(row).encode()
                    return b"\n".join(rows) + b"\n"

                proxy.transform = intercept
                try:
                    verify(dict(self.env, KANSOKU_CH_MIGRATION_ENDPOINT=proxy.endpoint), False)
                    assert seen and (fault == "truncated" or len(set(seen)) == 2), (fault, seen)
                    assert proxy.application_count() == 0
                finally:
                    proxy.close()
        assert self.pg(snapshot) == before and self.pg("SELECT count(*) FROM fence_changes") == "0"
        pg = [self.binaries["kansoku-migrate"], "verify", "--json"]
        assert json.loads(self.run(pg, self.env))
        # No serving clients on these disposable stores. Restore the exact
        # snapshot between fault cases, never run up against altered history.
        self.pg("CREATE TABLE saved_history AS TABLE pgmigrate.migrations")
        for damage in [
            "DELETE FROM pgmigrate.migrations WHERE component='kansoku' AND position=(SELECT max(position) FROM pgmigrate.migrations WHERE component='kansoku')",
            "DELETE FROM pgmigrate.migrations WHERE component='pgmq'",
            "UPDATE pgmigrate.migrations SET checksum=decode(repeat('a',64),'hex')",
            "UPDATE pgmigrate.migrations SET status='failed',transaction_mode='nontransactional',error='test'",
        ]:
            self.pg(damage)
            result = execute(pg, env=self.env, timeout=20)
            assert result.returncode and json.loads(result.stdout), damage
            self.pg(
                "BEGIN; DELETE FROM pgmigrate.migrations; INSERT INTO pgmigrate.migrations SELECT * FROM saved_history; COMMIT"
            )
        assert json.loads(self.run(pg, self.env))

    def overlap(self, a, b, baseline=False):
        with self.blocked():
            start = time.monotonic()
            self.send(a)
            eventually(
                lambda: a.proxy.insert_submissions + b.proxy.insert_submissions == 1, "first submission", 5
            )
            first, other = (a, b) if a.proxy.insert_submissions else (b, a)
            for _ in range(6):
                self.send(other)
                time.sleep(0.35)
                m = metrics(other)
                if other.proxy.insert_submissions if baseline else m["contention_total"] > 0:
                    break
            assert int(self.pg("SELECT count(*) FROM pgmq.q_fleet WHERE read_ct > 0")) >= 2
            if baseline:
                eventually(lambda: metrics(other)["breaker_state"] == 2, "uncoordinated rejection", 5)
            else:
                assert metrics(other)["contention_total"] > 0 and other.proxy.insert_submissions == 0
                assert first.proxy.insert_submissions == 1
                for p in (a, b):
                    assert metrics(p)["insert_failures_total"] == metrics(p)["breaker_state"] == 0
            assert time.monotonic() - start < 18
            print("overlap", [(p.name, p.proxy.insert_submissions, metrics(p)) for p in (a, b)], flush=True)
        self.reconcile()
        assert all(p.proxy.insert_submissions for p in (a, b))


def main():
    os.umask(0o077)
    signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(SystemExit("interrupted")))
    parser = argparse.ArgumentParser()
    parser.add_argument("--case", choices=["smoke", "load", "handoff", "faults", "checks", "mixed-version"])
    parser.add_argument("--fixture")
    parser.add_argument("--package-output", help="Already built immutable Nix output")
    parser.add_argument("--production-fixture", action="store_true")
    args = parser.parse_args()
    if args.production_fixture:
        import apple_clickhouse_fixture as apple

        buffering.fixture, buffering.IMAGE, buffering.VERSION = apple.fixture, apple.IMAGE, apple.VERSION
    if (args.case == "mixed-version") != bool(args.fixture):
        parser.error("--fixture must be specified only with --case mixed-version")
    if args.case == "mixed-version":
        from rollout_fixture import descriptor

        try:
            desc = descriptor(args.fixture)
        except (ValueError, KeyError) as exc:
            parser.error(str(exc))
        binaries = {
            name: desc["A"]["server"].removesuffix("kansoku-server") + name
            for name in ("kansoku-server", "kansoku-migrate", "kansoku-ch-migrate", "kansoku-admin")
        }
        with Fleet(True, binaries, desc["topology"], args.case).stores() as f:
            f.mixed(desc)
        print("Mixed-version lease handoff passed in both directions")
        return
    binaries = packaged(args.package_output)
    if args.case == "checks":
        for family in ("direct", "replicated"):
            with Fleet(True, binaries, family, "checks").stores() as f:
                f.checks()
        print("Online inspection passed on both topologies")
        return
    if args.case == "load":
        for n in range(1, 4):
            with Fleet(True, binaries, "replicated", args.case).stores() as f:
                f.load(n)
        print("Multi-pod load passed for 1, 2 and 3 writers")
        return
    if args.case in ("smoke", "handoff", None):
        with Fleet(True, binaries, "replicated", args.case or "handoff").stores() as f:
            if args.case == "smoke":
                a, b = f.start(), f.start()
                f.ready(a, b)
                f.overlap(a, b)
            else:
                f.handoff()
    if args.case in ("faults", None):

        def exercise(family):
            with Fleet(True, binaries, family, "faults").stores() as f:
                f.faults()

        with ThreadPoolExecutor(2) as workers:
            list(workers.map(exercise, ("direct", "replicated")))
    print("Multi-pod acceptance passed:", args.case or "direct and replicated, zero skipped")


if __name__ == "__main__":
    main()
