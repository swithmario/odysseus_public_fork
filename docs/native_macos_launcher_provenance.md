# Native macOS launcher provenance

This public fork uses `odysseus-dev/odysseus` commit
`42da399b4d9d814400b8e19365dffedad5b66ab3` as its implementation base.

## Contribution

The fork adds these components:

- a native Swift and AppKit application window;
- an embedded WebKit view;
- native navigation and edit commands;
- startup, readiness, and failure presentation;
- polling of the current `/api/ready` endpoint;
- bounded WebKit handling for external links, popups, downloads, the clipboard,
  and loopback microphone permission;
- cleanup of only the macOS service process that the app starts.

The concept and Swift implementation were adapted from earlier private work by
Swithin Feely. That work was made against an older MIT-era Odysseus base at
`108ee1e32b2d0022a94d0ff2396b137dc3d2ece9`. The current implementation was
recreated for the present upstream service and readiness architecture. It was
not carried forward as a combined Git patch.

## Upstream boundary

The existing `build-macos-app.sh` app and disk-image packaging flow is upstream
work. This fork replaces its browser-launcher executable with the native Swift
integration. It keeps the upstream icon, application-bundle, and disk-image
packaging structure.

The application delegates setup and service orchestration to the current
`start-macos.sh` interface. It does not implement Docker, ChromaDB, Apfel,
Cookbook, llama.cpp, model download, model selection, or model-serving logic.

The earlier private implementation's model catalogue changes, runtime probes,
machine paths, private state, and historical launcher prototypes are not part of
this fork.

## Licence

The fork keeps the upstream history, `LICENSE`, `ACKNOWLEDGMENTS.md`, `licenses/`,
and repository notices. The current repository states the GNU Affero General
Public License version 3 or later. No private runtime data or third-party model
weights are distributed with this contribution.

## Validation

The native checks are in `macos_app/tests/`.

```bash
swiftc macos_app/LauncherSupport.swift \
  macos_app/tests/LauncherSupportTests.swift \
  -o /tmp/odysseus-launcher-support-tests
/tmp/odysseus-launcher-support-tests
python3 macos_app/tests/run_webview_smoke.py
python3 macos_app/tests/run_app_smoke.py
```

The WebKit smoke test uses local generated pages and a small generated download.
The app smoke test uses a temporary local service. It does not use personal
Odysseus data or credentials.
