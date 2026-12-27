"""Standalone no-retry traffic client, also sent on stdin to the owned client pod."""

import json
import os
import sys
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, datetime
from http.client import HTTPConnection, HTTPException, HTTPSConnection
from threading import local
from urllib.parse import urlsplit


def streams(side):
    if side == "internal":
        return {"events": 10, "batch": 10, "beacon": 10, "read": 1}
    if side == "public":
        return {"batch": 10, "beacon": 10}
    raise ValueError("unknown traffic source")


def accepted(route, status, body, identifier, expected):
    if route == "read":
        return status == 200 and body == expected
    if status != 202 or body.get("accepted") != 1:
        return False
    if route == "events":
        return body.get("eventId") == identifier
    return body.get("rejected") == []


def validate(side, seconds, records):
    expected = {(route, i) for route, rate in streams(side).items() for i in range(seconds * rate)}
    ids = set()
    worst = 0
    for r in records:
        key = r["route"], r["slot"]
        if key not in expected:
            raise ValueError("duplicate or unexpected slot")
        expected.remove(key)
        rate = streams(side)[key[0]]
        if not key[1] / rate <= r["start"] < (key[1] + 1) / rate:
            raise ValueError("late or early launch")
        if not r["ok"] or not 0 <= r["latency"] <= 5:
            raise ValueError("failed or late response")
        if key[0] != "read":
            if not r["eventId"] or r["eventId"] in ids:
                raise ValueError("duplicate event")
            ids.add(r["eventId"])
        worst = max(worst, r["latency"])
    if expected or not ids:
        raise ValueError("missing results")
    return ids, worst


def run(side, base, seconds, read_path, expected):
    url = urlsplit(base)
    write = os.environ["KANSOKU_TEST_WRITE_KEY"]
    token = os.environ["KANSOKU_TEST_SERVICE_TOKEN"] if side == "internal" else None
    cache = local()
    start = time.monotonic() + 1

    def attempt(route, slot, rate):
        identifier = uuid.uuid4().hex
        timestamp = datetime.now(UTC).isoformat()
        event = {
            "eventId": identifier,
            "eventName": "page_view",
            "source": "web",
            "sourceService": "rollout",
            "occurredAt": timestamp,
            "receivedAt": timestamp,
            "context": {},
            "userId": "qualification",
            "properties": {"url": "https://example.test/"},
        }
        headers = {"Content-Type": "application/json"}
        path = "/v1/" + route
        if route == "read":
            headers["Authorization"] = "Bearer " + token
            payload, path = None, read_path
        elif route == "beacon":
            payload = json.dumps({"writeKey": write, "batch": [event]})
        else:
            headers["X-Api-Key"] = write
            payload = json.dumps(event if route == "events" else [event])
        reuse = slot % 2 == 1
        connection = getattr(cache, "connection", None) if reuse else None
        if not connection:
            cls = HTTPSConnection if url.scheme == "https" else HTTPConnection
            connection = cls(url.hostname, url.port, timeout=5)
        launched = time.monotonic()
        row = {
            "route": route,
            "slot": slot,
            "start": launched - start,
            "utc": timestamp,
            "eventId": identifier,
            "reused": connection.sock is not None,
            "ok": False,
        }
        try:
            if launched - start >= (slot + 1) / rate:
                return row
            connection.request("GET" if payload is None else "POST", path, payload, headers)
            response = connection.getresponse()
            row["status"] = response.status
            row["ok"] = accepted(route, response.status, json.load(response), identifier, expected)
        except (OSError, HTTPException, ValueError, TypeError, AttributeError) as exc:
            row["failure"] = type(exc).__name__
        finally:
            row["latency"] = time.monotonic() - launched
            if reuse and row["ok"]:
                cache.connection = connection
            else:
                connection.close()
        return row

    with ThreadPoolExecutor(128) as pool:
        work = []
        for tick in range(seconds * 10):
            time.sleep(max(0, start + tick / 10 - time.monotonic()))
            for route, rate in streams(side).items():
                if tick % (10 // rate) == 0:
                    work.append(pool.submit(attempt, route, tick * rate // 10, rate))
        return [task.result() for task in work]


if __name__ == "__main__":
    print(
        json.dumps(run(sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], json.loads(sys.argv[5]))),
        flush=True,
    )
