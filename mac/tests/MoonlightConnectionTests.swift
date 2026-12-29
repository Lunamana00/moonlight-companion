import Foundation
import Darwin

@main
enum MoonlightConnectionTests {
    static func main() throws {
        var assertions = 0
        func expect(_ value: Bool, _ message: String) {
            assertions += 1
            guard value else { fatalError(message) }
        }
        let online = "00:00:00 - Qt Info: \"PC\" is now online at \"192.168.1.2:47989\"\n"
        let resume = "00:00:01 - Qt Info: Executing request: \"https://192.168.1.2:47984/resume?appid=1\"\n"
        let video = "00:00:01 - SDL Info (0): Starting video stream...\n00:00:01 - SDL Info (0): done\n"
        let input = "00:00:01 - SDL Info (0): Starting input stream...\n00:00:01 - SDL Info (0): done\n"
        let ready = MoonlightConnectionLog.parse(online + resume + video + input)
        expect(ready.isStreaming && ready.host == "192.168.1.2", "resume did not establish the stream")
        expect(!MoonlightConnectionLog.parse(online).isStreaming, "online is not streaming")
        expect(!MoonlightConnectionLog.parse(online + resume + video).isStreaming, "video initialization is not a complete connection")
        expect(!MoonlightConnectionLog.parse(online + resume + "Starting input stream...\n").isStreaming, "incomplete input initialization")
        let failed = MoonlightConnectionLog.parse(online + resume + video + "Qt Critical: Connection failed\n" + input)
        expect(!failed.isStreaming && failed.failure != nil, "a failed connection was marked streaming")
        let ended = MoonlightConnectionLog.parse(online + resume + video + input + "SDL Info (0): Quit event received\n")
        expect(!ended.isStreaming && ended.ended, "manual disconnect was missed")
        let restarted = MoonlightConnectionLog.parse(online + resume + video + input + "Quit event received\n" + resume + video + input)
        expect(restarted.isStreaming && !restarted.ended, "manual GUI reconnection was missed")
        let ipv6 = MoonlightConnectionLog.parse(resume.replacingOccurrences(of: "192.168.1.2", with: "[2409::100]") + input)
        expect(ipv6.isStreaming && ipv6.host == "2409::100", "IPv6 target was lost")
        let launch = MoonlightConnectionLog.parse(resume.replacingOccurrences(of: "/resume?", with: "/launch?") + input)
        expect(launch.isStreaming, "fresh launch was missed")

        func decision(_ state: MoonlightConnectionLog, alive: Bool = true, elapsed: Double = 15, online: Double? = 13, attempt: Int = 1) -> MoonlightLaunchDecision {
            MoonlightLaunchDecision.evaluate(state: state, processAlive: alive, elapsed: elapsed, onlineElapsed: online, attempt: attempt)
        }
        let seeking = MoonlightConnectionLog.parse(online)
        expect(decision(seeking) == .retry, "online/seeking stall did not recover")
        expect(decision(seeking, attempt: 2) == .failed, "unbounded retry")
        expect(decision(seeking, alive: false) == .cancelled, "closing the window caused a restart")
        expect(decision(ended) == .cancelled, "manual disconnect caused a restart")
        expect(decision(failed) == .failed, "connection error caused a retry")
        expect(decision(MoonlightConnectionLog(), elapsed: 40, online: nil) == .wait, "offline host incorrectly retried")
        expect(decision(MoonlightConnectionLog(), elapsed: 45, online: nil) == .failed, "offline connection has no deadline")
        expect(decision(seeking, elapsed: 10, online: 9) == .wait, "retry occurred before the progress deadline")
        expect(decision(MoonlightConnectionLog.parse(online + resume), elapsed: 30) == .wait, "a sent session request was retried")
        expect(decision(MoonlightConnectionLog.parse(online + resume), elapsed: 45) == .failed, "session initialization has no deadline")
        expect(decision(ready) == .ready, "successful connection was not accepted")
        expect(decision(ready, alive: false) == .cancelled, "a stale success log was accepted after process exit")

        // The real process's open descriptor wins over nearby log timestamps.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Moonlight-test.log")
        FileManager.default.createFile(atPath: url.path, contents: Data())
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let found = MoonlightLogFile.forProcess(getpid())?.resolvingSymlinksInPath()
        expect(found == url.resolvingSymlinksInPath(), "log belongs to a different process")
        print("moonlight connection tests: \(assertions) passed")
    }
}
