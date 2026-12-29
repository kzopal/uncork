import Foundation

/// A package is a zip (named .uncork or .zip) or a plain folder holding a game and an
/// uncork.json that says how to run it. Only "exe" is required in the settings.
public struct PackageSettings: Codable, Equatable, Sendable {
    public var format = 1
    public var name: String?
    public var exe: String                       // relative to uncork.json
    public var arguments = ""
    public var graphics = GraphicsSettings()
    public var components: [String] = []         // Winetricks names, installed before the first start
    public var environment: [String: String] = [:]
    public var mods: [Mod] = []                  // switches shown in the game's settings
    public var msync = true
    public var advertiseAVX = true
    public var fastX87 = true

    public init(exe: String) { self.exe = exe }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(Int.self, forKey: .format) ?? 1
        name = try c.decodeIfPresent(String.self, forKey: .name)
        exe = try c.decode(String.self, forKey: .exe)
        arguments = try c.decodeIfPresent(String.self, forKey: .arguments) ?? ""
        graphics = try c.decodeIfPresent(GraphicsSettings.self, forKey: .graphics) ?? GraphicsSettings()
        components = try c.decodeIfPresent([String].self, forKey: .components) ?? []
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        mods = try c.decodeIfPresent([Mod].self, forKey: .mods) ?? []
        msync = try c.decodeIfPresent(Bool.self, forKey: .msync) ?? true
        advertiseAVX = try c.decodeIfPresent(Bool.self, forKey: .advertiseAVX) ?? true
        fastX87 = try c.decodeIfPresent(Bool.self, forKey: .fastX87) ?? true
    }
}

public enum GamePackage {
    public static let settingsName = "uncork.json"

    public static func isPackage(_ file: URL) -> Bool { ["uncork", "zip"].contains(file.pathExtension.lowercased()) }

    /// Unpacks a package into the game's own folder and returns where its files are.
    public static func unpack(_ file: URL, for id: UUID, paths: Paths) async throws -> URL {
        let fm = FileManager.default, home = paths.gameFolder(id)
        let staging = home.appendingPathComponent(".unpacking", isDirectory: true)
        let files = home.appendingPathComponent("files", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            // libarchive's tar refuses entries that try to land outside the folder.
            guard try await Shell.run(Shell.archiver, ["-xf", file.path, "-C", staging.path]) == 0 else {
                throw UncorkError("Couldn't unpack \(file.lastPathComponent). It may be damaged, or the disk may be full.")
            }
            try fm.moveItem(at: staging, to: files)
        } catch {
            try? fm.removeItem(at: home)
            throw error
        }
        return files
    }

    /// The folder holding uncork.json: the given one, or the single folder inside it.
    static func root(of folder: URL) -> URL? {
        let fm = FileManager.default
        let has = { (u: URL) in fm.fileExists(atPath: u.appendingPathComponent(settingsName).path) }
        if has(folder) { return folder }
        let inside = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .filter { $0.lastPathComponent != "__MACOSX" }
        return inside.count == 1 && has(inside[0]) ? inside[0] : nil
    }

    /// The game a folder describes, or nil when it has no uncork.json.
    public static func game(in folder: URL, id: UUID) throws -> Game? {
        guard let root = root(of: folder) else { return nil }
        let settings: PackageSettings
        do { settings = try JSONDecoder().decode(PackageSettings.self, from: Data(contentsOf: root.appendingPathComponent(settingsName))) }
        catch { throw UncorkError("The package's \(settingsName) is damaged or has no \"exe\".") }
        guard settings.format == 1 else { throw UncorkError("This package needs a newer version of Uncork.") }

        let exe = try item(settings.exe, in: root)
        if let bad = settings.components.first(where: { !isComponent($0) }) { throw UncorkError("The package asks for an invalid component: \(bad)") }

        let name = settings.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var game = Game(name: name.isEmpty ? Game.suggestedName(for: exe) : name, exe: exe)
        game.id = id
        game.arguments = settings.arguments
        game.graphics = settings.graphics
        game.graphics.fpsCap = min(max(0, game.graphics.fpsCap), 1000)
        game.components = settings.components
        game.environment = settings.environment.filter { isShareable($0.key) }
        for var mod in settings.mods {
            guard !mod.name.isEmpty, !mod.line.isEmpty, !mod.line.contains(where: \.isNewline) else { throw UncorkError("The package has a mod that isn't set up right.") }
            mod.file = try item(mod.file, in: root).path
            game.mods.append(mod)
        }
        for i in game.mods.indices where game.mods[i].on { game.setMod(i, on: true) }
        game.msync = settings.msync
        game.advertiseAVX = settings.advertiseAVX
        game.fastX87 = settings.fastX87
        return game
    }

    /// A file named in uncork.json, which has to exist inside the package.
    private static func item(_ path: String, in root: URL) throws -> URL {
        let file = root.appendingPathComponent(path.replacingOccurrences(of: "\\", with: "/"))
        let real = file.resolvingSymlinksInPath().standardizedFileURL.path
        guard real.hasPrefix(root.resolvingSymlinksInPath().standardizedFileURL.path + "/") else {
            throw UncorkError("The package points at a file outside itself, so it wasn't added.")
        }
        guard FileManager.default.fileExists(atPath: real) else { throw UncorkError("The package needs \(path), but it isn't in there.") }
        return file.standardizedFileURL
    }

    /// Winetricks also runs script files given by path, so only plain names are allowed.
    static func isComponent(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy { ("a" ... "z").contains($0) || ("A" ... "Z").contains($0) || ("0" ... "9").contains($0) || $0 == "_" }
    }

    /// Variables that load Mac code or move Wine's folders never come from, or go into, a package.
    static func isShareable(_ key: String) -> Bool {
        let k = key.uppercased()
        let blocked = ["DYLD_", "LD_", "WINEPREFIX", "WINELOADER", "WINESERVER", "WINEDLLPATH", "CX_D3DMETALPATH", "GST_", "ROSETTA_X87"]
        return !["PATH", "HOME", "USER", "SHELL", "TMPDIR"].contains(k) && !blocked.contains { k.hasPrefix($0) }
    }

    /// The folder that most likely holds the whole game.
    public static func suggestedFolder(for game: Game) -> URL {
        let inner: Set<String> = ["win64", "win32", "binaries", "bin", "x64", "x86"]
        var folder = game.exeURL.deletingLastPathComponent()
        while folder.pathComponents.count > 2, inner.contains(folder.lastPathComponent.lowercased()) { folder.deleteLastPathComponent() }
        let parent = folder.deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: parent.appendingPathComponent("Engine").path) ? parent : folder
    }

    /// Writes a package with the game's whole folder and its current settings.
    public static func create(from game: Game, folder: URL, output: URL) async throws {
        let fm = FileManager.default
        let folder = folder.standardizedFileURL, exe = game.exeURL.standardizedFileURL.path
        guard exe.hasPrefix(folder.path + "/") else { throw UncorkError("\(game.exeURL.lastPathComponent) isn't inside \(folder.lastPathComponent). Choose the folder that holds the whole game.") }
        guard !output.standardizedFileURL.path.hasPrefix(folder.path + "/") else { throw UncorkError("Save the package outside the game's folder.") }

        var settings = PackageSettings(exe: "game/" + exe.dropFirst(folder.path.count + 1))
        settings.name = game.name
        settings.arguments = game.arguments
        settings.graphics = game.graphics
        settings.components = game.components
        settings.environment = game.environment.filter { isShareable($0.key) }
        for var mod in game.mods {
            let file = URL(fileURLWithPath: mod.file).standardizedFileURL.path
            guard file.hasPrefix(folder.path + "/") else { continue }
            mod.file = "game/" + file.dropFirst(folder.path.count + 1)
            settings.mods.append(mod)
        }
        settings.msync = game.msync
        settings.advertiseAVX = game.advertiseAVX
        settings.fastX87 = game.fastX87

        let temp = fm.temporaryDirectory.appendingPathComponent("uncork-package-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(settings).write(to: temp.appendingPathComponent(settingsName))
        // A link called "game" gives every package the same layout without copying the game. -H follows only that link.
        try fm.createSymbolicLink(at: temp.appendingPathComponent("game"), withDestinationURL: folder)
        let partial = output.deletingLastPathComponent().appendingPathComponent(".\(output.lastPathComponent).partial")
        defer { try? fm.removeItem(at: partial) }
        let status = try await Shell.run(Shell.archiver, ["-c", "-H", "--format", "zip", "--exclude", ".DS_Store",
                                                          "-f", partial.path, "-C", temp.path, settingsName, "game"])
        guard status == 0 else { throw UncorkError("Couldn't write the package. Is the disk full?") }
        if fm.fileExists(atPath: output.path) { try fm.removeItem(at: output) }
        try fm.moveItem(at: partial, to: output)
    }
}
