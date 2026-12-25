import Foundation

// Shared by the UI and launch supervisor: command-line arguments describe an
// intention to connect, not an established stream.
struct MoonlightConnectionLog {
    var host: String?
    var sawOnline = false
    var requestedSession = false
    var isStreaming = false
    var ended = false
    var failure: String?

    static func parse(_ log: String) -> MoonlightConnectionLog {
        var result = MoonlightConnectionLog()
        var startingInput = false
        for rawLine in log.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.contains("is now online at") || line.contains("is already online") {
                result.sawOnline = true
            }
            if line.contains("Executing request:"),
               let start = line.firstIndex(of: "\""),
               let end = line[line.index(after: start)...].firstIndex(of: "\""),
               let url = URLComponents(string: String(line[line.index(after: start)..<end])),
               url.path == "/launch" || url.path == "/resume" {
                result.host = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                result.requestedSession = true
                result.isStreaming = false
                result.ended = false
                result.failure = nil
                startingInput = false
            }
            if line.contains("Starting input stream...") {
                startingInput = true
            } else if startingInput && line.contains("SDL Info"), line.hasSuffix("done") {
                result.isStreaming = result.host != nil && result.failure == nil && !result.ended
                startingInput = false
            }
            if line.contains("Qt Critical:") || line.contains("Qt Fatal:") {
                // The full line stays in Moonlight's own log. Avoid retaining
                // request query strings (including session keys) in our log.
                result.failure = "Moonlight reported a connection error."
                result.isStreaming = false
                startingInput = false
            }
            if line.contains("Quit event received") || line.contains("Stopping video stream...") {
                result.isStreaming = false
                result.ended = true
                startingInput = false
            }
        }
        return result
    }
}

struct MoonlightStreamProbe: Equatable {
    let isStreaming: Bool
    let host: String?

    static func parse(log: String) -> MoonlightStreamProbe {
        let state = MoonlightConnectionLog.parse(log)
        return MoonlightStreamProbe(isStreaming: state.isStreaming, host: state.isStreaming ? state.host : nil)
    }
}

enum MoonlightLaunchDecision: Equatable {
    case wait, ready, cancelled, failed, retry

    static func evaluate(
        state: MoonlightConnectionLog, processAlive: Bool,
        elapsed: TimeInterval, onlineElapsed: TimeInterval?, attempt: Int
    ) -> MoonlightLaunchDecision {
        // A user closing the window must never cause an automatic restart.
        guard processAlive, !state.ended else { return .cancelled }
        if state.isStreaming { return .ready }
        if state.failure != nil { return .failed }
        // Retry only the pre-session "already online but still seeking" race.
        // Never retry authentication errors, offline hosts, or a request that
        // could already have launched a game on the server.
        if !state.requestedSession, let onlineElapsed, onlineElapsed >= 12 {
            return attempt == 1 ? .retry : .failed
        }
        return elapsed >= 45 ? .failed : .wait
    }
}

enum MoonlightLogFile {
    static func forProcess(_ pid: Int32) -> URL? {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-nP", "-a", "-p", String(pid), "-Fn"]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { return nil }
        // Drain before waiting so a large open-file inventory cannot fill the pipe.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return nil }
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") where line.hasPrefix("n/") {
            let url = URL(fileURLWithPath: String(line.dropFirst()))
            if url.lastPathComponent.hasPrefix("Moonlight-"), url.pathExtension == "log" {
                return url
            }
        }
        return nil
    }
}
