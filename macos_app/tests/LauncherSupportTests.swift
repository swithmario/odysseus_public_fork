import Foundation
import Darwin

@main
struct LauncherSupportTests {
    static func main() throws {
        var failures: [String] = []
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            if !condition() {
                failures.append(message)
            }
        }

        let server = URL(string: "http://127.0.0.1:7860")!
        check(
            LauncherURLPolicy.navigationTarget(
                for: URL(string: "http://localhost:7860/api/ready"),
                serverURL: server
            ) == .inApplication,
            "loopback navigation must stay in the app"
        )
        check(
            LauncherURLPolicy.navigationTarget(
                for: URL(string: "https://example.com/oauth"),
                serverURL: server
            ) == .external,
            "external HTTP navigation must use the system browser"
        )
        check(
            LauncherURLPolicy.navigationTarget(
                for: URL(string: "file:///tmp/private"),
                serverURL: server
            ) == .blocked,
            "file navigation must be blocked"
        )
        check(LauncherURLPolicy.allowsMicrophone(forHost: "127.0.0.1"), "loopback microphone access must be allowed")
        check(!LauncherURLPolicy.allowsMicrophone(forHost: "example.com"), "external microphone access must be denied")

        let readyData = Data("{\"ready\":true}".utf8)
        check(ReadinessResponse.isReady(statusCode: 200, data: readyData), "valid readiness response must pass")
        check(!ReadinessResponse.isReady(statusCode: 503, data: readyData), "non-200 readiness response must fail")
        check(!ReadinessResponse.isReady(statusCode: 200, data: Data("{}".utf8)), "missing readiness value must fail")

        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("odysseus-launcher-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let existingDownload = temporary.appendingPathComponent("report.txt")
        try Data("first".utf8).write(to: existingDownload)
        check(
            DownloadDestination.uniqueURL(in: temporary, suggestedFilename: "report.txt").lastPathComponent == "report-2.txt",
            "download names must not overwrite an existing file"
        )

        let childPIDFile = temporary.appendingPathComponent("child.pid")
        let fixtureScript = temporary.appendingPathComponent("owned-service.sh")
        let script = """
        #!/bin/bash
        set -e
        child=""
        cleanup() {
          [ -n "$child" ] && kill "$child" 2>/dev/null || true
          [ -n "$child" ] && wait "$child" 2>/dev/null || true
        }
        trap cleanup EXIT INT TERM
        sleep 60 &
        child=$!
        printf '%s\n' "$child" > "$CHILD_PID_FILE"
        wait "$child"
        """
        try script.write(to: fixtureScript, atomically: true, encoding: .utf8)

        var environment = ProcessInfo.processInfo.environment
        environment["CHILD_PID_FILE"] = childPIDFile.path
        let service = OwnedServiceProcess()
        try service.start(
            scriptURL: fixtureScript,
            workingDirectory: temporary,
            environment: environment,
            logURL: temporary.appendingPathComponent("service.log")
        )

        let pidDeadline = Date().addingTimeInterval(5)
        while !FileManager.default.fileExists(atPath: childPIDFile.path) && Date() < pidDeadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        let pidText = (try? String(contentsOf: childPIDFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let childPID = Int32(pidText) ?? 0
        check(childPID > 0, "owned service fixture must start a child")
        check(service.stop(), "owned service supervisor must stop")

        let childDeadline = Date().addingTimeInterval(3)
        while childPID > 0 && kill(childPID, 0) == 0 && Date() < childDeadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        check(childPID > 0 && kill(childPID, 0) == -1, "owned child process must stop with its supervisor")

        check(HTMLText.escaped("<script>&\"") == "&lt;script&gt;&amp;&quot;", "failure text must be HTML-escaped")

        if !failures.isEmpty {
            failures.forEach { FileHandle.standardError.write(Data("FAIL: \($0)\n".utf8)) }
            exit(1)
        }
        print("LauncherSupportTests: PASS")
    }
}
