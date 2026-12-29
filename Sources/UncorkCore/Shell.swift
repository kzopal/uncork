import Foundation

public enum Shell {
    /// libarchive's tar, which also reads and writes zip files. It is macOS's own tar.
    #if os(macOS)
    static let archiver = URL(fileURLWithPath: "/usr/bin/tar")
    #else
    static let archiver = URL(fileURLWithPath: "/usr/bin/bsdtar")
    #endif

    /// Runs a program and waits for it without blocking a thread. Output goes to `log` when
    /// given (appended), otherwise it is discarded.
    @discardableResult
    public static func run(_ tool: URL, _ args: [String], env: [String: String]? = nil, cwd: URL? = nil,
                           log: URL? = nil, onStart: ((Process) -> Void)? = nil) async throws -> Int32 {
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        if let env { p.environment = env }
        if let cwd { p.currentDirectoryURL = cwd }
        p.standardInput = FileHandle.nullDevice
        var handle: FileHandle?
        if let log {
            if !FileManager.default.fileExists(atPath: log.path) {
                try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = FileManager.default.createFile(atPath: log.path, contents: nil)
            }
            handle = try FileHandle(forWritingTo: log)
            _ = try handle?.seekToEnd()
        }
        p.standardOutput = handle ?? FileHandle.nullDevice
        p.standardError = handle ?? FileHandle.nullDevice
        defer { try? handle?.close() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Int32, Error>) in
                p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
                do { try p.run(); onStart?(p) } catch { p.terminationHandler = nil; c.resume(throwing: error) }
            }
        } onCancel: { if p.isRunning { p.terminate() } }
    }

    /// Short tools only (shasum): returns standard output.
    public static func capture(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UncorkError("\(tool) failed (\(p.terminationStatus))") }
        return String(decoding: data, as: UTF8.self)
    }

    /// Splits a launch-options string the way a shell would: spaces separate, quotes group.
    /// Backslashes stay literal, because these are usually Windows paths.
    public static func splitArguments(_ text: String) -> [String] {
        var out: [String] = [], current = "", quote: Character?, started = false
        for ch in text {
            if let q = quote { if ch == q { quote = nil } else { current.append(ch) } }
            else if ch == "\"" || ch == "'" { quote = ch; started = true }
            else if ch.isWhitespace { if started { out.append(current); current = ""; started = false } }
            else { current.append(ch); started = true }
        }
        if started { out.append(current) }
        return out
    }
}
