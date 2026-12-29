import SwiftUI
import AppKit
import UncorkCore

/// An installer the player opened, or a set of programs to pick the game from.
struct Incoming: Identifiable {
    var id = UUID()   // also the game's folder and environment
    let file: URL
    var found: [URL] = []
}

@MainActor
final class AppModel: ObservableObject {
    @Published var games: [Game] = []
    @Published var icons: [UUID: NSImage] = [:]
    @Published var running: Set<UUID> = []
    @Published var busy: [UUID: String] = [:]
    @Published var incoming: Incoming?
    @Published var working: String?
    @Published var setupProgress: Engine.Progress?
    @Published var ready = false
    @Published var showLicense = false
    @Published var licenseAccepted = false
    @Published var error: String?

    let paths = Paths()
    let runner: Runner
    private let library: LibraryFile
    private var waitingFiles: [URL] = []

    init() {
        runner = Runner(paths: paths)
        library = LibraryFile(paths: paths)
        do { games = try library.load() } catch { self.error = error.localizedDescription }
        ready = runner.engine.isInstalled && Engine.rosettaInstalled
        licenseAccepted = runner.engine.d3dMetalAllowed
        for game in games { loadIcon(game) }
    }

    func setUp() {
        guard setupProgress == nil else { return }
        setupProgress = Engine.Progress(fraction: 0, text: "Starting…")
        Task {
            defer { setupProgress = nil }
            do {
                if !Engine.rosettaInstalled {
                    setupProgress = Engine.Progress(fraction: 0, text: "Installing Rosetta…")
                    try await Engine.installRosetta()
                }
                try await runner.engine.install { step in
                    Task { @MainActor in if self.setupProgress != nil { self.setupProgress = step } }
                }
                ready = true
                showLicense = !licenseAccepted
                let files = waitingFiles
                waitingFiles = []
                open(files)
            } catch { self.error = error.localizedDescription }
        }
    }

    func acceptLicense() {
        do { try runner.engine.acceptAppleLicense(); licenseAccepted = true; showLicense = false }
        catch { self.error = error.localizedDescription }
    }

    // MARK: adding

    func open(_ files: [URL]) {
        guard !files.isEmpty else { return }
        guard ready else { waitingFiles += files; return }
        if let package = files.first(where: { GamePackage.isPackage($0) || $0.hasDirectoryPath }) { addPackage(package); return }
        guard let file = files.first(where: { ["exe", "msi", "bat"].contains($0.pathExtension.lowercased()) }) else {
            error = "That isn't a Windows game (.exe or .msi) or a package."
            return
        }
        if let known = games.first(where: { $0.exe == file.path }) { play(known); return }
        if Detect.looksLikeInstaller(file) { incoming = Incoming(file: file) } else { add(file, id: UUID()) }
    }

    func add(_ exe: URL, id: UUID) {
        var game = Game(name: Game.suggestedName(for: exe), exe: exe)
        game.id = id
        add(game)
    }

    private func add(_ game: Game) {
        games.append(game)
        save()
        loadIcon(game)
    }

    /// A package file is unpacked into Uncork's folder; a folder is used where it is.
    private func addPackage(_ source: URL) {
        guard working == nil else { error = "Wait for the current one to finish first."; return }
        working = "Adding \(source.lastPathComponent)…"
        Task {
            defer { working = nil }
            let id = UUID()
            do {
                let files = source.hasDirectoryPath ? source : try await GamePackage.unpack(source, for: id, paths: paths)
                do {
                    if let game = try GamePackage.game(in: files, id: id) { add(game); return }
                    // No settings inside: treat it as a plain game folder.
                    let found = Detect.programs(in: files)
                    if found.isEmpty { throw UncorkError("There's no Windows program in \(source.lastPathComponent).") }
                    if found.count == 1 { add(found[0], id: id) } else { incoming = Incoming(id: id, file: source, found: found) }
                } catch {
                    discard(id)
                    throw error
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    /// Drops the files of a game that was never added.
    func discard(_ id: UUID) {
        guard !games.contains(where: { $0.id == id }) else { return }
        try? FileManager.default.trashItem(at: paths.gameFolder(id), resultingItemURL: nil)
    }

    func makePackage(_ edited: Game) {
        guard working == nil else { error = "Wait for the current one to finish first."; return }
        var game = edited
        game.components = games.first { $0.id == edited.id }?.components ?? edited.components
        let open = NSOpenPanel()
        open.message = "Choose the folder that holds the whole game"
        open.prompt = "Use This Folder"
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.directoryURL = GamePackage.suggestedFolder(for: game)
        guard open.runModal() == .OK, let folder = open.url else { return }
        let save = NSSavePanel()
        save.nameFieldStringValue = game.name.replacingOccurrences(of: "/", with: "-") + ".uncork"
        guard save.runModal() == .OK, var output = save.url else { return }
        if output.pathExtension.lowercased() != "uncork" { output.appendPathExtension("uncork") }
        working = "Packing \(game.name)…"
        Task {
            defer { working = nil }
            do {
                try await GamePackage.create(from: game, folder: folder, output: output)
                NSWorkspace.shared.activateFileViewerSelecting([output])
            } catch { self.error = error.localizedDescription }
        }
    }

    func runInstaller(_ item: Incoming) {
        incoming = nil
        working = "Running \(item.file.lastPathComponent)…"
        Task {
            defer { working = nil }
            do {
                let found = try await runner.install(item.file, for: item.id)
                if found.isEmpty { error = "The installer closed without installing a game." }
                else if found.count == 1 { add(found[0], id: item.id) }
                else {
                    var next = item
                    next.found = found
                    incoming = next
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func pickGame() {
        let panel = NSOpenPanel()
        panel.message = "Choose a Windows game, an installer, a package or a game folder"
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { open(panel.urls) }
    }

    // MARK: playing

    func play(_ game: Game) {
        guard !running.contains(game.id), busy[game.id] == nil else { return }
        if Runner.resolve(game) == .d3dmetal, !licenseAccepted { showLicense = true; return }
        busy[game.id] = "Starting…"
        Task {
            do {
                try await runner.prepare(game) { text in
                    await MainActor.run { self.busy[game.id] = text }
                }
                busy[game.id] = nil
                running.insert(game.id)
                try await runner.play(game)
            } catch { self.error = error.localizedDescription }
            busy[game.id] = nil
            running.remove(game.id)
        }
    }

    func stop(_ game: Game) {
        Task { do { try await runner.stop(game.id) } catch { self.error = error.localizedDescription } }
    }

    func installComponent(_ verb: String, for game: Game) {
        guard busy[game.id] == nil, !running.contains(game.id) else { return }
        busy[game.id] = "Installing \(verb)…"
        Task {
            do {
                try await runner.installComponent(verb, for: game.id)
                if let i = games.firstIndex(where: { $0.id == game.id }), !games[i].components.contains(verb) {
                    games[i].components.append(verb)
                    save()
                }
            } catch { self.error = error.localizedDescription }
            busy[game.id] = nil
        }
    }

    // MARK: editing

    func update(_ game: Game) {
        guard let i = games.firstIndex(where: { $0.id == game.id }) else { return }
        let components = games[i].components   // may have grown while the settings were open
        games[i] = game
        games[i].components = components
        save()
    }

    /// The game's Windows environment can hold saves, so it goes to the Trash and can be put back.
    func remove(_ game: Game) {
        do {
            let folder = paths.gameFolder(game.id)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.trashItem(at: folder, resultingItemURL: nil) }
            games.removeAll { $0.id == game.id }
            save()
        } catch { self.error = "Couldn't move \(game.name) to the Trash: \(error.localizedDescription)" }
    }

    func showLog(_ game: Game) {
        let log = paths.log(game.id)
        if FileManager.default.fileExists(atPath: log.path) { NSWorkspace.shared.open(log) }
        else { error = "There's no log until the game has been started once." }
    }

    private func save() {
        do { try library.save(games) } catch { self.error = "Couldn't save the game list: \(error.localizedDescription)" }
    }

    private func loadIcon(_ game: Game) {
        if let data = (try? WindowsProgram(url: game.exeURL))?.iconFile() { icons[game.id] = NSImage(data: data) }
    }
}
