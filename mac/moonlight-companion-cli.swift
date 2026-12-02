import Darwin
import Foundation

private struct CommandRequest: Codable {
    let arguments: [String]
}

private let socketPath = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/MoonlightCompanion/control.sock").path

private func connectToCompanion() -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return -1 }

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8) + [0]
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        buffer.copyBytes(from: pathBytes)
    }
    let addressLength = socklen_t(MemoryLayout<sockaddr_un>.size)
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, addressLength)
        }
    }
    guard result == 0 else {
        close(fd)
        return -1
    }
    return fd
}

private func startInstalledCompanionIfNeeded() {
    let appURL = URL(fileURLWithPath: "/Applications/Moonlight Companion.app")
    guard FileManager.default.fileExists(atPath: appURL.path) else { return }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    task.arguments = ["-g", appURL.path, "--args", "--background"]
    task.standardOutput = FileHandle.nullDevice
    task.standardError = FileHandle.nullDevice
    try? task.run()
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty || ["help", "--help", "-h"].contains(arguments.first ?? "") {
    print("""
    Moonlight Companion CLI
    Usage: moonlight-companion <command> [arguments]

    status | start [HOST] | stop
    start-services | stop-services | check-services
    hosts | host list/select/add/delete | refresh-hosts | wake [HOST] [MAC] | show | hide
    logs | open-log-directory
    test-transfer | send-files PATH... | cancel-transfer
    toggle-drop-overlay | toggle-drop-strip
    open-mac-folder | reveal-mac | copy-mac
    open-windows-folder | reveal-windows | copy-windows
    permissions | manage-hosts
    config get KEY | config set KEY VALUE
    quit
    """)
    exit(arguments.isEmpty ? 0 : 0)
}

var client = connectToCompanion()
if client < 0 {
    startInstalledCompanionIfNeeded()
    for _ in 0..<40 {
        usleep(150_000)
        client = connectToCompanion()
        if client >= 0 { break }
    }
}
guard client >= 0 else {
    fputs("Moonlight Companion is not running and could not be started.\n", stderr)
    exit(69)
}

do {
    var requestData = try JSONEncoder().encode(CommandRequest(arguments: arguments))
    requestData.append(0x0A)
    requestData.withUnsafeBytes { bytes in
        _ = write(client, bytes.baseAddress, requestData.count)
    }

    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = read(client, &buffer, buffer.count)
        if count <= 0 { break }
        response.append(buffer, count: count)
    }
    close(client)

    let output = String(data: response, encoding: .utf8)?.trimmingCharacters(in: .newlines) ?? ""
    print(output)
    if output.hasPrefix("error:") { exit(64) }
} catch {
    close(client)
    fputs("Could not encode command: \(error.localizedDescription)\n", stderr)
    exit(65)
}
