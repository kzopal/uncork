import Foundation

public struct Game: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name: String
    public var exe: String
    public var arguments = ""
    public var environment: [String: String] = [:]
    public var graphics = GraphicsSettings()
    public var components: [String] = []   // Windows files it needs, installed before the first start
    public var mods: [Mod] = []
    public var msync = true
    public var advertiseAVX = true
    public var fastX87 = true   // 32-bit programs only
    public var added = Date()

    public init(name: String, exe: URL) { self.name = name; self.exe = exe.path }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        exe = try c.decode(String.self, forKey: .exe)
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        graphics = try c.decodeIfPresent(GraphicsSettings.self, forKey: .graphics) ?? GraphicsSettings()
        components = try c.decodeIfPresent([String].self, forKey: .components) ?? []
        mods = try c.decodeIfPresent([Mod].self, forKey: .mods) ?? []
        msync = try c.decodeIfPresent(Bool.self, forKey: .msync) ?? true
        advertiseAVX = try c.decodeIfPresent(Bool.self, forKey: .advertiseAVX) ?? true
        fastX87 = try c.decodeIfPresent(Bool.self, forKey: .fastX87) ?? true
        added = try c.decodeIfPresent(Date.self, forKey: .added) ?? Date()
    }
    public var exeURL: URL { URL(fileURLWithPath: exe) }

    /// "MyGame-Win64-Shipping.exe" in a folder "My Game" should be called "My Game".
    public static func suggestedName(for exe: URL) -> String {
        let stem = exe.deletingPathExtension().lastPathComponent
        let generic = ["game", "launcher", "start", "play", "main", "setup", "install", "run"]
        var name = stem
        if generic.contains(stem.lowercased()) || stem.lowercased().hasSuffix("-shipping") {
            let skip: Set<String> = ["win64", "win32", "binaries", "bin", "x64", "x86", "build", "game", "release"]
            var dir = exe.deletingLastPathComponent()
            while dir.path != "/", skip.contains(dir.lastPathComponent.lowercased()) { dir.deleteLastPathComponent() }
            // <Game>/<Project>/Binaries/Win64: the game's folder is the one holding Engine/.
            let parent = dir.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.appendingPathComponent("Engine").path) { dir = parent }
            if dir.path != "/", dir.lastPathComponent != "drive_c" { name = dir.lastPathComponent }
        }
        return name.replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// The list of games on disk.
public struct LibraryFile: Sendable {
    public let paths: Paths
    public init(paths: Paths) { self.paths = paths }

    public func load() throws -> [Game] {
        guard let data = try? Data(contentsOf: paths.library) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode([Game].self, from: data) } catch {
            // Never overwrite a list we couldn't read: set it aside so it can be recovered.
            let aside = paths.root.appendingPathComponent("library-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: paths.library, to: aside)
            throw UncorkError("The game list was damaged. It was kept as \(aside.lastPathComponent).")
        }
    }

    public func save(_ games: [Game]) throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(games).write(to: paths.library, options: .atomic)
    }
}
