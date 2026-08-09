import Cocoa
import WebKit

final class WebViewSmoke: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var coordinator: OdysseusWebViewCoordinator!
    private var timeout: Timer?
    private var results: [String: Bool] = [
        "navigation": false,
        "popup": false,
        "external": false,
        "download": false,
        "clipboard": false,
        "microphone_api": false
    ]

    private let serverURL = URL(string: CommandLine.arguments[1])!
    private let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])

    func applicationDidFinishLaunching(_ notification: Notification) {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)

        coordinator = OdysseusWebViewCoordinator(serverURL: serverURL) { [weak self] url in
            if url.host == "example.com" {
                self?.results["external"] = true
            }
        }
        coordinator.statusHandler = { [weak self] status in
            if status == "Download complete." {
                self?.results["download"] = true
                self?.loadCapabilities()
            }
        }
        coordinator.navigationFinished = { [weak self] url in self?.handleNavigation(url) }
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderBack(nil)

        timeout = Timer.scheduledTimer(withTimeInterval: 20, repeats: false) { [weak self] _ in
            self?.finish(success: false)
        }
        webView.load(URLRequest(url: serverURL))
    }

    private func handleNavigation(_ url: URL?) {
        switch url?.path {
        case "/":
            webView.evaluateJavaScript("window.location.href='/navigation'")
        case "/navigation":
            results["navigation"] = true
            webView.evaluateJavaScript("window.open('/popup', '_blank')")
        case "/popup":
            results["popup"] = true
            webView.evaluateJavaScript("window.open('https://example.com/oauth', '_blank')") { [weak self] _, _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    guard let self else { return }
                    self.webView.load(URLRequest(url: self.serverURL.appendingPathComponent("download")))
                }
            }
        case "/capabilities":
            let script = "JSON.stringify({clipboard: !!navigator.clipboard, microphone: !!(navigator.mediaDevices && navigator.mediaDevices.getUserMedia)})"
            webView.evaluateJavaScript(script) { [weak self] value, _ in
                guard let self, let text = value as? String, let data = text.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Bool] else {
                    self?.finish(success: false)
                    return
                }
                self.results["clipboard"] = object["clipboard"] == true
                self.results["microphone_api"] = object["microphone"] == true
                self.finish(success: self.results.values.allSatisfy { $0 })
            }
        default:
            break
        }
    }

    private func loadCapabilities() {
        webView.load(URLRequest(url: serverURL.appendingPathComponent("capabilities")))
    }

    private func finish(success: Bool) {
        timeout?.invalidate()
        var output: [String: Any] = results
        output["success"] = success
        if let data = try? JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: outputURL)
        }
        NSApp.terminate(nil)
    }
}

@main
struct WebViewSmokeMain {
    static func main() {
        let application = NSApplication.shared
        let delegate = WebViewSmoke()
        application.delegate = delegate
        application.run()
    }
}
