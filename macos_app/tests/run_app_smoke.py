#!/usr/bin/env python3
"""Build the app and test startup, readiness, failure, and owned cleanup."""

from __future__ import annotations

import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[2]


def free_port() -> int:
    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        return int(listener.getsockname()[1])


def wait_for_file(path: Path, timeout: float = 10) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if path.exists() and path.stat().st_size:
            return
        time.sleep(0.05)
    raise RuntimeError(f"Timed out while waiting for {path}")


def process_exists(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def run_ready_transition(app_binary: Path, port: int, temporary: Path) -> None:
    server_source = temporary / "fixture_server.py"
    server_source.write_text(
        """
import http.server
import json
import os
import sys

class Handler(http.server.BaseHTTPRequestHandler):
    ready_count = 0
    def do_GET(self):
        if self.path == '/api/health':
            payload = b'{"ok":true}'
            status = 200
        elif self.path == '/api/ready':
            Handler.ready_count += 1
            ready = Handler.ready_count >= 3
            payload = json.dumps({'ready': ready}).encode()
            status = 200 if ready else 503
        else:
            payload = b'<!doctype html><meta charset=utf-8><title>Odysseus fixture</title><p>ready</p>'
            status = 200
        self.send_response(status)
        self.send_header('Content-Type', 'application/json' if self.path.startswith('/api/') else 'text/html')
        self.send_header('Content-Length', str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)
    def log_message(self, format, *args):
        pass

http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1])), Handler).serve_forever()
""".lstrip(),
        encoding="utf-8",
    )
    supervisor = temporary / "fixture_supervisor.sh"
    supervisor.write_text(
        """
#!/bin/bash
set -e
child=""
cleanup() {
  [ -n "$child" ] && kill "$child" 2>/dev/null || true
  [ -n "$child" ] && wait "$child" 2>/dev/null || true
}
trap cleanup EXIT INT TERM
python3 "$FIXTURE_SERVER" "$ODYSSEUS_PORT" &
child=$!
printf '%s\n' "$child" > "$CHILD_PID_FILE"
wait "$child"
""".lstrip(),
        encoding="utf-8",
    )

    events = temporary / "ready-events.txt"
    child_pid_file = temporary / "child.pid"
    environment = os.environ.copy()
    environment.update(
        {
            "ODYSSEUS_START_SCRIPT": str(supervisor),
            "ODYSSEUS_TEST_EVENT_FILE": str(events),
            "ODYSSEUS_TEST_AUTO_QUIT": "ready",
            "FIXTURE_SERVER": str(server_source),
            "CHILD_PID_FILE": str(child_pid_file),
        }
    )
    subprocess.run([str(app_binary)], check=True, timeout=30, env=environment)
    wait_for_file(events)
    wait_for_file(child_pid_file)
    event_set = set(events.read_text(encoding="utf-8").splitlines())
    required = {
        "window_ready",
        "owned_service_starting",
        "owned_service_started",
        "ready_transition",
        "webview_ready",
        "owned_service_stopped",
    }
    missing = sorted(required - event_set)
    if missing:
        raise RuntimeError(f"App readiness smoke test missed events: {', '.join(missing)}")

    child_pid = int(child_pid_file.read_text(encoding="utf-8").strip())
    deadline = time.monotonic() + 5
    while process_exists(child_pid) and time.monotonic() < deadline:
        time.sleep(0.05)
    if process_exists(child_pid):
        os.kill(child_pid, signal.SIGTERM)
        raise RuntimeError("The app did not stop its owned fixture process")


def run_failure_transition(app_binary: Path, temporary: Path) -> None:
    failure_script = temporary / "fixture_failure.sh"
    failure_script.write_text("#!/bin/bash\nexit 7\n", encoding="utf-8")
    events = temporary / "failure-events.txt"
    environment = os.environ.copy()
    environment.update(
        {
            "ODYSSEUS_START_SCRIPT": str(failure_script),
            "ODYSSEUS_TEST_EVENT_FILE": str(events),
            "ODYSSEUS_TEST_AUTO_QUIT": "failure",
        }
    )
    subprocess.run([str(app_binary)], check=True, timeout=20, env=environment)
    wait_for_file(events)
    event_set = set(events.read_text(encoding="utf-8").splitlines())
    if "failure_presented" not in event_set:
        raise RuntimeError(f"App failure smoke test did not present failure: {sorted(event_set)}")


def main() -> None:
    if os.uname().sysname != "Darwin":
        print("AppSmoke: SKIP (macOS only)")
        return

    port = free_port()
    environment = os.environ.copy()
    environment["ODYSSEUS_PORT"] = str(port)
    subprocess.run([str(ROOT / "build-macos-app.sh")], check=True, cwd=ROOT, env=environment)

    app_binary = ROOT / "dist/Odysseus.app/Contents/MacOS/Odysseus"
    if not app_binary.exists():
        raise RuntimeError("The macOS builder did not create the app executable")

    with tempfile.TemporaryDirectory(prefix="odysseus-app-smoke-") as temporary:
        temporary_path = Path(temporary)
        run_ready_transition(app_binary, port, temporary_path)
        run_failure_transition(app_binary, temporary_path)

    print(json.dumps({"port": port, "result": "PASS"}, sort_keys=True))


if __name__ == "__main__":
    main()
