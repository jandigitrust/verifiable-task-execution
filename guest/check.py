#!/usr/bin/env python3
"""Submit one TES task to the two containers running inside the HashBox guest."""

import hashlib
import json
from pathlib import Path
import sys
import time
from urllib.error import URLError
from urllib.request import Request, urlopen

directory = Path(sys.argv[1])


def request(url, payload=None):
    data = json.dumps(payload).encode() if payload is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    with urlopen(Request(url, data=data, headers=headers), timeout=10) as response:
        if response.status not in (200, 201):
            raise ValueError(f"unexpected HTTP status {response.status}")
        return json.load(response)


def wait_for_service(url):
    deadline = time.monotonic() + 60
    while True:
        try:
            return request(url)
        except (URLError, TimeoutError):
            if time.monotonic() >= deadline:
                raise
            time.sleep(2)


sidecar = wait_for_service("http://127.0.0.1:18081/service-info")
funnel = wait_for_service("http://127.0.0.1:18082/v1/service-info")
identity = "org.jandigitrust.hashbox.vte.tes"
if sidecar["id"] != funnel["id"] or funnel["id"] != identity:
    raise ValueError("Service Info identity differs")
expected_type = {"group": "org.ga4gh", "artifact": "tes", "version": "1.1.0"}
if sidecar["type"] != expected_type or funnel["type"] != expected_type:
    raise ValueError("Service Info type differs")

task = json.loads((directory / "task.json").read_text())
created = request("http://127.0.0.1:18082/v1/tasks", task)
task_id = created["id"]
deadline = time.monotonic() + 180
while True:
    result = request(f"http://127.0.0.1:18082/v1/tasks/{task_id}?view=FULL")
    if result["state"] in {"COMPLETE", "EXECUTOR_ERROR", "SYSTEM_ERROR", "CANCELED"}:
        break
    if time.monotonic() >= deadline:
        raise TimeoutError(f"TES task {task_id} stayed in {result['state']}")
    time.sleep(2)

stdout = "".join(item.get("stdout", "") for group in result.get("logs", [])
                 for item in group.get("logs", []))
if result["state"] != "COMPLETE" or "Hello from TES on HashBox VTE\n" not in stdout:
    raise ValueError(f"TES task failed: {result}")
evidence = {
    "sidecar_service_info": sidecar,
    "funnel_service_info": funnel,
    "task_id": task_id,
    "task_result": result,
    "stdout_sha256": hashlib.sha256(stdout.encode()).hexdigest(),
    "checked_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
}
path = directory / "evidence.json"
path.write_text(json.dumps(evidence, sort_keys=True, indent=2) + "\n")
path.chmod(0o600)
print(f"TES task {task_id}: {result['state']}; {stdout.strip()}")
