import Cocoa
import WebKit

final class OdysseusWebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let serverURL: URL
    var externalURLHandler: (URL) -> Void
    var statusHandler: ((String) -> Void)?
    var navigationFinished: ((URL?) -> Void)?
    private var downloads: [ObjectIdentifier: WKDownload] = [:]

    init(serverURL: URL, externalURLHandler: @escaping (URL) -> Void) {
        self.serverURL = serverURL
        self.externalURLHandler = externalURLHandler
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }

        if navigationAction.targetFrame?.isMainFrame == false {
            decisionHandler(.allow)
            return
        }

        switch LauncherURLPolicy.navigationTarget(for: navigationAction.request.url, serverURL: serverURL) {
        case .inApplication:
            decisionHandler(.allow)
        case .external:
            if let url = navigationAction.request.url {
                externalURLHandler(url)
            }
            decisionHandler(.cancel)
        case .blocked:
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        navigationFinished?(webView.url)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else {
            return nil
        }

        switch LauncherURLPolicy.navigationTarget(for: url, serverURL: serverURL) {
        case .inApplication:
            webView.load(navigationAction.request)
        case .external:
            externalURLHandler(url)
        case .blocked:
            break
        }
        return nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        retain(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        retain(download)
    }

    private func retain(_ download: WKDownload) {
        downloads[ObjectIdentifier(download)] = download
        download.delegate = self
    }

    func download(
        _ download: WKDownload,
        decideDestinationUsing response: URLResponse,
        suggestedFilename: String,
        completionHandler: @escaping (URL?) -> Void
    ) {
        let environment = ProcessInfo.processInfo.environment
        let directory: URL
        if let override = environment["ODYSSEUS_DOWNLOAD_DIRECTORY"], !override.isEmpty {
            directory = URL(fileURLWithPath: override, isDirectory: true)
        } else {
            directory = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first!
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let destination = DownloadDestination.uniqueURL(
                in: directory,
                suggestedFilename: suggestedFilename
            )
            statusHandler?("Downloading \(destination.lastPathComponent)…")
            completionHandler(destination)
        } catch {
            statusHandler?("The download could not start: \(error.localizedDescription)")
            completionHandler(nil)
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        downloads.removeValue(forKey: ObjectIdentifier(download))
        statusHandler?("Download complete.")
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads.removeValue(forKey: ObjectIdentifier(download))
        statusHandler?("Download failed: \(error.localizedDescription)")
    }

    @available(macOS 12.0, *)
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        let trustedOrigin = LauncherURLPolicy.allowsMicrophone(forHost: origin.host)
        let microphoneOnly = type == .microphone
        decisionHandler(trustedOrigin && microphoneOnly ? .grant : .deny)
    }
}
