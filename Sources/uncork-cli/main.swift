// A small command line for testing and troubleshooting: the app uses the same code.
import Foundation
import UncorkCore

let args = Array(CommandLine.arguments.dropFirst())
let paths = Paths(), runner = Runner(paths: paths)

func fileArgument() -> URL {
    guard args.count > 1 else { print("Which file?"); exit(2) }
    return URL(fileURLWithPath: args[1])
}

do {
    switch args.first {
    case "doctor":
        print("Folder:   \(paths.root.path)")
        print("Rosetta:  \(Engine.rosettaInstalled ? "installed" : "missing")")
        print("Engine:   \(runner.engine.isInstalled ? Engine.version : "not installed (run: uncork-cli setup)")")
        print("D3DMetal: \(runner.engine.d3dMetalAllowed ? "license accepted" : "license not accepted (DirectX 12 off)")")
    case "setup":
        try await runner.engine.install { print(String(format: "%3.0f%%  ", $0.fraction * 100) + $0.text) }
    case "inspect":
        let file = fileArgument(), program = try WindowsProgram(url: file), d = Detect.renderer(for: file)
        print("\(Game.suggestedName(for: file)): \(d.summary) → \(d.renderer.label); icon \(program.iconFile()?.count ?? 0) bytes")
    case "env":
        let game = Game(name: "test", exe: fileArgument())
        for (k, v) in Launch.gameEnvironment(engine: runner.engine, game: game, prefix: paths.prefix(game.id),
                                             renderer: Runner.resolve(game)).sorted(by: { $0.key < $1.key }) { print("\(k)=\(v)") }
    case "run":
        // Reuses the library's entry for the file, so repeated runs share one environment.
        let file = fileArgument(), list = LibraryFile(paths: paths)
        var games = try list.load()
        let game = games.first { $0.exe == file.path } ?? Game(name: Game.suggestedName(for: file), exe: file)
        if !games.contains(where: { $0.id == game.id }) { games.append(game); try list.save(games) }
        print("Starting \(game.name) with \(Runner.resolve(game).label). Log: \(paths.log(game.id).path)")
        try await runner.play(game)
    case "import":
        let id = UUID(), list = LibraryFile(paths: paths)
        let files = try await GamePackage.unpack(fileArgument(), for: id, paths: paths)
        guard let game = try GamePackage.game(in: files, id: id) else { throw UncorkError("No \(GamePackage.settingsName) in the package.") }
        try list.save(try list.load() + [game])
        print("Added \(game.name) with \(Runner.resolve(game).label)\n\(game.exe)")
    default:
        print("uncork-cli doctor | setup | inspect FILE | env FILE | import PACKAGE | run FILE")
    }
} catch {
    FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
