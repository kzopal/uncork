import Foundation

/// Where Uncork keeps everything. UNCORK_HOME overrides it (used by the tests).
public struct Paths: Sendable {
    public let root: URL
    public init(root: URL? = nil) {
        if let root { self.root = root }
        else if let custom = ProcessInfo.processInfo.environment["UNCORK_HOME"], !custom.isEmpty {
            self.root = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            #if os(macOS)
            self.root = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/Uncork", isDirectory: true)
            #else
            self.root = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".local/share/uncork", isDirectory: true)
            #endif
        }
    }
    public var engines: URL { root.appendingPathComponent("Engine", isDirectory: true) }
    public var downloads: URL { root.appendingPathComponent("Downloads", isDirectory: true) }
    public var games: URL { root.appendingPathComponent("Games", isDirectory: true) }
    public var templates: URL { root.appendingPathComponent("Templates", isDirectory: true) }
    public var tools: URL { root.appendingPathComponent("Tools", isDirectory: true) }
    public var library: URL { root.appendingPathComponent("library.json") }
    public var appleLicenseAccepted: URL { root.appendingPathComponent("apple-gptk-license-accepted") }

    public func gameFolder(_ id: UUID) -> URL { games.appendingPathComponent(id.uuidString, isDirectory: true) }
    public func prefix(_ id: UUID) -> URL { gameFolder(id).appendingPathComponent("prefix", isDirectory: true) }
    public func log(_ id: UUID) -> URL { gameFolder(id).appendingPathComponent("last-run.log") }
}

public struct UncorkError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
