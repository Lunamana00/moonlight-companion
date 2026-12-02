import CryptoKit
import Darwin
import Dispatch
import Foundation

enum ClipTcpError: Error, CustomStringConvertible {
    case usage
    case invalidPort
    case unsupportedHost(String)
    case socket(String)
    case protocolError(String)
    case payloadTooLarge(UInt64, UInt64)
    case commandFailed(String)

    var description: String {
        switch self {
        case .usage:
            return "usage: mooncliptcp send <host> <port> <zip-path> | send-socket <socket-path> <zip-path> | listen <host> <port> <runtime-dir> <helper> <max-bytes> <log-path>"
        case .invalidPort:
            return "invalid-port"
        case .unsupportedHost(let host):
            return "unsupported-host: \(host)"
        case .socket(let message):
            return "socket-error: \(message)"
        case .protocolError(let message):
            return "protocol-error: \(message)"
        case .payloadTooLarge(let size, let max):
            return "payload-too-large: \(size) > \(max)"
        case .commandFailed(let message):
            return "command-failed: \(message)"
        }
    }
}

let fm = FileManager.default

func parsePort(_ value: String) throws -> UInt16 {
    guard let port = UInt16(value), port > 0 else {
        throw ClipTcpError.invalidPort
    }
    return port
}

func log(_ message: String, to path: String?) {
    guard let path else { return }
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let line = "\(formatter.string(from: Date())) \(message)\n"
    if let data = line.data(using: .utf8) {
        if fm.fileExists(atPath: path), let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) {
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
            } catch {
                return
            }
            try? handle.write(contentsOf: data)
        } else {
            try? fm.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func sha256Hex(file path: String) throws -> String {
    try sha256Hex(Data(contentsOf: URL(fileURLWithPath: path)))
}

func makeSocket(family: Int32 = AF_INET) throws -> Int32 {
    let fd = socket(family, SOCK_STREAM, 0)
    if fd < 0 {
        throw ClipTcpError.socket("socket failed")
    }

    var noSigPipe: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    return fd
}

func sockaddr(host: String, port: UInt16) throws -> sockaddr_in {
    guard host == "127.0.0.1" || host == "localhost" else {
        throw ClipTcpError.unsupportedHost(host)
    }

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(port).bigEndian
    inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
    return address
}

func connectSocket(host: String, port: UInt16) throws -> Int32 {
    var address = try sockaddr(host: host, port: port)
    let fd = try makeSocket()
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
            Darwin.connect(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }

    if result != 0 {
        Darwin.close(fd)
        throw ClipTcpError.socket("connect failed")
    }

    return fd
}

func connectSocket(path: String) throws -> Int32 {
    var address = sockaddr_un()
    let bytes = Array(path.utf8) + [UInt8(0)]
    guard !path.isEmpty, bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
        throw ClipTcpError.socket("invalid tunnel socket path")
    }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    let fd = try makeSocket(family: AF_UNIX)
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) {
            Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard result == 0 else {
        Darwin.close(fd)
        throw ClipTcpError.socket("host tunnel unavailable")
    }
    return fd
}

func bindSocket(host: String, port: UInt16) throws -> Int32 {
    let fd = try makeSocket()
    var reuse: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

    var address = try sockaddr(host: host, port: port)
    let result = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
            Darwin.bind(fd, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }

    if result != 0 {
        Darwin.close(fd)
        throw ClipTcpError.socket("bind failed")
    }

    if Darwin.listen(fd, 16) != 0 {
        Darwin.close(fd)
        throw ClipTcpError.socket("listen failed")
    }

    return fd
}

func writeAll(fd: Int32, data: Data) throws {
    try data.withUnsafeBytes { rawBuffer in
        guard let baseAddress = rawBuffer.baseAddress else { return }
        var sent = 0
        while sent < rawBuffer.count {
            let count = Darwin.write(fd, baseAddress.advanced(by: sent), rawBuffer.count - sent)
            if count <= 0 {
                throw ClipTcpError.socket("write failed")
            }
            sent += count
        }
    }
}

func readLine(fd: Int32, maxBytes: Int = 256) throws -> String {
    var bytes: [UInt8] = []
    while bytes.count < maxBytes {
        var byte: UInt8 = 0
        let count = Darwin.read(fd, &byte, 1)
        if count <= 0 {
            throw ClipTcpError.protocolError("unexpected eof")
        }
        if byte == 10 {
            break
        }
        bytes.append(byte)
    }

    guard let line = String(bytes: bytes, encoding: .utf8) else {
        throw ClipTcpError.protocolError("header is not utf8")
    }
    return line
}

func setReceiveTimeout(fd: Int32, milliseconds: Int) {
    var timeout = timeval(
        tv_sec: milliseconds / 1000,
        tv_usec: Int32((milliseconds % 1000) * 1000)
    )
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
}

func readOptionalLine(fd: Int32, maxBytes: Int = 16_384) throws -> String? {
    var bytes: [UInt8] = []
    while bytes.count < maxBytes {
        var byte: UInt8 = 0
        let count = Darwin.read(fd, &byte, 1)
        if count == 0 {
            return bytes.isEmpty ? nil : String(bytes: bytes, encoding: .utf8)
        }
        if count < 0 {
            if errno == EAGAIN || errno == EWOULDBLOCK || errno == ETIMEDOUT {
                return nil
            }
            throw ClipTcpError.socket("read failed")
        }
        if byte == 10 {
            guard let line = String(bytes: bytes, encoding: .utf8) else {
                throw ClipTcpError.protocolError("response is not utf8")
            }
            return line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        }
        bytes.append(byte)
    }
    throw ClipTcpError.protocolError("response line too long")
}

func parseAckLine(_ line: String) -> [String: String]? {
    let parts = line.split(separator: " ")
    guard parts.count >= 2, parts[0] == "MOONCLIPACK", parts[1] == "1" else {
        return nil
    }

    var result: [String: String] = [:]
    for part in parts.dropFirst(2) {
        let fields = part.split(separator: "=", maxSplits: 1)
        if fields.count == 2 {
            result[String(fields[0])] = String(fields[1])
        }
    }
    return result
}

func ackOutputLines(_ ack: [String: String]) -> [String] {
    var lines: [String] = []
    for key in ["id", "kind", "bytes", "files", "imported_paths", "imported_names_b64"] {
        if let value = ack[key] {
            lines.append("\(key)=\(value)")
        }
    }

    let importedPathCount = Int(ack["imported_paths"] ?? "") ?? 0
    if importedPathCount > 0 {
        for index in 1...importedPathCount {
            for key in ["imported_path_\(index)", "imported_path_\(index)_b64"] {
                if let value = ack[key] {
                    lines.append("\(key)=\(value)")
                }
            }
        }
    }

    return lines
}

func tcpAckLine(imported: [String: String]) -> String {
    var fields = [
        "id=\(imported["id"] ?? "")",
        "kind=\(imported["kind"] ?? "")",
        "bytes=\(imported["bytes"] ?? "0")",
        "files=\(imported["files"] ?? "0")",
        "imported_paths=\(imported["file_paths"] ?? "0")"
    ]
    if let namesB64 = importedNamesBase64(imported), !namesB64.isEmpty {
        fields.append("imported_names_b64=\(namesB64)")
    }
    return "MOONCLIPACK 1 \(fields.joined(separator: " "))\n"
}

func importedNamesBase64(_ imported: [String: String]) -> String? {
    let names = Array(importedFileNames(imported).prefix(12))
    guard !names.isEmpty else {
        return nil
    }
    let text = names.joined(separator: "\u{1f}")
    return Data(text.utf8).base64EncodedString()
}

func readPayload(fd: Int32, byteCount: UInt64, to path: String) throws {
    let url = URL(fileURLWithPath: path)
    try? fm.removeItem(at: url)
    fm.createFile(atPath: path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }

    var remaining = byteCount
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while remaining > 0 {
        let wanted = min(buffer.count, Int(remaining))
        let count = Darwin.read(fd, &buffer, wanted)
        if count <= 0 {
            throw ClipTcpError.protocolError("payload ended early")
        }
        try handle.write(contentsOf: Data(buffer.prefix(count)))
        remaining -= UInt64(count)
    }
}

final class ReceiveLock {
    private let path: String
    private let lock = NSLock()
    private var active = false
    private var phase = "receiving"

    init(path: String) {
        self.path = path
    }

    func start() {
        lock.lock()
        active = true
        lock.unlock()
        refresh(phase: "receiving")
        Thread.detachNewThread { [weak self] in
            self?.heartbeat()
        }
    }

    func setPhase(_ nextPhase: String) {
        refresh(phase: nextPhase)
    }

    func stop() {
        lock.lock()
        active = false
        lock.unlock()
        try? fm.removeItem(atPath: path)
    }

    private func heartbeat() {
        while true {
            Thread.sleep(forTimeInterval: 2.0)
            lock.lock()
            let shouldContinue = active
            lock.unlock()

            if !shouldContinue {
                break
            }
            refreshCurrentPhase()
        }
    }

    private func refresh(phase nextPhase: String) {
        lock.lock()
        guard active else {
            lock.unlock()
            return
        }
        phase = nextPhase
        let text = "phase=\(nextPhase)\npid=\(getpid())\n"
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        lock.unlock()
    }

    private func refreshCurrentPhase() {
        lock.lock()
        guard active else {
            lock.unlock()
            return
        }
        let text = "phase=\(phase)\npid=\(getpid())\n"
        try? text.write(toFile: path, atomically: true, encoding: .utf8)
        lock.unlock()
    }
}

func run(_ executable: String, _ arguments: [String]) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments

    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr
    try process.run()
    process.waitUntilExit()

    let out = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard process.terminationStatus == 0 else {
        throw ClipTcpError.commandFailed(err.isEmpty ? out : err)
    }
    return out
}

func positiveIntEnv(_ key: String, fallback: Int) -> Int {
    guard let raw = ProcessInfo.processInfo.environment[key],
          let value = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
          value > 0 else {
        return fallback
    }
    return value
}

func runWithTimeout(_ executable: String, _ arguments: [String], timeoutSeconds: Int) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments

    let stdout = Pipe()
    let stderr = Pipe()
    process.standardOutput = stdout
    process.standardError = stderr

    let finished = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in
        finished.signal()
    }

    try process.run()
    if finished.wait(timeout: .now() + .seconds(max(timeoutSeconds, 1))) == .timedOut {
        process.terminate()
        if finished.wait(timeout: .now() + .seconds(1)) == .timedOut {
            Darwin.kill(process.processIdentifier, SIGKILL)
            _ = finished.wait(timeout: .now() + .seconds(1))
        }
        throw ClipTcpError.commandFailed("timed out after \(timeoutSeconds)s: \(URL(fileURLWithPath: executable).lastPathComponent) \(arguments.joined(separator: " "))")
    }

    let out = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let err = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard process.terminationStatus == 0 else {
        throw ClipTcpError.commandFailed(err.isEmpty ? out : err)
    }
    return out
}

func parseMeta(_ output: String) -> [String: String] {
    var result: [String: String] = [:]
    for line in output.split(separator: "\n") {
        let parts = line.split(separator: "=", maxSplits: 1)
        if parts.count == 2 {
            result[String(parts[0])] = String(parts[1])
        }
    }
    return result
}

func boolEnv(_ key: String, defaultValue: Bool) -> Bool {
    guard let value = ProcessInfo.processInfo.environment[key] else {
        return defaultValue
    }
    switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "1", "y", "yes", "true", "on":
        return true
    default:
        return false
    }
}

func stateValue(_ key: String, in path: String) -> String? {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        return nil
    }

    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, parts[0] == key {
            return String(parts[1]).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        }
    }
    return nil
}

func transferUIQuiet(runtimeDir: String) -> Bool {
    let envPath = ProcessInfo.processInfo.environment["MOONLIGHT_TRANSFER_QUIET_STATE"]?
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let path = envPath?.isEmpty == false ? envPath! : "\(runtimeDir)/transfer-quiet-state.txt"
    guard fm.fileExists(atPath: path),
          let attributes = try? fm.attributesOfItem(atPath: path),
          let modified = attributes[.modificationDate] as? Date,
          Date().timeIntervalSince(modified) < 600 else {
        return false
    }

    guard let pidText = stateValue("pid", in: path),
          let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        return true
    }
    return Darwin.kill(pid, 0) == 0 || errno == EPERM
}

func decodedStateValue(_ value: String?) -> String? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
          !value.isEmpty,
          let data = Data(base64Encoded: value),
          let decoded = String(data: data, encoding: .utf8) else {
        return nil
    }
    return decoded
}

func importedStateValue(_ imported: [String: String], key: String) -> String? {
    if let decoded = decodedStateValue(imported["\(key)_b64"]), !decoded.isEmpty {
        return decoded
    }
    let raw = imported[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return raw.isEmpty ? nil : raw
}

func importedFilePaths(_ imported: [String: String]) -> [String] {
    let count = Int(imported["file_paths"] ?? "") ?? 0
    guard count > 0 else {
        return []
    }
    return (1...count).compactMap { index in
        guard let rawPath = importedStateValue(imported, key: "file_path_\(index)") else {
            return nil
        }
        return NSString(string: rawPath).expandingTildeInPath
    }
}

func importedFileNames(_ imported: [String: String]) -> [String] {
    let count = Int(imported["file_paths"] ?? "") ?? 0
    guard count > 0 else {
        return []
    }

    return (1...count).compactMap { index in
        if let rawName = importedStateValue(imported, key: "file_name_\(index)") {
            return rawName.precomposedStringWithCanonicalMapping
        }
        guard let rawPath = importedStateValue(imported, key: "file_path_\(index)") else {
            return nil
        }
        let name = URL(fileURLWithPath: rawPath).lastPathComponent
        return name.isEmpty ? "file" : name.precomposedStringWithCanonicalMapping
    }
}

func summarizedNames(_ names: [String]) -> String {
    guard !names.isEmpty else {
        return "files"
    }

    let visible = names.prefix(2).joined(separator: ", ")
    let remaining = names.count - min(names.count, 2)
    if remaining > 0 {
        return "\(visible), +\(remaining) more"
    }
    return visible
}

func formattedByteCount(_ value: String?) -> String {
    let bytes = UInt64(value ?? "") ?? 0
    if bytes == 0 {
        return "0 bytes"
    }
    let capped = min(bytes, UInt64(Int64.max))
    return ByteCountFormatter.string(fromByteCount: Int64(capped), countStyle: .file)
}

func receivedFileDetail(_ imported: [String: String]) -> String {
    let rawCount = Int(imported["files"] ?? "") ?? 0
    let itemText = rawCount == 1 ? "1 item" : "\(max(rawCount, 1)) items"
    let sizeText = formattedByteCount(imported["bytes"])
    let namesText = summarizedNames(importedFileNames(imported))
    return "\(itemText) (\(sizeText)): \(namesText)"
}

func revealReceivedFiles(_ imported: [String: String]) {
    let paths = importedFilePaths(imported)
    if !paths.isEmpty {
        if (try? run("/usr/bin/open", ["-R"] + paths)) != nil {
            return
        }
    }

    if let directory = ProcessInfo.processInfo.environment["MOONLIGHT_TRANSFER_MAC_DIR"],
       !directory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        _ = try? run("/usr/bin/open", [NSString(string: directory).expandingTildeInPath])
    }
}

func notifyWindowsFilesReceived(_ imported: [String: String], runtimeDir: String) {
    guard imported["kind"] == "files" else {
        return
    }
    if transferUIQuiet(runtimeDir: runtimeDir) {
        return
    }

    let detail = receivedFileDetail(imported)
    let revealEnabled = boolEnv("MOONLIGHT_TRANSFER_REVEAL_MAC_DIR", defaultValue: false)

    if boolEnv("MOONLIGHT_TRANSFER_NOTIFY", defaultValue: true) {
        let body = revealEnabled
            ? "Received \(detail) from Windows. Finder will reveal the new file(s). They are also on the Mac clipboard."
            : "Received \(detail) from Windows. Paste in Finder or open the Mac receive folder."
        let script = """
        on run argv
            display notification (item 1 of argv) with title "Moonlight Companion" subtitle "Files received from Windows"
        end run
        """
        _ = try? run("/usr/bin/osascript", ["-e", script, body])
    }

    if revealEnabled {
        revealReceivedFiles(imported)
    }
}

func cleanDirectory(_ path: String) throws {
    let url = URL(fileURLWithPath: path, isDirectory: true)
    if fm.fileExists(atPath: path) {
        try fm.removeItem(at: url)
    }
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
}

func writeState(path: String, values: [String: String]) throws {
    let tmp = "\(path).tmp"
    let text = values.keys.sorted()
        .map { "\($0)=\(stateLineValue(values[$0] ?? ""))" }
        .joined(separator: "\n") + "\n"
    try text.write(toFile: tmp, atomically: true, encoding: .utf8)
    if fm.fileExists(atPath: path) {
        try fm.removeItem(atPath: path)
    }
    try fm.moveItem(atPath: tmp, toPath: path)
}

func base64StateValue(_ value: String) -> String {
    Data(value.utf8).base64EncodedString()
}

func stateLineValue(_ value: String) -> String {
    value
        .replacingOccurrences(of: "\r", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
}

func receiveStateValues(
    imported: [String: String],
    archiveHash: String,
    normalizedID: String,
    windowsID: String
) -> [String: String] {
    var values = [
        "archive_hash": archiveHash,
        "bytes": imported["bytes"] ?? "",
        "files": imported["files"] ?? "",
        "file_paths": imported["file_paths"] ?? "",
        "kind": imported["kind"] ?? "",
        "normalized_id": normalizedID,
        "windows_id": windowsID
    ]

    for (key, value) in imported {
        if key.hasPrefix("file_path_") || key.hasPrefix("file_name_") {
            values[key] = value
        }
    }
    for (key, value) in imported where (key.hasPrefix("file_path_") || key.hasPrefix("file_name_")) && !key.hasSuffix("_b64") {
        let encodedKey = "\(key)_b64"
        if values[encodedKey]?.isEmpty != false {
            values[encodedKey] = base64StateValue(value)
        }
    }
    return values
}

func runB64StateSelfTest() throws {
    let exactPath = "/tmp/moonlight-companion-line\nbreak.txt"
    let exactName = "line\nbreak.txt"
    let pathB64 = base64StateValue(exactPath)
    let nameB64 = base64StateValue(exactName)
    let imported = [
        "bytes": "1",
        "files": "1",
        "file_paths": "1",
        "file_path_1": "/tmp/plain.txt",
        "file_path_1_b64": pathB64,
        "file_name_1": "plain.txt",
        "file_name_1_b64": nameB64,
        "id": "files:self-test",
        "kind": "files"
    ]

    guard importedFilePaths(imported) == [exactPath] else {
        throw ClipTcpError.protocolError("b64 path was not preferred")
    }
    guard importedFileNames(imported) == [exactName] else {
        throw ClipTcpError.protocolError("b64 name was not preferred")
    }

    let state = receiveStateValues(
        imported: imported,
        archiveHash: "hash",
        normalizedID: "normalized",
        windowsID: "windows"
    )
    guard state["file_path_1_b64"] == pathB64,
          state["file_name_1_b64"] == nameB64 else {
        throw ClipTcpError.protocolError("explicit b64 state was overwritten")
    }

    let statePath = "\(NSTemporaryDirectory())/mooncliptcp-b64-state-\(UUID().uuidString).txt"
    defer {
        try? fm.removeItem(atPath: statePath)
    }
    try writeState(path: statePath, values: ["raw": "line\nbreak", "raw_b64": base64StateValue("line\nbreak")])
    let stateText = try String(contentsOfFile: statePath, encoding: .utf8)
    guard stateText.contains("raw=line break\n"),
          !stateText.contains("raw=line\nbreak\n") else {
        throw ClipTcpError.protocolError("raw state value was not kept single-line")
    }

    print("b64_state=ok")
}

func runAckPathOutputSelfTest() throws {
    let path = #"C:\Users\Test User\Downloads\Moonlight Companion\received file.txt"#
    let encodedPath = Data(path.utf8).base64EncodedString()
    guard let ack = parseAckLine("MOONCLIPACK 1 id=files:self-test kind=files bytes=1 files=1 imported_paths=1 imported_path_1_b64=\(encodedPath) imported_names_b64=cmVjZWl2ZWQgZmlsZS50eHQ=") else {
        throw ClipTcpError.protocolError("ack path self-test parse failed")
    }

    let lines = ackOutputLines(ack)
    guard lines.contains("imported_path_1_b64=\(encodedPath)") else {
        throw ClipTcpError.protocolError("ack path output missing imported_path_1_b64")
    }
    guard !lines.contains(where: { $0.hasPrefix("imported_path_2") }) else {
        throw ClipTcpError.protocolError("ack path output printed unexpected path")
    }

    print("ack_path_output=ok")
}

func receiveOne(fd: Int32, runtimeDir: String, helper: String, maxBytes: UInt64, logPath: String) throws {
    let header = try readLine(fd: fd)
    let parts = header.split(separator: " ")
    guard parts.count == 3, parts[0] == "MOONCLIP", parts[1] == "1", let byteCount = UInt64(parts[2]) else {
        throw ClipTcpError.protocolError("invalid header")
    }
    if byteCount > maxBytes {
        throw ClipTcpError.payloadTooLarge(byteCount, maxBytes)
    }

    try fm.createDirectory(atPath: runtimeDir, withIntermediateDirectories: true)
    let zipPath = "\(runtimeDir)/windows-to-mac.tcp.zip"
    let payloadDir = "\(runtimeDir)/imported-windows-payload"
    let normalizedDir = "\(runtimeDir)/mac-normalized-payload"
    let statePath = "\(runtimeDir)/clipboard-tcp-windows-state.txt"
    let receiveLockPath = "\(statePath).lock"

    let receiveLock = ReceiveLock(path: receiveLockPath)
    receiveLock.start()
    defer {
        receiveLock.stop()
    }

    receiveLock.setPhase("reading")
    try readPayload(fd: fd, byteCount: byteCount, to: zipPath)
    receiveLock.setPhase("hashing")
    let archiveHash = try sha256Hex(file: zipPath)
    receiveLock.setPhase("expanding")
    try cleanDirectory(payloadDir)
    _ = try run("/usr/bin/ditto", ["-x", "-k", "--noqtn", zipPath, payloadDir])

    let helperTimeout = positiveIntEnv("MOONLIGHT_CLIPBOARD_HELPER_TIMEOUT_SECONDS", fallback: 20)
    receiveLock.setPhase("importing")
    let imported = parseMeta(try runWithTimeout(helper, ["import", payloadDir], timeoutSeconds: helperTimeout))
    let winID = imported["id"] ?? ""
    receiveLock.setPhase("normalizing")
    try? cleanDirectory(normalizedDir)
    let normalizedOutput = try? runWithTimeout(helper, ["export", normalizedDir], timeoutSeconds: helperTimeout)
    let normalized = normalizedOutput.map(parseMeta) ?? [:]

    let normalizedID = normalized["id"] ?? winID
    receiveLock.setPhase("writing-state")
    try writeState(
        path: statePath,
        values: receiveStateValues(
            imported: imported,
            archiveHash: archiveHash,
            normalizedID: normalizedID,
            windowsID: winID
        )
    )
    receiveLock.setPhase("ack")
    try? writeAll(fd: fd, data: Data(tcpAckLine(imported: imported).utf8))
    receiveLock.setPhase("notifying")
    notifyWindowsFilesReceived(imported, runtimeDir: runtimeDir)
    if imported["kind"] == "files" {
        log("Windows -> Mac TCP files \(receivedFileDetail(imported))", to: logPath)
    } else {
        log("Windows -> Mac TCP \(imported["kind"] ?? "payload") (\(imported["bytes"] ?? "0")B)", to: logPath)
    }
}

func sendPayload(zipPath: String, connect: () throws -> Int32) throws -> [String: String]? {
    let data = try Data(contentsOf: URL(fileURLWithPath: zipPath))
    let fd = try connect()
    defer { Darwin.close(fd) }

    let header = "MOONCLIP 1 \(data.count)\n"
    try writeAll(fd: fd, data: Data(header.utf8))
    try writeAll(fd: fd, data: data)

    setReceiveTimeout(fd: fd, milliseconds: 8_000)
    guard let ackLine = try readOptionalLine(fd: fd) else {
        return nil
    }
    return parseAckLine(ackLine)
}

func listen(host: String, port: UInt16, runtimeDir: String, helper: String, maxBytes: UInt64, logPath: String) throws {
    let server = try bindSocket(host: host, port: port)
    defer { Darwin.close(server) }
    log("clipboard TCP receiver listening on \(host):\(port)", to: logPath)

    while true {
        let client = Darwin.accept(server, nil, nil)
        if client < 0 {
            continue
        }

        do {
            try receiveOne(fd: client, runtimeDir: runtimeDir, helper: helper, maxBytes: maxBytes, logPath: logPath)
        } catch ClipTcpError.protocolError(let message) where message == "unexpected eof" {
        } catch {
            log("clipboard TCP receive error: \(error)", to: logPath)
        }
        Darwin.close(client)
    }
}

do {
    guard CommandLine.arguments.count >= 2 else { throw ClipTcpError.usage }
    let command = CommandLine.arguments[1]
    switch command {
    case "self-test-b64-state":
        guard CommandLine.arguments.count == 2 else { throw ClipTcpError.usage }
        try runB64StateSelfTest()
    case "self-test-ack-path-output":
        guard CommandLine.arguments.count == 2 else { throw ClipTcpError.usage }
        try runAckPathOutputSelfTest()
    case "send":
        guard CommandLine.arguments.count == 5 else { throw ClipTcpError.usage }
        let port = try parsePort(CommandLine.arguments[3])
        let ack = try sendPayload(zipPath: CommandLine.arguments[4]) {
            try connectSocket(host: CommandLine.arguments[2], port: port)
        }
        if let ack { print(ackOutputLines(ack).joined(separator: "\n")) }
    case "send-socket":
        guard CommandLine.arguments.count == 4 else { throw ClipTcpError.usage }
        let ack = try sendPayload(zipPath: CommandLine.arguments[3]) {
            try connectSocket(path: CommandLine.arguments[2])
        }
        if let ack {
            print(ackOutputLines(ack).joined(separator: "\n"))
        }
    case "listen":
        guard CommandLine.arguments.count == 8 else { throw ClipTcpError.usage }
        try listen(
            host: CommandLine.arguments[2],
            port: try parsePort(CommandLine.arguments[3]),
            runtimeDir: CommandLine.arguments[4],
            helper: CommandLine.arguments[5],
            maxBytes: UInt64(CommandLine.arguments[6]) ?? 52_428_800,
            logPath: CommandLine.arguments[7])
    default:
        throw ClipTcpError.usage
    }
} catch let error as ClipTcpError {
    fputs("\(error.description)\n", stderr)
    exit(1)
} catch {
    fputs("\(error.localizedDescription)\n", stderr)
    exit(1)
}
