import Foundation

/// Creates each game's own Windows environment and runs programs in it.
public struct Runner: Sendable {
    public let paths: Paths
    public let engine: Engine
    public init(paths: Paths) { self.paths = paths; engine = Engine(paths: paths) }

    var template: URL { paths.templates.appendingPathComponent(Engine.version, isDirectory: true) }

    /// Setting up Windows takes a while, so it happens once; each game gets a copy. On the Mac's
    /// disk format a copy shares its data with the original until something changes.
    public func preparePrefix(_ id: UUID) async throws {
        let fm = FileManager.default, prefix = paths.prefix(id)
        let marker = prefix.appendingPathComponent(".uncork-engine")
        if fm.fileExists(atPath: prefix.path) {
            // Made with an older engine: let the new Wine update its own files. Games and saves stay.
            if (try? String(contentsOf: marker, encoding: .utf8)) == Engine.version { return }
            try await setUpWindows(prefix)
            return
        }
        if !fm.fileExists(atPath: template.path) { try await buildTemplate() }
        try fm.createDirectory(at: paths.gameFolder(id), withIntermediateDirectories: true)
        let copy = paths.gameFolder(id).appendingPathComponent(".prefix-\(UUID().uuidString)")
        #if os(macOS)
        let flags = "-cR"
        #else
        let flags = "-R"
        #endif
        guard try await Shell.run(URL(fileURLWithPath: "/bin/cp"), [flags, template.path, copy.path]) == 0 else {
            try? fm.removeItem(at: copy)
            throw UncorkError("Couldn't create the game's Windows environment. Is the disk full?")
        }
        try fm.moveItem(at: copy, to: prefix)
    }

    func buildTemplate() async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.templates, withIntermediateDirectories: true)
        let building = paths.templates.appendingPathComponent(".building-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: building) }
        // Wine links these to the Mac's own folders unless they already exist. Real folders keep
        // games out of the user's Documents (and avoid macOS permission prompts).
        let user = ProcessInfo.processInfo.environment["USER"] ?? NSUserName()
        for folder in ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos"] {
            try fm.createDirectory(at: building.appendingPathComponent("drive_c/users/\(user)/\(folder)"), withIntermediateDirectories: true)
        }
        try await setUpWindows(building)
        try fm.moveItem(at: building, to: template)
    }

    private func setUpWindows(_ prefix: URL) async throws {
        let fm = FileManager.default
        let env = Launch.baseEnvironment(engine: engine, prefix: prefix, msync: true)
        let log = paths.root.appendingPathComponent("windows-setup.log")
        try? fm.removeItem(at: log)
        let status = try await Shell.run(engine.wine, ["wineboot", "-u"], env: env, log: log)
        _ = try await Shell.run(engine.wineserver, ["-w"], env: env, log: log)
        // wineboot can report success without its 32-bit half, so look at the result itself.
        let windows = prefix.appendingPathComponent("drive_c/windows")
        for part in ["system32/kernel32.dll", "syswow64/kernel32.dll"] where !fm.fileExists(atPath: windows.appendingPathComponent(part).path) {
            throw UncorkError("Windows setup failed (exit \(status), missing \(part)). See \(log.path)")
        }
        try Data(Engine.version.utf8).write(to: prefix.appendingPathComponent(".uncork-engine"))
    }

    /// Everything a game needs before it starts: its Windows environment and its components.
    public func prepare(_ game: Game, status: @Sendable (String) async -> Void = { _ in }) async throws {
        try await preparePrefix(game.id)
        for verb in game.components where !installedComponents(game.id).contains(verb) {
            await status("Installing \(verb)…")
            try await installComponent(verb, for: game.id)
        }
    }

    private func componentList(_ id: UUID) -> URL { paths.prefix(id).appendingPathComponent(".uncork-components") }

    func installedComponents(_ id: UUID) -> [String] {
        ((try? String(contentsOf: componentList(id), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Remembered inside the environment itself, so a fresh environment gets them again.
    public func installComponent(_ verb: String, for id: UUID) async throws {
        try await winetricks([verb], for: id)
        let all = installedComponents(id).filter { $0 != verb } + [verb]
        try Data(all.joined(separator: "\n").utf8).write(to: componentList(id), options: .atomic)
    }

    /// Runs a game until every program it started has quit.
    public func play(_ game: Game) async throws {
        guard FileManager.default.fileExists(atPath: game.exe) else {
            throw UncorkError("\(game.exeURL.lastPathComponent) isn't there any more. Was the game moved, or is its drive unplugged?")
        }
        let renderer = Self.resolve(game)
        if renderer == .d3dmetal, !engine.d3dMetalAllowed {
            throw UncorkError("\(game.name) needs Apple's D3DMetal. Accept its license in Uncork's settings, then press Play again.")
        }
        let prefix = paths.prefix(game.id)
        try await prepare(game)
        try Mod.apply(game.mods)
        let env = Launch.gameEnvironment(engine: engine, game: game, prefix: prefix, renderer: renderer, x87: await useX87(game))
        let log = paths.log(game.id)
        try? FileManager.default.removeItem(at: log)
        try await applyRetina(game.graphics.retina, prefix: prefix, env: env, log: log)
        let args = Launch.wineArguments(file: game.exeURL, arguments: Shell.splitArguments(game.arguments))
        let started = Date()
        let status = try await Shell.run(engine.wine, args, env: env, cwd: game.exeURL.deletingLastPathComponent(), log: log)
        // Launchers hand over to the game and quit; the server lives until the last program ends.
        _ = try await Shell.run(engine.wineserver, ["-w"], env: env, log: log)
        if status != 0, Date().timeIntervalSince(started) < 15 {
            throw UncorkError("\(game.name) quit right away (exit \(status)). Try another renderer in its settings, or look at its log.")
        }
    }

    /// The speed-up relies on how this Mac's Rosetta works, so it's asked first whether it can.
    func useX87(_ game: Game) async -> Bool {
        guard game.fastX87, (try? WindowsProgram(url: game.exeURL))?.is64Bit == false,
              FileManager.default.isExecutableFile(atPath: engine.x87Sidecar.path) else { return false }
        return (try? await Shell.run(engine.x87Sidecar, ["--probe"])) == 0
    }

    public static func resolve(_ game: Game) -> Renderer {
        game.graphics.renderer == .automatic ? Detect.renderer(for: game.exeURL).renderer : game.graphics.renderer
    }

    /// Runs an installer in a game's environment and lists what it installed.
    public func install(_ file: URL, for id: UUID) async throws -> [URL] {
        let prefix = paths.prefix(id)
        try await preparePrefix(id)
        let before = Set(Detect.installedPrograms(in: prefix))
        let env = Launch.baseEnvironment(engine: engine, prefix: prefix, msync: true)
        _ = try await Shell.run(engine.wine, Launch.wineArguments(file: file, arguments: []), env: env,
                                cwd: file.deletingLastPathComponent(), log: paths.log(id))
        _ = try await Shell.run(engine.wineserver, ["-w"], env: env, log: paths.log(id))
        return Detect.installedPrograms(in: prefix).filter { !before.contains($0) }
    }

    func applyRetina(_ on: Bool, prefix: URL, env: [String: String], log: URL) async throws {
        // Starting Wine just to rewrite the same value would slow every launch.
        let marker = prefix.appendingPathComponent(".uncork-retina"), wanted = on ? "Y" : "N"
        let current = (try? String(contentsOf: marker, encoding: .utf8)) ?? "N"
        guard current != wanted else { return }
        let status = try await Shell.run(engine.wine, ["reg", "add", "HKCU\\Software\\Wine\\Mac Driver", "/v", "RetinaMode",
                                                       "/t", "REG_SZ", "/d", wanted, "/f"], env: env, log: log)
        if status == 0 { try Data(wanted.utf8).write(to: marker) }
    }

    /// Ends everything running in a game's environment.
    public func stop(_ id: UUID) async throws {
        let env = Launch.baseEnvironment(engine: engine, prefix: paths.prefix(id), msync: true)
        _ = try await Shell.run(engine.wineserver, ["-k"], env: env)
    }

    /// Installs Windows components (vcrun2022, dotnet48…) with Winetricks.
    func winetricks(_ verbs: [String], for id: UUID) async throws {
        try await preparePrefix(id)
        var env = Launch.baseEnvironment(engine: engine, prefix: paths.prefix(id), msync: true)
        try FileManager.default.createDirectory(at: paths.tools, withIntermediateDirectories: true)
        // macOS strips DYLD_* from scripts like winetricks, so a wrapper puts them back for Wine
        // (the approach of Highball's WinetricksWine.swift).
        func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let exports = env.filter { $0.key.hasPrefix("DYLD_") }.sorted { $0.key < $1.key }.map { "export \($0.key)=\(quoted($0.value))" }
        try script("wine", "#!/bin/sh\n" + exports.joined(separator: "\n") + "\nexec \(quoted(engine.wine.path)) \"$@\"\n")
        try script("cabextract", Self.cabextract)
        // A real cabextract from Homebrew goes first; the stand-in covers Macs without one.
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + env["PATH"]! + ":" + paths.tools.path
        env["WINE"] = paths.tools.appendingPathComponent("wine").path
        env["WINESERVER"] = engine.wineserver.path
        env["WINETRICKS_LATEST_VERSION_CHECK"] = "disabled"
        let status = try await Shell.run(engine.winetricks, ["--unattended"] + verbs, env: env, log: paths.log(id))
        guard status == 0 else { throw UncorkError("Couldn't install \(verbs.joined(separator: ", ")). The log has the details.") }
    }

    private func script(_ name: String, _ text: String) throws {
        let file = paths.tools.appendingPathComponent(name)
        try Data(text.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// macOS has no cabextract, but its tar reads cabinet files. Handles the options winetricks uses.
    static let cabextract = #"""
    #!/bin/bash
    # Uncork's stand-in for cabextract, built on libarchive's tar.
    dir=. lower= pattern= files=()
    while [ $# -gt 0 ]; do
      case "$1" in
        -d|--directory) dir=$2; shift ;;
        --directory=*) dir=${1#*=} ;;
        -F|--filter) pattern=$2; shift ;;
        --filter=*) pattern=${1#*=} ;;
        -L|--lowercase) lower=1 ;;
        -*) ;;
        *) files+=("$1") ;;
      esac
      shift
    done
    tar=/usr/bin/tar; [ -x /usr/bin/bsdtar ] && tar=/usr/bin/bsdtar
    mkdir -p "$dir" || exit 1
    dir=$(cd "$dir" && pwd) || exit 1
    tmp=$(mktemp -d "$dir/.cab.XXXXXX") || exit 1
    trap 'rm -rf "$tmp"' EXIT
    shopt -s nocasematch
    for f in "${files[@]}"; do
      "$tar" -xf "$f" -C "$tmp" || exit 1
    done
    cd "$tmp" || exit 1
    find . -type f | while IFS= read -r f; do
      f=${f#./}
      [ -n "$pattern" ] && [[ "$f" != $pattern && "${f##*/}" != $pattern ]] && continue
      out=$f; [ -n "$lower" ] && out=$(printf %s "$f" | tr '[:upper:]' '[:lower:]')
      case "$out" in */*) mkdir -p "../${out%/*}" ;; esac
      mv -f "$f" "../$out" || exit 1
    done
    """#
}
