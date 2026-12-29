import XCTest
@testable import UncorkCore

final class UncorkCoreTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("uncork-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: dir) }

    // MARK: helpers

    static func le(_ v: Int, _ n: Int) -> [UInt8] { (0 ..< n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }

    /// The smallest file with valid headers, an import table and one icon.
    func pe(wide: Bool = true, imports: [String], delay: [String] = [], icon: [UInt8]? = nil) -> Data {
        var f = [UInt8](repeating: 0, count: 0x4000)
        func put(_ at: Int, _ v: Int, _ n: Int) { f.replaceSubrange(at ..< at + n, with: Self.le(v, n)) }
        let pe = 0x80, opt = pe + 24, optSize = wide ? 240 : 224, base = 0x1000, raw = 0x400
        put(0, 0x5A4D, 2); put(0x3C, pe, 4); put(pe, 0x4550, 4); put(pe + 6, 1, 2); put(pe + 20, optSize, 2)
        put(opt, wide ? 0x20B : 0x10B, 2)
        put(opt + (wide ? 108 : 92), 16, 4)
        let dirs = opt + (wide ? 112 : 96), sec = opt + optSize
        put(sec + 8, 0x3000, 4); put(sec + 12, base, 4); put(sec + 16, 0x3000, 4); put(sec + 20, raw, 4)
        var strings = 0x800
        func name(_ s: String) -> Int {
            let at = strings; f.replaceSubrange(raw + at ..< raw + at + s.utf8.count, with: Array(s.utf8)); strings += s.utf8.count + 1
            return base + at
        }
        put(dirs + 8, base, 4)
        for (i, s) in imports.enumerated() { put(raw + i * 20 + 12, name(s), 4) }
        put(dirs + 13 * 8, base + 0x400, 4)
        for (i, s) in delay.enumerated() { put(raw + 0x400 + i * 32, 1, 4); put(raw + 0x400 + i * 32 + 4, name(s), 4) }
        if let icon {
            let r = raw + 0x1000; put(dirs + 16, base + 0x1000, 4)
            func table(_ at: Int, _ rows: [(Int, Int)]) { put(r + at + 14, rows.count, 2); for (i, e) in rows.enumerated() { put(r + at + 16 + i * 8, e.0, 4); put(r + at + 20 + i * 8, e.1, 4) } }
            let sub = 0x8000_0000
            table(0, [(3, sub | 0x40), (14, sub | 0x80)])
            table(0x40, [(1, sub | 0x60)]); table(0x60, [(1033, 0xC0)])
            table(0x80, [(1, sub | 0xA0)]); table(0xA0, [(1033, 0xD0)])
            put(r + 0xC0, base + 0x1200, 4); put(r + 0xC4, icon.count, 4)
            put(r + 0xD0, base + 0x1100, 4); put(r + 0xD4, 20, 4)
            var group: [UInt8] = [0, 0, 1, 0, 1, 0, 32, 32, 0, 0, 1, 0, 32, 0]
            group += Self.le(icon.count, 4)
            group += Self.le(1, 2)
            f.replaceSubrange(raw + 0x1100 ..< raw + 0x1100 + group.count, with: group)
            f.replaceSubrange(raw + 0x1200 ..< raw + 0x1200 + icon.count, with: icon)
        }
        return Data(f)
    }

    @discardableResult func write(_ path: String, _ data: Data) throws -> URL {
        let url = dir.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// An engine whose "wine" is a script that records how it was called.
    func fakeEngine(exit code: Int = 0) throws -> Runner {
        let runner = Runner(paths: Paths(root: dir.appendingPathComponent("home")))
        let wine = """
        #!/bin/sh
        echo "$@" >> "\(dir.path)/calls"
        case "$1" in
          wineboot) mkdir -p "$WINEPREFIX/drive_c/windows/system32" "$WINEPREFIX/drive_c/windows/syswow64"
            touch "$WINEPREFIX/drive_c/windows/system32/kernel32.dll" "$WINEPREFIX/drive_c/windows/syswow64/kernel32.dll" ;;
          */setup.exe) mkdir -p "$WINEPREFIX/drive_c/Games/Fun"; echo big > "$WINEPREFIX/drive_c/Games/Fun/Fun.exe"
            touch "$WINEPREFIX/drive_c/Games/Fun/unins000.exe" ;;
          reg) ;;
          *) pwd > "\(dir.path)/cwd"; echo "$WINEDLLPATH_PREPEND" > "\(dir.path)/dllpath"; exit \(code) ;;
        esac
        """
        for (file, text) in [(runner.engine.wine, wine), (runner.engine.wineserver, "#!/bin/sh\n")] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        return runner
    }
    func calls() -> [String] { ((try? String(contentsOf: dir.appendingPathComponent("calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    // MARK: reading programs

    func testReadsImportsAndBitness() throws {
        let p = try WindowsProgram(url: write("a.exe", pe(imports: ["KERNEL32.dll", "D3D11.dll"], delay: ["d3d12.dll"])))
        XCTAssertTrue(p.is64Bit)
        XCTAssertEqual(p.imports, ["kernel32.dll", "d3d11.dll"])
        XCTAssertEqual(p.delayImports, ["d3d12.dll"])
        XCTAssertFalse(try WindowsProgram(url: write("b.exe", pe(wide: false, imports: ["d3d9.dll"]))).is64Bit)
    }

    func testIconBecomesIcoFile() throws {
        let pixels: [UInt8] = Array(1 ... 40)
        let ico = try XCTUnwrap(WindowsProgram(url: write("a.exe", pe(imports: ["x.dll"], icon: pixels))).iconFile())
        XCTAssertEqual(Array(ico.prefix(6)), [0, 0, 1, 0, 1, 0])
        XCTAssertEqual(Array(ico.dropFirst(14).prefix(8)), Self.le(40, 4) + Self.le(22, 4))
        XCTAssertEqual(Array(ico.dropFirst(22)), pixels)
    }

    func testDamagedFilesNeverCrash() throws {
        XCTAssertThrowsError(try WindowsProgram(url: write("t.exe", Data("hello".utf8))))
        XCTAssertThrowsError(try WindowsProgram(url: write("e.exe", Data())))
        let good = [UInt8](pe(imports: ["d3d11.dll"], delay: ["d3d12.dll"], icon: Array(1 ... 40)))
        var rng = SystemRandomNumberGenerator()
        for i in 0 ..< 3000 {
            var bad = good
            for _ in 0 ..< 12 { bad[Int.random(in: 0 ..< (i % 2 == 0 ? 0x200 : 0x1700), using: &rng)] = UInt8.random(in: 0 ... 255, using: &rng) }
            if i % 5 == 0 { bad.removeLast(Int.random(in: 1 ..< bad.count, using: &rng)) }
            let url = try write("fuzz.exe", Data(bad))
            if let p = try? WindowsProgram(url: url) { _ = p.iconFile() }
        }
    }

    // MARK: choosing a renderer

    func testDetection() throws {
        func pick(_ path: String) -> Renderer { Detect.renderer(for: dir.appendingPathComponent(path)).renderer }
        try write("dx12/g.exe", pe(imports: ["d3d12.dll", "dxgi.dll"]))
        try write("dx11/g.exe", pe(imports: ["d3d11.dll"]))
        try write("both/g.exe", pe(imports: ["d3d11.dll"], delay: ["d3d12.dll"]))
        try write("agility/g.exe", pe(imports: ["d3d11.dll"])); try write("agility/D3D12/D3D12Core.dll", Data())
        try write("old/g.exe", pe(wide: false, imports: ["d3d9.dll"]))
        try write("unity/g.exe", pe(imports: ["UnityPlayer.dll"])); try write("unity/UnityPlayer.dll", pe(imports: ["d3d12.dll"]))
        try write("ue/Game.exe", pe(imports: ["kernel32.dll"])); try write("ue/Engine/Binaries/x", Data())
        try write("ue/Proj/Binaries/Win64/Proj-Win64-Shipping.exe", pe(imports: ["d3d12.dll"]))
        XCTAssertEqual(pick("dx12/g.exe"), .d3dmetal)
        XCTAssertEqual(pick("dx11/g.exe"), .dxmt)
        XCTAssertEqual(pick("both/g.exe"), .dxmt)
        XCTAssertEqual(pick("agility/g.exe"), .d3dmetal)
        XCTAssertEqual(pick("old/g.exe"), .wined3d)
        XCTAssertEqual(pick("unity/g.exe"), .d3dmetal)
        XCTAssertEqual(pick("ue/Game.exe"), .d3dmetal)
    }

    func testNames() throws {
        try write("My Game/Engine/Binaries/x", Data())
        XCTAssertEqual(Game.suggestedName(for: dir.appendingPathComponent("My Game/Proj/Binaries/Win64/Proj-Win64-Shipping.exe")), "My Game")
        XCTAssertEqual(Game.suggestedName(for: URL(fileURLWithPath: "/g/Cool_Game.exe")), "Cool Game")
        XCTAssertEqual(Game.suggestedName(for: URL(fileURLWithPath: "/g/Cool Game/bin/launcher.exe")), "Cool Game")
    }

    // MARK: environment

    func testEnvironmentPerRenderer() {
        let paths = Paths(root: dir), engine = Engine(paths: paths)
        var game = Game(name: "g", exe: URL(fileURLWithPath: "/g/g.exe"))
        func env(_ r: Renderer) -> [String: String] { Launch.gameEnvironment(engine: engine, game: game, prefix: dir, renderer: r, inherited: ["HOME": "/h", "SECRET": "x"]) }
        XCTAssertNil(env(.dxmt)["SECRET"])
        XCTAssertEqual(env(.dxmt)["WINEMSYNC"], "1")
        XCTAssertTrue(env(.dxmt)["WINEDLLPATH_PREPEND"]!.hasSuffix(engine.folder.path + "/dxmt"))
        XCTAssertTrue(env(.d3dmetal)["WINEDLLPATH_PREPEND"]!.contains("/renderer/d3dmetal/wine:"))
        XCTAssertTrue(env(.d3dmetal)["DYLD_FALLBACK_LIBRARY_PATH"]!.hasSuffix("/renderer/d3dmetal/external"))
        XCTAssertNil(env(.wined3d)["WINEDLLPATH_PREPEND"])
        game.graphics.fpsCap = 60; game.graphics.metalFXUpscaling = true; game.graphics.rayTracing = true; game.graphics.performanceHUD = true
        XCTAssertEqual(env(.dxmt)["DXMT_CONFIG"], "d3d11.preferredMaxFrameRate=60;d3d11.metalSpatialUpscaleFactor=2.0;")
        XCTAssertNil(env(.dxmt)["D3DM_SUPPORT_DXR"])
        XCTAssertEqual(env(.d3dmetal)["D3DM_SUPPORT_DXR"], "1")
        XCTAssertNil(env(.d3dmetal)["DXMT_CONFIG"])
        XCTAssertEqual(env(.dxvk)["DXVK_FRAME_RATE"], "60")
        XCTAssertEqual(env(.dxvk)["MTL_HUD_ENABLED"], "1")
        game.environment = ["WINEDLLOVERRIDES": "dinput8=n,b", "WINEMSYNC": "0"]
        XCTAssertEqual(env(.dxmt)["WINEDLLOVERRIDES"], "winemenubuilder.exe=d;dinput8=n,b")
        XCTAssertEqual(env(.dxmt)["WINEMSYNC"], "0")
    }

    func testArguments() {
        XCTAssertEqual(Shell.splitArguments(#"-w 1920 --dir "C:\My Games" '' "#), ["-w", "1920", "--dir", #"C:\My Games"#, ""])
        XCTAssertEqual(Launch.wineArguments(file: URL(fileURLWithPath: "/a b/x.msi"), arguments: []), ["msiexec", "/i", #"Z:\a b\x.msi"#])
    }

    // MARK: running

    func testInstallThenPlay() async throws {
        let runner = try fakeEngine(), id = UUID()
        let found = try await runner.install(write("dl/setup.exe", Data()), for: id)
        XCTAssertEqual(found.map(\.lastPathComponent), ["Fun.exe"])
        var game = Game(name: "Fun", exe: found[0]); game.id = id; game.graphics.retina = true; game.arguments = "-x"
        try await runner.play(game)
        try await runner.play(game)
        // Windows is set up once, and Retina is only written when it changes.
        XCTAssertEqual(calls().filter { $0.hasPrefix("wineboot") }.count, 1)
        XCTAssertEqual(calls().filter { $0.hasPrefix("reg") }.count, 1)
        XCTAssertTrue(calls().last!.hasSuffix("Fun.exe -x"))
        XCTAssertTrue(try String(contentsOf: dir.appendingPathComponent("cwd"), encoding: .utf8).contains("/Games/Fun"))
        // A second game reuses the template but gets its own copy.
        let other = Game(name: "o", exe: try write("o/o.exe", pe(imports: ["d3d11.dll"])))
        try await runner.play(other)
        XCTAssertEqual(calls().filter { $0.hasPrefix("wineboot") }.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: runner.paths.prefix(other.id).appendingPathComponent("drive_c/Games").path))
    }

    /// A game added with an older engine keeps its files and gets its Windows files updated once.
    func testOldEnvironmentIsUpdated() async throws {
        let runner = try fakeEngine(), game = Game(name: "g", exe: try write("g/g.exe", pe(wide: false, imports: ["d3d9.dll"])))
        let save = runner.paths.prefix(game.id).appendingPathComponent("drive_c/users/me/Documents/save.dat")
        try FileManager.default.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("save".utf8).write(to: save)
        try await runner.play(game); try await runner.play(game)
        XCTAssertEqual(calls().filter { $0.hasPrefix("wineboot") }.count, 1)
        XCTAssertEqual(try String(contentsOf: save, encoding: .utf8), "save")
    }

    func testX87SpeedUp() async throws {
        let runner = try fakeEngine(), tool = runner.engine.x87Sidecar
        func sidecar(_ code: Int) throws {
            try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit \(code)\n".utf8).write(to: tool)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        }
        var old = Game(name: "o", exe: try write("o.exe", pe(wide: false, imports: []))), new = Game(name: "n", exe: try write("n.exe", pe(imports: [])))
        let without = await runner.useX87(old); XCTAssertFalse(without)   // engine has no sidecar
        try sidecar(1); let unsupported = await runner.useX87(old); XCTAssertFalse(unsupported)
        try sidecar(0); let on = await runner.useX87(old); XCTAssertTrue(on)
        let wide = await runner.useX87(new); XCTAssertFalse(wide)
        old.fastX87 = false; new.fastX87 = true
        let off = await runner.useX87(old); XCTAssertFalse(off)
        func env(_ x: Bool) -> String? { Launch.gameEnvironment(engine: runner.engine, game: old, prefix: dir, renderer: .wined3d, x87: x)["ROSETTA_X87_PATH"] }
        XCTAssertEqual(env(true), tool.path); XCTAssertNil(env(false))
    }

    func testPlayReportsProblems() async throws {
        let runner = try fakeEngine(exit: 3)
        func message(_ g: Game) async -> String { do { try await runner.play(g); return "" } catch { return error.localizedDescription } }
        let missing = await message(Game(name: "m", exe: dir.appendingPathComponent("gone.exe")))
        XCTAssertTrue(missing.contains("isn't there"))
        let dx12 = Game(name: "Twelve", exe: try write("d.exe", pe(imports: ["d3d12.dll"])))
        let unlicensed = await message(dx12)
        XCTAssertTrue(unlicensed.contains("license"))
        try runner.engine.acceptAppleLicense()
        let crash = await message(dx12)
        XCTAssertTrue(crash.contains("quit right away (exit 3)"))
    }

    // MARK: packages

    func testPackageRoundTrip() async throws {
        let runner = try fakeEngine(), id = UUID()
        try write("My Game/bin/g.exe", pe(imports: ["d3d11.dll"])); try write("My Game/data/level 1.pak", Data("level".utf8))
        var game = Game(name: "My Game", exe: dir.appendingPathComponent("My Game/bin/g.exe"))
        game.graphics.renderer = .dxvk; game.graphics.fpsCap = 60; game.arguments = "-w"; game.components = ["vcrun2022"]
        game.environment = ["DXVK_HUD": "fps", "DYLD_INSERT_LIBRARIES": "/evil.dylib"]
        let folder = GamePackage.suggestedFolder(for: game), out = dir.appendingPathComponent("My Game.uncork")
        XCTAssertEqual(folder.lastPathComponent, "My Game")
        try await GamePackage.create(from: game, folder: folder, output: out)
        let files = try await GamePackage.unpack(out, for: id, paths: runner.paths)
        var back = try XCTUnwrap(GamePackage.game(in: files, id: id))
        XCTAssertEqual(back.name, "My Game")
        XCTAssertEqual(back.graphics, game.graphics)
        XCTAssertEqual(back.arguments, "-w")
        XCTAssertEqual(back.components, ["vcrun2022"])
        XCTAssertEqual(back.environment, ["DXVK_HUD": "fps"])
        XCTAssertTrue(back.exe.hasPrefix(runner.paths.gameFolder(id).path))
        XCTAssertEqual(try String(contentsOf: files.appendingPathComponent("game/data/level 1.pak"), encoding: .utf8), "level")
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasSuffix(".partial") })

        // Components install once, before the first start; a failure stops the launch and is retried.
        let tricks = runner.engine.winetricks
        func fakeTricks(_ code: Int) throws {
            try Data("#!/bin/sh\necho tricks $@ >> \"\(dir.path)/calls\"\nexit \(code)\n".utf8).write(to: tricks)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tricks.path)
        }
        try fakeTricks(1)
        do { try await runner.play(back); XCTFail("started without its component") } catch { XCTAssertTrue(error.localizedDescription.contains("vcrun2022")) }
        try fakeTricks(0)
        try await runner.play(back); try await runner.play(back)
        XCTAssertEqual(calls().filter { $0.hasPrefix("tricks") }, Array(repeating: "tricks --unattended vcrun2022", count: 2))
        XCTAssertEqual(calls().filter { $0.hasSuffix("g.exe -w") }.count, 2)
        back.components = []
        do { try await GamePackage.create(from: game, folder: dir.appendingPathComponent("My Game/data"), output: out); XCTFail("exe is outside") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }

    func testHandWrittenAndBadPackages() async throws {
        func load(_ json: String) throws -> Game? { try write("p/Pack/uncork.json", Data(json.utf8)); return try GamePackage.game(in: dir.appendingPathComponent("p"), id: UUID()) }
        try write("p/Pack/Game/Run.exe", pe(imports: ["d3d12.dll"])); try write("outside.exe", pe(imports: []))
        let game = try XCTUnwrap(load(#"{"exe":"Game\\Run.exe","graphics":{"renderer":"d3dmetal","fpsCap":-5}}"#))
        XCTAssertEqual(game.graphics.renderer, .d3dmetal)
        XCTAssertEqual(game.graphics.fpsCap, 0)
        XCTAssertTrue(game.exe.hasSuffix("/Pack/Game/Run.exe"))
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("p/Pack/link.exe"), withDestinationURL: dir.appendingPathComponent("outside.exe"))
        for bad in [#"{"exe":"../../outside.exe"}"#, #"{"exe":"link.exe"}"#, #"{"exe":"gone.exe"}"#, "{}", "nope", #"{"exe":"Game/Run.exe","format":2}"#,
                    #"{"exe":"Game/Run.exe","components":["/tmp/evil.verb"]}"#, #"{"exe":"Game/Run.exe","components":["--force"]}"#] {
            XCTAssertThrowsError(try load(bad), bad)
        }
        XCTAssertNil(try GamePackage.game(in: dir.appendingPathComponent("p/Pack/Game"), id: UUID()))
        XCTAssertEqual(Detect.programs(in: dir.appendingPathComponent("p/Pack/Game")).count, 1)
        // A damaged file leaves nothing behind.
        let paths = Paths(root: dir.appendingPathComponent("home")), id = UUID()
        do { _ = try await GamePackage.unpack(write("bad.uncork", Data("not a zip".utf8)), for: id, paths: paths); XCTFail("unpacked junk") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.gameFolder(id).path))
    }

    func testModSwitches() async throws {
        let runner = try fakeEngine(), id = UUID(), ini = "M/ModLoader.ini"
        try write("M/g.exe", pe(imports: ["d3d9.dll"]))
        let before = "; caf\u{e9} help\r\n[Mods]\r\nCore=Core.dll\r\n;A_1=A.dll\r\n ; B=B.dll\r\n"
        try write(ini, before.data(using: .isoLatin1)!)
        let file = dir.appendingPathComponent(ini).path
        var game = Game(name: "M", exe: dir.appendingPathComponent("M/g.exe")); game.id = id
        game.mods = [Mod(name: "A", file: file, line: "A_1=A.dll"), Mod(name: "B", file: file, line: "B=B.dll", excludes: ["A"]), Mod(name: "C", file: file, line: "C=C.dll")]
        func text() throws -> String { String(data: try Data(contentsOf: URL(fileURLWithPath: file)), encoding: .isoLatin1)! }

        game.setMod(1, on: true); XCTAssertEqual(game.mods.map(\.on), [false, true, false])
        game.setMod(0, on: true); XCTAssertEqual(game.mods.map(\.on), [true, false, false])
        try await runner.play(game)
        XCTAssertEqual(try text(), "; caf\u{e9} help\r\n[Mods]\r\nCore=Core.dll\r\nA_1=A.dll\r\n;B=B.dll\r\n")
        game.setMod(1, on: true); game.setMod(2, on: true)
        try await runner.play(game); try await runner.play(game)
        XCTAssertEqual(try text(), "; caf\u{e9} help\r\n[Mods]\r\nCore=Core.dll\r\n;A_1=A.dll\r\nB=B.dll\r\nC=C.dll\r\n")

        // The switches travel with a package, and stay inside it.
        let out = dir.appendingPathComponent("M.uncork"), newID = UUID()
        try await GamePackage.create(from: game, folder: dir.appendingPathComponent("M"), output: out)
        let files = try await GamePackage.unpack(out, for: newID, paths: runner.paths)
        let back = try XCTUnwrap(GamePackage.game(in: files, id: newID))
        XCTAssertEqual(back.mods.map(\.on), [false, true, true])
        XCTAssertTrue(back.mods.allSatisfy { $0.file.hasPrefix(runner.paths.gameFolder(newID).path) })
        try write("outside.ini", Data())
        for bad in [#"{"name":"x","file":"../outside.ini","line":"a"}"#, #"{"name":"x","file":"gone.ini","line":"a"}"#, #"{"name":"x","file":"ModLoader.ini","line":"a\nb"}"#] {
            try write("M/uncork.json", Data(#"{"exe":"g.exe","mods":[\#(bad)]}"#.utf8))
            XCTAssertThrowsError(try GamePackage.game(in: dir.appendingPathComponent("M"), id: UUID()), bad)
        }
        try write("M/uncork.json", Data(#"{"exe":"g.exe","mods":[{"name":"A","on":true,"file":"ModLoader.ini","line":"a"},{"name":"B","on":true,"file":"ModLoader.ini","line":"b","excludes":["A"]}]}"#.utf8))
        XCTAssertEqual(try GamePackage.game(in: dir.appendingPathComponent("M"), id: UUID())?.mods.filter(\.on).count, 1)
    }

    /// A zip made to write outside its folder must not manage to.
    func testPackageCannotEscape() async throws {
        let zip = dir.appendingPathComponent("evil.uncork"), paths = Paths(root: dir.appendingPathComponent("home"))
        let py = "import zipfile,sys\nz=zipfile.ZipFile(sys.argv[1],'w')\nz.writestr('uncork.json','{}')\nz.writestr('../../../../escaped.txt','x')\nz.close()"
        guard try await Shell.run(URL(fileURLWithPath: "/usr/bin/python3"), ["-c", py, zip.path]) == 0 else { throw XCTSkip("needs python3") }
        _ = try? await GamePackage.unpack(zip, for: UUID(), paths: paths)
        let walk = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
        XCTAssertFalse((walk?.allObjects as? [URL] ?? []).contains { $0.lastPathComponent == "escaped.txt" })
    }

    // MARK: files on disk

    func testLibraryRoundTripAndDamage() throws {
        let file = LibraryFile(paths: Paths(root: dir))
        XCTAssertEqual(try file.load(), [])
        var game = Game(name: "g", exe: URL(fileURLWithPath: "/g.exe")); game.graphics.fpsCap = 30
        game.added = Date(timeIntervalSince1970: 1000)
        try file.save([game])
        XCTAssertEqual(try file.load(), [game])
        // Older or newer lists with missing fields still load.
        try Data(#"[{"id":"\#(UUID())","name":"x","exe":"/x.exe","graphics":{"renderer":"future"}}]"#.utf8).write(to: file.paths.library)
        XCTAssertEqual(try file.load().first?.graphics.renderer, .automatic)
        try Data("{broken".utf8).write(to: file.paths.library)
        XCTAssertThrowsError(try file.load())
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("library-unreadable") })
    }

    func testEngineInstallChecksSums() async throws {
        let paths = Paths(root: dir.appendingPathComponent("home")), engine = Engine(paths: paths)
        try write("src/pkg/bin/wine", Data("new".utf8)); try write("src/patch.so", Data("patched".utf8))
        func pack(_ name: String, _ item: String) async throws -> (String, String, Int) {
            let out = dir.appendingPathComponent(name)
            _ = try await Shell.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-czf", out.path, "-C", dir.appendingPathComponent("src").path, item])
            return (out.absoluteString, String(try Shell.capture("/usr/bin/shasum", ["-a", "256", out.path]).prefix(64)), Engine.size(out))
        }
        let a = try await pack("a.tgz", "pkg"), b = try await pack("b.tgz", "patch.so")
        let base = Component(name: "A", url: a.0, sha256: a.1, size: a.2, places: [("pkg", "wine")])
        let bad = Component(name: "B", url: b.0, sha256: String(repeating: "0", count: 64), size: b.2, places: [("patch.so", "wine/bin/wine")])
        do { try await engine.install(components: [base, bad]) { _ in }; XCTFail("accepted a bad checksum") }
        catch { XCTAssertTrue(error.localizedDescription.contains("checksum")) }
        XCTAssertFalse(engine.isInstalled)
        let good = Component(name: "B", url: b.0, sha256: b.1, size: b.2, places: [("patch.so", "wine/bin/wine")])
        try await engine.install(components: [base, good]) { _ in }
        XCTAssertEqual(try String(contentsOf: engine.wine, encoding: .utf8), "patched")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.engines.path), [Engine.version])
    }
}
