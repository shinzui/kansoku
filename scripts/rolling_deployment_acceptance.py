"""Record real traffic during an operator-driven run on a dedicated test stack.

This client does not apply a stack, edit a deployment or evict pods. The operator
owns those steps. Require its independent observations alongside client traces.
"""

import argparse
import hashlib
import itertools
import json
import os
import re
import subprocess
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, date, datetime
from pathlib import Path

from rollout_fixture import descriptor, private_file, require
from rollout_traffic import validate

OWNER = "kansoku.io/qualification"
CHECKS = ("current", "postgres-refused", "clickhouse-refused")
SCENARIOS = ("refused", "unready", "upgrade", "rollback", "partial-rollback", "drain")


def installation(d):
    owner = d["owner"]
    name = "qualification-" + owner
    require(
        re.fullmatch("[a-z0-9]{10,16}", owner)
        and d["stack"] == d["namespace"] == name
        and d["target"] == "kansoku/" + name
        and re.fullmatch(f"gke_{name}_[a-z0-9-]+_{name}", d["context"])
        and re.fullmatch(f"https://{name}[.][a-z0-9.-]+", d["public"])
        and re.fullmatch("[a-z0-9-]{8,64}", d["run"])
        and len(set(d["nodes"])) >= 3
        and d["drainNode"] in d["nodes"]
        and len(set(d["storage"])) == (2 if d["topology"] == "replicated" else 1)
        and re.fullmatch(r"/metrics/events\?from=\d{4}-\d\d-\d\d&to=\d{4}-\d\d-\d\d", d["readPath"])
        and d["expected"]["points"],
        "Missing ownership or dedicated installation",
    )
    start, end = re.findall(r"\d{4}-\d\d-\d\d", d["readPath"])
    require(
        date.fromisoformat(start) < date.fromisoformat(end) <= datetime.now(UTC).date(),
        "Expected a closed historical interval",
    )
    return name


class Observer:
    def __init__(self, d):
        self.d = d
        self.ns = installation(d)
        self.command = ["kubectl", "--context", d["context"], "--namespace", self.ns]

    def get(self, *args):
        return json.loads(subprocess.check_output(self.command + ["get", *args, "-o", "json"], timeout=10))

    def own(self, obj):
        require(obj["metadata"]["labels"].get(OWNER) == self.d["owner"], "Unowned resource")

    def preflight(self):
        d = self.d
        self.own(self.get("namespace", self.ns))
        self.own(self.get("deployment", "kansoku-server"))
        self.own(self.get("service", "kansoku"))
        ingress = self.get("ingress", "kansoku")
        self.own(ingress)
        require(
            ["https://" + rule["host"] for rule in ingress["spec"]["rules"]] == [d["public"]],
            "Unexpected public host",
        )
        targets = self.get("configmap", "qualification-target")
        self.own(targets)
        for key in ["target", "run", "stack", "public", "topology", "ledgerId"]:
            require(targets["data"][key] == d[key], "Wrong installation identity")
        require(sorted(json.loads(targets["data"]["storage"])) == sorted(d["storage"]), "Wrong storage")
        nodes = self.get("nodes")["items"]
        require(set(d["nodes"]) == {n["metadata"]["name"] for n in nodes}, "Unexpected node pool")
        for node in nodes:
            self.own(node)
            require(
                not node["spec"].get("unschedulable")
                and any(c["type"] == "Ready" and c["status"] == "True" for c in node["status"]["conditions"]),
                "Node unavailable",
            )
        client = self.get("pod", "qualification-client")
        self.own(client)
        require(
            client["spec"]["nodeName"] in d["nodes"] and client["spec"]["nodeName"] != d["drainNode"],
            "Unsafe client placement",
        )
        for pod in json.loads(
            subprocess.check_output(
                self.command[:3]
                + ["get", "pods", "-A", "--field-selector", "spec.nodeName=" + d["drainNode"], "-o", "json"],
                timeout=10,
            )
        )["items"]:
            if any(o["kind"] == "DaemonSet" for o in pod["metadata"].get("ownerReferences", [])):
                continue
            self.own(pod)
            require(pod["metadata"]["namespace"] == self.ns, "Unrelated pod on drain node")

    def sample(self):
        pods = self.get("pods", "-l", "app=kansoku-server")["items"]
        ready = {}
        starting = []
        for pod in pods:
            self.own(pod)
            spec = pod["spec"]
            if "nodeName" not in spec:
                continue
            image = spec["containers"][0]["image"]
            require(image in [self.d[k]["digest"] for k in ("A", "B") if k in self.d], "Unexpected image")
            conditions = {c["type"]: c["status"] for c in pod["status"].get("conditions", [])}
            if conditions.get("Ready") != "True":
                starting.append(image)
            if conditions.get("Ready") == "True" and "deletionTimestamp" not in pod["metadata"]:
                require(
                    conditions.get("cloud.google.com/load-balancer-neg-ready") == "True",
                    "Missing public gate",
                )
                ready[pod["metadata"]["uid"]] = [image, spec["nodeName"]]
        slices = self.get("endpointslices", "-l", "kubernetes.io/service-name=kansoku")["items"]
        serving = {
            e["targetRef"]["uid"]
            for s in slices
            for e in s.get("endpoints", [])
            if e["conditions"].get("ready") and not e["conditions"].get("terminating")
        }
        require(serving.intersection(ready), "No ready endpoint")
        jobs = {}
        for job in self.get("jobs")["items"]:
            self.own(job)
            jobs[job["metadata"]["name"]] = job.get("status", {})
        return {
            "time": time.time(),
            "starting": starting,
            "endpoints": {k: v for k, v in ready.items() if k in serving},
            "jobs": jobs,
        }

    def record(self, side, seconds, out, key):
        code = Path(__file__).with_name("rollout_traffic.py").read_text()
        env = dict(os.environ)
        env.pop("KANSOKU_TEST_SERVICE_TOKEN", None)
        if side == "internal":
            cmd = self.command + ["exec", "-i", "qualification-client", "--", "python3", "-"]
            base = f"http://kansoku.{self.ns}.svc.cluster.local:8080"
        else:
            cmd = ["python3", "-"]
            env["KANSOKU_TEST_WRITE_KEY"] = key
            base = self.d["public"]
        with out.open("x") as stream:
            subprocess.run(
                cmd + [side, base, str(seconds), self.d["readPath"], json.dumps(self.d["expected"])],
                input=code,
                text=True,
                env=env,
                stdout=stream,
                timeout=seconds + 30,
                check=True,
            )
        return json.loads(out.read_text())


def reconcile(d, records, report):
    expected = sorted(r["eventId"] for r in records if r["route"] != "read")
    require(len(set(expected)) == len(expected), "Repeated identity")
    totals = Counter(r["utc"][:10] for r in records if r["route"] != "read")
    require(
        report["queue"] == report["archived"] == 0 and 0 <= report["drainSeconds"] <= 120,
        "Unfinished delivery",
    )
    require(set(report["replicas"]) == set(d["storage"]), "Missing replica")
    for rows in report["replicas"].values():
        require(
            rows["account"] == d["account"]
            and sorted(rows["canonical"]) == expected
            and rows["dailyPageViews"] == dict(totals)
            and rows["physical"] >= len(expected),
            "Unreconciled canonical or daily rows",
        )


def expected_jobs(image, attempt, name):
    suffix = hashlib.sha256(json.dumps([image, attempt], separators=(",", ":")).encode()).hexdigest()[:12]
    pg = "kansoku-postgres-migrate-" + suffix
    ch = "kansoku-clickhouse-migrate-" + suffix
    if name == "postgres-refused":
        return {pg: "failed"}
    return {pg: "succeeded", ch: "failed" if name in ("refused", "clickhouse-refused") else "succeeded"}


def audit(d, checks, traces, samples, report):
    require(report["run"] == d["run"] and report["target"] == d["target"], "Unrelated evidence")
    events = report["scenarios"]
    require(tuple(e["name"] for e in events) == (CHECKS if checks else SCENARIOS), "Missing scenario")
    attempts = set()
    require(all(a["end"] <= b["start"] for a, b in itertools.pairwise(events)), "Overlapping scenarios")
    for e in events:
        windows = [s for s in samples if e["start"] <= s["time"] <= e["end"]]
        require(
            windows
            and e["verified"] is True
            and e["backendHealthy"] is True
            and e["unchangedHistory"] is True
            and e["fenceTransitions"] == 0,
            "Incomplete operator evidence",
        )
        if e["name"] != "drain":
            require(e["attempt"] and e["attempt"] not in attempts, "Reused attempt")
            attempts.add(e["attempt"])
            candidate = d["A" if checks or e["name"] == "rollback" else "B"]["digest"]
            require(
                e["jobs"] == expected_jobs(candidate, e["attempt"], e["name"]),
                "Incorrect Job identity or outcome",
            )
            if e["name"] == "postgres-refused":
                forbidden = next(iter(e["jobs"])).replace("postgres", "clickhouse")
                require(all(forbidden not in s["jobs"] for s in samples), "Second Job started")
            for job, outcome in e["jobs"].items():
                require(
                    outcome in ("failed", "succeeded")
                    and job not in samples[0]["jobs"]
                    and any(s["jobs"].get(job, {}).get(outcome) == 1 for s in windows),
                    "Missing Job outcome",
                )
            require(len(e["jobs"]) == (1 if e["name"] == "postgres-refused" else 2), "Missing Job")
        if e["name"] == "unready":
            require(any(d["B"]["digest"] in s["starting"] for s in windows), "Missing unready candidate")
        if checks or e["name"] in ("refused", "unready"):
            require(
                all(v[0] == d["A"]["digest"] for s in windows for v in s["endpoints"].values()),
                "Replaced baseline",
            )
        elif e["name"] == "drain":
            require(
                e["evictionAccepted"]
                and e["schedulingRestored"]
                and e["node"] == d["drainNode"]
                and any(v[1] == e["node"] for v in windows[0]["endpoints"].values())
                and all(v[1] != e["node"] for v in windows[-1]["endpoints"].values()),
                "Drain not observed",
            )
        else:
            require(
                any(len({v[0] for v in s["endpoints"].values()}) == 2 for s in windows)
                and all(e["requests"][d[k]["digest"]] > 0 for k in "AB"),
                "No serving overlap",
            )
            final = d["B" if e["name"] == "upgrade" else "A"]["digest"]
            require({v[0] for v in windows[-1]["endpoints"].values()} == {final}, "Did not converge")
            if e["name"] == "partial-rollback":
                require(
                    all(any(v[0] == d["A"]["digest"] for v in s["endpoints"].values()) for s in windows),
                    "Rollback started after replacement completed",
                )
                recovery = e["rollbackAttempt"]
                require(recovery and recovery not in attempts, "Missing distinct rollback attempt")
                attempts.add(recovery)
                for job in expected_jobs(final, recovery, "rollback"):
                    require(
                        job not in samples[0]["jobs"]
                        and any(s["jobs"].get(job, {}).get("succeeded") == 1 for s in windows),
                        "Missing rollback Job",
                    )
            require(
                e["registrationDelay"] > 15 and e["oldEndpointRetained"] and e["inFlight"] > 0,
                "No drain proof",
            )
    records = []
    for rows in traces:
        launches = [datetime.fromisoformat(r["utc"]).timestamp() for r in rows]
        require(
            min(launches) <= events[0]["start"] - 60
            and max(launches) >= events[-1]["end"] + 60
            and {r["reused"] for r in rows} == {True, False},
            "Insufficient traffic coverage",
        )
        records.extend(rows)
    reconcile(d, records, report)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument("--fixture", required=True, type=Path)
    parser.add_argument("--case", choices=["checks", "rollout"], default="rollout")
    args = parser.parse_args()
    checks = args.case == "checks"
    d = descriptor(args.fixture, pair=not checks)
    observer = Observer(d)
    observer.preflight()
    key = private_file(d["writeKeyFile"]).strip()
    seconds = d["seconds"]
    require(key and isinstance(seconds, int) and 120 < seconds <= 7200, "Invalid workload settings")
    out = args.fixture.parent / (d["run"] + "-" + args.case)
    out.mkdir(mode=0o700)
    samples = [observer.sample()]
    initial = list(samples[0]["endpoints"].values())
    require(
        len(initial) == (1 if checks else 2)
        and len({v[1] for v in initial}) == len(initial)
        and all(v[0] == d["A"]["digest"] for v in initial),
        "Invalid starting deployment",
    )
    sides = ("internal", "public")
    with ThreadPoolExecutor(2) as pool, (out / "samples.jsonl").open("x") as log:
        clients = [pool.submit(observer.record, side, seconds, out / (side + ".json"), key) for side in sides]
        print("Recording", d["run"], args.case, "in", out, flush=True)
        while not all(c.done() for c in clients):
            for c in clients:
                if c.done():
                    c.result()
            print(json.dumps(samples[-1]), file=log, flush=True)
            time.sleep(1)
            samples.append(observer.sample())
        traces = [c.result() for c in clients]
    for side, rows in zip(sides, traces):
        ids, worst = validate(side, seconds, rows)
        print(side, len(ids), "writes, worst latency", worst)
    deadline = time.monotonic() + 120
    while not (out / "operator.json").exists() and time.monotonic() < deadline:
        time.sleep(1)
    audit(d, checks, traces, samples, json.loads(private_file(out / "operator.json")))
    print(args.case, d["topology"], "passed, 0 failures, 0 skipped")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, KeyError) as exc:
        raise SystemExit(str(exc)) from None
