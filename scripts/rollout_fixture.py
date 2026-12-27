"""Private descriptor shared by local mixed-reader and operator qualification."""

import json
import os
import re
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def private_file(path):
    path = Path(path)
    require(
        path.is_file()
        and not path.is_symlink()
        and path.stat().st_uid == os.getuid()
        and not (path.stat().st_mode & 0o077),
        "Expected an owned private rollout descriptor",
    )
    return path.read_text()


def descriptor(path, pair=True):
    data = json.loads(private_file(path))
    require(data["topology"] in ("direct", "replicated"), "Invalid storage topology")
    require(
        data["lock"] == [726401, 3] and data["queueVersion"] == 3, "Unqualified writer lock or queue envelope"
    )
    releases = [data["A"], data["B"]] if pair else [data["A"]]
    for release in releases:
        require(
            re.fullmatch(r"gcr.io/tan-ng/kansoku@sha256:[a-f0-9]{64}", release["digest"])
            and re.fullmatch("[a-f0-9]{40}", release["revision"]),
            "Missing immutable release evidence",
        )
        require(
            release["lock"] == data["lock"]
            and 3 in release["readVersions"]
            and release["writeVersion"] == data["queueVersion"],
            "Unsupported reader or writer",
        )
        for key in ("admissionSha256", "postgresPlanSha256", "clickhousePlanSha256"):
            require(
                re.fullmatch("[a-f0-9]{64}", release[key]) and release[key] == data["A"][key],
                "Incompatible release settings",
            )
        # Paths come from the trusted release producer. Never resolve through PATH.
        require(
            re.fullmatch(r"/[A-Za-z0-9_./+-]+/bin/kansoku-server", release["server"])
            and ".." not in Path(release["server"]).parts,
            "Invalid server build",
        )
    if pair:
        require(
            all(data["A"][key] != data["B"][key] for key in ("digest", "revision", "server")),
            "Two distinct revisions, images and builds required",
        )
    return data
