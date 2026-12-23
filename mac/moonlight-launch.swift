import AppKit
import Foundation
import Darwin

// LaunchServices keeps the Qt window inactive until its CLI state machine has
// established the stream. Activating the loading window can start GUI polling
// before ComputerSeeker subscribes to the host-online notification.
final class MoonlightLaunchSupervisor {
    private let appURL: URL
    private let arguments: [String]
    private let shouldActivate: Bool
    private var application: NSRunningApplication?
    private var cancelled = false
    private var signalSources: [DispatchSourceSignal] = []
    private let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Moonlight Companion/moonlight-companion-launch.log")

    init(appURL: URL, arguments: [String], activate: Bool) {
        self.appURL = appURL
        self.arguments = arguments
        self.shouldActivate = activate
    }

    private func log(_ text: String) {
        try? FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let data = Data("\(formatter.string(from: Date())) connection: \(text)\n".utf8)
        if let file = try? FileHandle(forWritingTo: logURL) {
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: data)
        }
    }

    private func tick(_ seconds: TimeInterval = 0.1) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    private func installCancellation() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in self?.cancelled = true }
            source.resume()
            signalSources.append(source)
        }
    }

    private func closeOwnedApplication(forceAfterTimeout: Bool = false) -> Bool {
        guard let app = application, !app.isTerminated else { return true }
        // Only this attempt's process is touched, never a manually opened app.
        kill(app.processIdentifier, SIGTERM)
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while !app.isTerminated && ProcessInfo.processInfo.systemUptime < deadline { tick() }
        // Moonlight's synchronous wake() can keep its UI from handling the
        // first quit signal. Explicit user cancellation must not leave that
        // process alive to establish a stream after the launcher has exited.
        if forceAfterTimeout && !app.isTerminated {
            log("cancelled process did not handle graceful quit; terminating owned process \(app.processIdentifier)")
            // NSRunningApplication.forceTerminate() may still send SIGTERM.
            // Use SIGKILL only for this explicitly cancelled, owned attempt.
            kill(app.processIdentifier, SIGKILL)
            let forcedDeadline = ProcessInfo.processInfo.systemUptime + 2
            while !app.isTerminated && ProcessInfo.processInfo.systemUptime < forcedDeadline { tick() }
        }
        return app.isTerminated
    }

    private func openApplication() -> Bool {
        var finished = false
        var launchError: Error?
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.createsNewApplicationInstance = true
        config.arguments = arguments
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { app, error in
            DispatchQueue.main.async {
                self.application = app
                launchError = error
                finished = true
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + 15
        // Keep processing the callback even if cancelled during LaunchServices.
        // Once the PID arrives we can close precisely that process.
        while !finished && ProcessInfo.processInfo.systemUptime < deadline { tick() }
        if let launchError { log("LaunchServices failed: \(launchError.localizedDescription)") }
        return finished && application != nil && launchError == nil
    }

    func run() -> Int32 {
        installCancellation()
        for attempt in 1...2 {
            if cancelled { return 130 }
            log("attempt \(attempt); launching inactive and waiting for stream readiness")
            guard openApplication(), let app = application else { return 1 }
            if cancelled {
                return closeOwnedApplication(forceAfterTimeout: true) ? 130 : 1
            }
            let began = ProcessInfo.processInfo.systemUptime
            var onlineAt: TimeInterval?
            var file: URL?
            var nextLogLookup = began
            var retry = false
            while true {
                if cancelled {
                    log("cancelled; closing owned process \(app.processIdentifier)")
                    return closeOwnedApplication(forceAfterTimeout: true) ? 130 : 1
                }
                let now = ProcessInfo.processInfo.systemUptime
                if file == nil, !app.isTerminated, now >= nextLogLookup {
                    file = MoonlightLogFile.forProcess(app.processIdentifier)
                    nextLogLookup = now + 0.5
                    if let file { log("process \(app.processIdentifier), log \(file.path)") }
                }
                let text = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                let state = MoonlightConnectionLog.parse(text)
                if state.sawOnline && onlineAt == nil { onlineAt = now }
                let decision = MoonlightLaunchDecision.evaluate(
                    state: state, processAlive: !app.isTerminated, elapsed: now - began,
                    onlineElapsed: onlineAt.map { now - $0 }, attempt: attempt
                )
                switch decision {
                case .ready:
                    log("stream ready after \(String(format: "%.1f", now - began))s, host \(state.host ?? "unknown")")
                    if shouldActivate {
                        let activated = app.activate(options: [])
                        log("stream window activation requested: \(activated)")
                    }
                    return 0
                case .cancelled:
                    log("window closed or stream ended during startup; no retry")
                    return 130
                case .retry:
                    // Re-read immediately before terminating: session creation
                    // may have started since the last poll.
                    let latest = file.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                    let check = MoonlightConnectionLog.parse(latest)
                    if check.requestedSession || check.isStreaming || check.failure != nil || check.ended { break }
                    guard !cancelled, !app.isTerminated else { return 130 }
                    log("host online but CLI still seeking; retrying owned process once")
                    guard closeOwnedApplication() else {
                        log("process did not exit gracefully; retry abandoned")
                        return 1
                    }
                    // Moonlight names its log by seconds. Do not truncate the
                    // previous attempt's log when reopening quickly.
                    let second = Int(Date().timeIntervalSince1970)
                    while Int(Date().timeIntervalSince1970) == second && !cancelled { tick() }
                    retry = true
                case .failed:
                    log("startup failed: \(state.failure ?? "connection progress timed out"); no further retry")
                    // Preserve Moonlight's error/pairing/confirmation dialog.
                    if shouldActivate, !app.isTerminated { app.activate(options: []) }
                    return 1
                case .wait:
                    break
                }
                if retry { break }
                tick(0.25)
            }
        }
        return 1
    }
}

@main
enum MoonlightLaunchMain {
    static func main() {
        guard CommandLine.arguments.count >= 5, CommandLine.arguments[3] == "--" else {
            fputs("usage: moonlight-launch APP_PATH yes|no -- MOONLIGHT_ARGUMENTS...\n", stderr)
            exit(2)
        }
        let supervisor = MoonlightLaunchSupervisor(
            appURL: URL(fileURLWithPath: CommandLine.arguments[1]),
            arguments: Array(CommandLine.arguments.dropFirst(4)),
            activate: CommandLine.arguments[2] == "yes"
        )
        exit(supervisor.run())
    }
}
