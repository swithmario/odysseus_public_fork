#!/usr/bin/env python3
"""Compile and run the bounded native WebView smoke test on macOS."""

from __future__ import annotations

import http.server
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading


ROOT = Path(__file__).resolve().parents[2]


class FixtureHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self) -> None:
        if self.path == "/download":
            payload = b"rights-safe Odysseus WebView fixture\n"
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Disposition", 'attachment; filename="odysseus-fixture.txt"')
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return

        payload = b"<!doctype html><meta charset=utf-8><title>Odysseus fixture</title><p>fixture</p>"
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, format: str, *args: object) -> None:
        return


def main() -> None:
    if os.uname().sysname != "Darwin":
        print("WebViewSmoke: SKIP (macOS only)")
        return

    with tempfile.TemporaryDirectory(prefix="odysseus-webview-") as temporary:
        temporary_path = Path(temporary)
        binary = temporary_path / "WebViewSmoke"
        output = temporary_path / "result.json"
        downloads = temporary_path / "downloads"
        downloads.mkdir()

        subprocess.run(
            [
                "swiftc",
                str(ROOT / "macos_app/LauncherSupport.swift"),
                str(ROOT / "macos_app/OdysseusWebView.swift"),
                str(ROOT / "macos_app/tests/WebViewSmoke.swift"),
                "-o",
                str(binary),
                "-framework",
                "Cocoa",
                "-framework",
                "WebKit",
            ],
            check=True,
            cwd=ROOT,
        )

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), FixtureHandler)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            environment = os.environ.copy()
            environment["ODYSSEUS_DOWNLOAD_DIRECTORY"] = str(downloads)
            base_url = f"http://127.0.0.1:{server.server_port}"
            subprocess.run(
                [str(binary), base_url, str(output)],
                check=True,
                timeout=30,
                env=environment,
            )
        finally:
            server.shutdown()
            server.server_close()

        result = json.loads(output.read_text(encoding="utf-8"))
        expected = {
            "navigation",
            "popup",
            "external",
            "download",
            "clipboard",
            "microphone_api",
            "success",
        }
        failed = sorted(key for key in expected if result.get(key) is not True)
        if failed:
            raise SystemExit(f"WebViewSmoke failed: {', '.join(failed)}; result={result}")
        downloaded = downloads / "odysseus-fixture.txt"
        if downloaded.read_bytes() != b"rights-safe Odysseus WebView fixture\n":
            raise SystemExit("WebViewSmoke failed: download content did not match")
        print("WebViewSmoke: PASS")


if __name__ == "__main__":
    main()
