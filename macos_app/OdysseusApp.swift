import Cocoa
import WebKit

private let installDirectory = "__INSTALL_DIR__"
private let port = "__PORT__"
private let serverURL = URL(string: "http://127.0.0.1:\(port)")!
private let readinessURL = serverURL.appendingPathComponent("api/ready")
private let healthURL = serverURL.appendingPathComponent("api/health")
private let pollInterval: TimeInterval = 1
private let maximumPollAttempts = 300

private let splashHTML = """
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<style>
  * { box-sizing: border-box; }
  body {
    margin: 0;
    min-height: 100vh;
    display: grid;
    place-items: center;
    background: #101114;
    color: #f2f3f5;
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
  }
  main { max-width: 520px; padding: 48px; text-align: center; }
  .spinner {
    width: 34px;
    height: 34px;
    margin: 0 auto 24px;
    border: 3px solid rgba(255, 255, 255, 0.12);
    border-top-color: #8ba4ff;
    border-radius: 50%;
    animation: spin .8s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }
  h1 { margin: 0 0 10px; font-size: 22px; font-weight: 600; }
  p { margin: 0; color: #a9adb7; font-size: 14px; line-height: 1.55; }
</style>
</head>
<body><main><div class="spinner"></div><h1>Starting Odysseus</h1>
<p>The native app is waiting for the local service to report that it is ready.</p></main></body>
</html>
"""

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var statusLabel: NSTextField!
    private var backButton: NSButton!
    private var forwardButton: NSButton!
    private var coordinator: OdysseusWebViewCoordinator!
    private var readinessTimer: Timer?
    private var pollAttempts = 0
    private var serviceReady = false
    private var terminating = false
    private var ownedService: OwnedServiceProcess?
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2
        configuration.timeoutIntervalForResource = 3
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    private let testEventURL: URL? = {
        guard let path = ProcessInfo.processInfo.environment["ODYSSEUS_TEST_EVENT_FILE"], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureMenus()
        configureWindow()
        showSplash(status: "Checking the local service…")
        recordTestEvent("window_ready")
        beginStartup()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        terminating = true
        readinessTimer?.invalidate()
        session.invalidateAndCancel()
        let stopped = ownedService?.stop() ?? true
        recordTestEvent(stopped ? "owned_service_stopped" : "owned_service_stop_timeout")
    }

    private func configureWindow() {
        let visibleFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let size = NSSize(width: min(1280, visibleFrame.width * 0.86), height: min(820, visibleFrame.height * 0.86))
        let frame = NSRect(
            x: visibleFrame.midX - size.width / 2,
            y: visibleFrame.midY - size.height / 2,
            width: size.width,
            height: size.height
        )

        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Odysseus"
        window.minSize = NSSize(width: 820, height: 540)

        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.websiteDataStore = .default()

        webView = WKWebView(frame: .zero, configuration: configuration)
        coordinator = OdysseusWebViewCoordinator(
            serverURL: serverURL,
            externalURLHandler: { url in NSWorkspace.shared.open(url) }
        )
        coordinator.statusHandler = { [weak self] message in
            DispatchQueue.main.async { self?.setStatus(message) }
        }
        coordinator.navigationFinished = { [weak self] url in
            DispatchQueue.main.async {
                self?.updateNavigationButtons()
                guard let self, self.serviceReady, url?.host == serverURL.host else { return }
                self.recordTestEvent("webview_ready")
                if ProcessInfo.processInfo.environment["ODYSSEUS_TEST_AUTO_QUIT"] == "ready" {
                    NSApp.terminate(nil)
                }
            }
        }
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator

        let navigationBar = NSStackView()
        navigationBar.orientation = .horizontal
        navigationBar.alignment = .centerY
        navigationBar.spacing = 8
        navigationBar.edgeInsets = NSEdgeInsets(top: 7, left: 10, bottom: 7, right: 10)
        navigationBar.translatesAutoresizingMaskIntoConstraints = false

        backButton = navigationButton(symbol: "chevron.left", label: "Back", action: #selector(goBack(_:)))
        forwardButton = navigationButton(symbol: "chevron.right", label: "Forward", action: #selector(goForward(_:)))
        let reloadButton = navigationButton(symbol: "arrow.clockwise", label: "Reload", action: #selector(reloadPage(_:)))
        let homeButton = navigationButton(symbol: "house", label: "Home", action: #selector(goHome(_:)))
        let browserButton = navigationButton(symbol: "safari", label: "Open in Browser", action: #selector(openInBrowser(_:)))

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        [backButton, forwardButton, reloadButton, homeButton, statusLabel, browserButton].forEach {
            navigationBar.addArrangedSubview($0)
        }
        navigationBar.setHuggingPriority(.defaultHigh, for: .vertical)

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        webView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(navigationBar)
        content.addSubview(webView)

        NSLayoutConstraint.activate([
            navigationBar.topAnchor.constraint(equalTo: content.topAnchor),
            navigationBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            navigationBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.topAnchor.constraint(equalTo: navigationBar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])

        window.contentView = content
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateNavigationButtons()
    }

    private func navigationButton(symbol: String, label: String, action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private func configureMenus() {
        let mainMenu = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Odysseus", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Odysseus", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Odysseus", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let editItem = NSMenuItem()
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        let viewMenu = NSMenu(title: "View")
        viewMenu.addItem(withTitle: "Back", action: #selector(goBack(_:)), keyEquivalent: "[")
        viewMenu.addItem(withTitle: "Forward", action: #selector(goForward(_:)), keyEquivalent: "]")
        viewMenu.addItem(withTitle: "Reload", action: #selector(reloadPage(_:)), keyEquivalent: "r")
        viewMenu.addItem(withTitle: "Home", action: #selector(goHome(_:)), keyEquivalent: "0")
        viewMenu.addItem(.separator())
        let fullScreen = viewMenu.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        let viewItem = NSMenuItem()
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        NSApp.mainMenu = mainMenu
    }

    private func beginStartup() {
        pollAttempts = 0
        probeReadiness { [weak self] ready in
            guard let self else { return }
            if ready {
                self.presentApplication()
                return
            }
            self.probeHealth { healthy in
                if healthy {
                    self.showSplash(status: "An existing Odysseus service is starting…")
                    self.startReadinessPolling()
                } else {
                    self.startOwnedService()
                }
            }
        }
    }

    private func startOwnedService() {
        let environment = ProcessInfo.processInfo.environment
        let scriptPath = environment["ODYSSEUS_START_SCRIPT"] ?? "\(installDirectory)/start-macos.sh"
        let scriptURL = URL(fileURLWithPath: scriptPath)
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            showFailure("The current macOS start script does not exist.", detail: scriptURL.path)
            return
        }

        showSplash(status: "Starting the current Odysseus macOS service…")
        recordTestEvent("owned_service_starting")

        var childEnvironment = environment
        childEnvironment["ODYSSEUS_PORT"] = port
        childEnvironment["ODYSSEUS_HOST"] = "127.0.0.1"
        childEnvironment["ODYSSEUS_NO_OPEN"] = "1"
        childEnvironment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")

        let service = OwnedServiceProcess()
        service.onTermination = { [weak self, weak service] status in
            DispatchQueue.main.async {
                guard let self, !self.terminating, self.serviceReady == false else { return }
                guard service?.stopRequested != true else { return }
                self.showFailure(
                    "The Odysseus service stopped before it became ready.",
                    detail: "Exit status: \(status)"
                )
            }
        }

        do {
            try service.start(
                scriptURL: scriptURL,
                workingDirectory: URL(fileURLWithPath: installDirectory, isDirectory: true),
                environment: childEnvironment,
                logURL: URL(fileURLWithPath: "\(installDirectory)/logs/odysseus-app.log")
            )
            ownedService = service
            recordTestEvent("owned_service_started")
            startReadinessPolling()
        } catch {
            showFailure("The Odysseus service could not start.", detail: error.localizedDescription)
        }
    }

    private func startReadinessPolling() {
        readinessTimer?.invalidate()
        pollReadiness()
        readinessTimer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            self?.pollReadiness()
        }
    }

    private func pollReadiness() {
        guard !serviceReady, !terminating else { return }
        pollAttempts += 1
        probeReadiness { [weak self] ready in
            guard let self, !self.terminating else { return }
            if ready {
                self.readinessTimer?.invalidate()
                self.presentApplication()
            } else if self.pollAttempts >= maximumPollAttempts {
                self.readinessTimer?.invalidate()
                self.showFailure(
                    "Odysseus did not become ready in time.",
                    detail: "Review logs/odysseus-app.log, then use View > Reload."
                )
            } else {
                self.setStatus("Waiting for /api/ready… \(self.pollAttempts)s")
            }
        }
    }

    private func probeReadiness(completion: @escaping (Bool) -> Void) {
        var request = URLRequest(url: readinessURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        session.dataTask(with: request) { data, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let ready = ReadinessResponse.isReady(statusCode: status, data: data)
            DispatchQueue.main.async { completion(ready) }
        }.resume()
    }

    private func probeHealth(completion: @escaping (Bool) -> Void) {
        var request = URLRequest(url: healthURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        session.dataTask(with: request) { _, response, _ in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            DispatchQueue.main.async { completion((200..<500).contains(status)) }
        }.resume()
    }

    private func presentApplication() {
        guard !serviceReady else { return }
        serviceReady = true
        setStatus("Odysseus is ready.")
        recordTestEvent("ready_transition")
        webView.load(URLRequest(url: serverURL))
    }

    private func showSplash(status: String) {
        setStatus(status)
        webView.loadHTMLString(splashHTML, baseURL: nil)
    }

    private func showFailure(_ title: String, detail: String) {
        readinessTimer?.invalidate()
        setStatus(title)
        recordTestEvent("failure_presented")
        let safeTitle = HTMLText.escaped(title)
        let safeDetail = HTMLText.escaped(detail)
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><style>
        body { min-height:100vh; margin:0; display:grid; place-items:center; background:#101114;
        color:#f2f3f5; font-family:-apple-system,BlinkMacSystemFont,sans-serif; }
        main { max-width:620px; padding:48px; text-align:center; }
        h1 { font-size:22px; } p { color:#a9adb7; line-height:1.55; }
        code { color:#d5dbef; } a { color:#8ba4ff; }
        </style></head><body><main><h1>\(safeTitle)</h1><p>\(safeDetail)</p>
        <p>Use <strong>View &gt; Reload</strong> to try the connection again.</p></main></body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
        if ProcessInfo.processInfo.environment["ODYSSEUS_TEST_AUTO_QUIT"] == "failure" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
        }
    }

    private func setStatus(_ value: String) {
        statusLabel?.stringValue = value
    }

    private func updateNavigationButtons() {
        backButton?.isEnabled = webView?.canGoBack == true
        forwardButton?.isEnabled = webView?.canGoForward == true
    }

    private func recordTestEvent(_ value: String) {
        guard let testEventURL else { return }
        let line = "\(value)\n"
        if !FileManager.default.fileExists(atPath: testEventURL.path) {
            FileManager.default.createFile(atPath: testEventURL.path, contents: nil)
        }
        guard let handle = try? FileHandle(forWritingTo: testEventURL) else { return }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
        try? handle.close()
    }

    @objc private func goBack(_ sender: Any?) {
        webView.goBack()
    }

    @objc private func goForward(_ sender: Any?) {
        webView.goForward()
    }

    @objc private func reloadPage(_ sender: Any?) {
        if serviceReady {
            webView.reload()
        } else {
            beginStartup()
        }
    }

    @objc private func goHome(_ sender: Any?) {
        webView.load(URLRequest(url: serverURL))
    }

    @objc private func openInBrowser(_ sender: Any?) {
        NSWorkspace.shared.open(webView.url ?? serverURL)
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
