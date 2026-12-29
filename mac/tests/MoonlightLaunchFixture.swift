import AppKit
import Foundation

// Native test host for the launch supervisor; no remote PC or input injection.
@main
enum MoonlightLaunchFixture {
    static func main() throws {
        let mode = CommandLine.arguments[1]
        if mode == "stubborn" { signal(SIGTERM, SIG_IGN) }
        let ledger = URL(fileURLWithPath: CommandLine.arguments[2])
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Moonlight-fixture-\(getpid()).log")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: file) }
        let record = "\(getpid())\n"
        if let writer = try? FileHandle(forWritingTo: ledger) {
            _ = try writer.seekToEnd()
            try writer.write(contentsOf: Data(record.utf8))
            try writer.close()
        } else {
            try Data(record.utf8).write(to: ledger)
        }
        var log = "Qt Info: \"PC\" is now online at \"192.0.2.1:47989\"\n"
        if mode == "ready" {
            log += "Qt Info: Executing request: \"https://192.0.2.1:47984/resume?appid=1\"\n"
            log += "SDL Info (0): Starting input stream...\nSDL Info (0): done\n"
        }
        try handle.write(contentsOf: Data(log.utf8))
        if mode == "close" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { app.terminate(nil) }
        }
        app.run()
    }
}
