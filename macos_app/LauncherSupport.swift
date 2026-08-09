import Foundation

enum NavigationTarget: Equatable {
    case inApplication
    case external
    case blocked
}

enum LauncherURLPolicy {
    static func navigationTarget(for url: URL?, serverURL: URL) -> NavigationTarget {
        guard let url, let scheme = url.scheme?.lowercased() else {
            return .blocked
        }

        if ["about", "blob", "data"].contains(scheme) {
            return .inApplication
        }

        guard scheme == "http" || scheme == "https" else {
            return ["mailto", "tel"].contains(scheme) ? .external : .blocked
        }

        guard let host = url.host?.lowercased() else {
            return .blocked
        }

        let serverHost = serverURL.host?.lowercased() ?? ""
        let sameHost = host == serverHost
        let loopbackPair = isLoopbackHost(host) && isLoopbackHost(serverHost)
        let samePort = effectivePort(for: url) == effectivePort(for: serverURL)

        return (sameHost || loopbackPair) && samePort ? .inApplication : .external
    }

    static func allowsMicrophone(forHost host: String) -> Bool {
        isLoopbackHost(host.lowercased())
    }

    static func isLoopbackHost(_ host: String) -> Bool {
        host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    private static func effectivePort(for url: URL) -> Int? {
        if let port = url.port {
            return port
        }
        switch url.scheme?.lowercased() {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }
}

enum ReadinessResponse {
    static func isReady(statusCode: Int, data: Data?) -> Bool {
        guard statusCode == 200, let data else {
            return false
        }
        guard
            let value = try? JSONSerialization.jsonObject(with: data),
            let object = value as? [String: Any],
            let ready = object["ready"] as? Bool
        else {
            return false
        }
        return ready
    }
}

enum DownloadDestination {
    static func uniqueURL(in directory: URL, suggestedFilename: String) -> URL {
        let rawName = URL(fileURLWithPath: suggestedFilename).lastPathComponent
        let safeName = rawName.isEmpty ? "download" : rawName
        let initial = directory.appendingPathComponent(safeName)
        if !FileManager.default.fileExists(atPath: initial.path) {
            return initial
        }

        let extensionName = initial.pathExtension
        let baseName = initial.deletingPathExtension().lastPathComponent
        var suffix = 2
        while true {
            let candidateName = extensionName.isEmpty
                ? "\(baseName)-\(suffix)"
                : "\(baseName)-\(suffix).\(extensionName)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }
}

final class OwnedServiceProcess {
    private(set) var process: Process?
    private var logHandle: FileHandle?
    private(set) var stopRequested = false
    var onTermination: ((Int32) -> Void)?

    var isRunning: Bool {
        process?.isRunning == true
    }

    func start(
        scriptURL: URL,
        workingDirectory: URL,
        environment: [String: String],
        logURL: URL
    ) throws {
        guard process == nil else {
            throw NSError(
                domain: "OdysseusLauncher",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The service process already exists."]
            )
        }

        try FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: logURL)
        try handle.seekToEnd()

        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/bash")
        child.arguments = [scriptURL.path]
        child.currentDirectoryURL = workingDirectory
        child.environment = environment
        child.standardOutput = handle
        child.standardError = handle
        child.terminationHandler = { [weak self] terminated in
            try? handle.close()
            self?.onTermination?(terminated.terminationStatus)
        }

        do {
            try child.run()
        } catch {
            try? handle.close()
            throw error
        }

        logHandle = handle
        process = child
    }

    @discardableResult
    func stop(timeout: TimeInterval = 8) -> Bool {
        guard let child = process, child.isRunning else {
            return true
        }

        stopRequested = true
        child.terminate()
        let deadline = Date().addingTimeInterval(timeout)
        while child.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        return !child.isRunning
    }
}

enum HTMLText {
    static func escaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}
