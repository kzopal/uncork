import SwiftUI
import AppKit
import UncorkCore

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        Group {
            if model.ready { GameList() } else { SetupView() }
        }
        .dropDestination(for: URL.self) { files, _ in
            model.open(files)
            return !files.isEmpty
        }
        .sheet(item: $model.incoming) { InstallerView(item: $0) }
        .sheet(isPresented: $model.showLicense) { LicenseView() }
        .alert("Uncork", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }
}

struct SetupView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Text("Set up Uncork").font(.title.bold())
            Text("A one-time 440 MB download: Wine, and the parts that turn DirectX into Metal. If Rosetta is missing it's installed too, which accepts Apple's Rosetta license.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let step = model.setupProgress {
                ProgressView(value: step.fraction)
                Text(step.text).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            } else {
                Button("Set Up") { model.setUp() }.controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
        .frame(maxWidth: 360)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct GameList: View {
    @EnvironmentObject var model: AppModel
    @State private var editing: Game?

    var body: some View {
        VStack(spacing: 0) {
            if model.games.isEmpty {
                Text("Drop a Windows game (.exe) or a package here").font(.title3).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.games) { game in
                    GameRow(game: game, edit: { editing = game })
                }
            }
            Divider()
            HStack {
                Button("Add Game…") { model.pickGame() }
                Spacer()
                if let text = model.working {
                    ProgressView().controlSize(.small)
                    Text(text).lineLimit(1).foregroundStyle(.secondary)
                }
            }
            .padding(10)
        }
        .sheet(item: $editing) { GameSettingsView(game: $0) }
    }
}

struct GameRow: View {
    @EnvironmentObject var model: AppModel
    let game: Game
    let edit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if let icon = model.icons[game.id] {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 32, height: 32)
            } else {
                Image(systemName: "gamecontroller").font(.title2).frame(width: 32, height: 32)
            }
            Text(game.name).font(.headline).lineLimit(1)
            Spacer()
            if let busy = model.busy[game.id] {
                ProgressView().controlSize(.small)
                Text(busy).foregroundStyle(.secondary)
            } else if model.running.contains(game.id) {
                Button("Stop") { model.stop(game) }
            } else {
                Button("Play") { model.play(game) }.buttonStyle(.borderedProminent)
            }
            Button(action: edit) { Image(systemName: "gearshape") }
                .buttonStyle(.borderless)
                .help("Graphics and settings")
        }
        .padding(.vertical, 6)
    }
}

struct InstallerView: View {
    @EnvironmentObject var model: AppModel
    let item: Incoming

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if item.found.isEmpty {
                Text("Is \(item.file.lastPathComponent) an installer?").font(.headline)
                HStack {
                    Button("Cancel", role: .cancel) { model.incoming = nil }
                    Spacer()
                    Button("No, It's the Game") {
                        model.add(item.file, id: item.id)
                        model.incoming = nil
                    }
                    Button("Run Installer") { model.runInstaller(item) }.keyboardShortcut(.defaultAction)
                }
            } else {
                Text("Which one is the game?").font(.headline)
                List(item.found, id: \.self) { exe in
                    Button(exe.lastPathComponent) {
                        model.add(exe, id: item.id)
                        model.incoming = nil
                    }
                    .buttonStyle(.link)
                }
                .frame(height: 200)
                Button("Cancel", role: .cancel) {
                    model.discard(item.id)
                    model.incoming = nil
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .interactiveDismissDisabled(!item.found.isEmpty)
    }
}

struct LicenseView: View {
    @EnvironmentObject var model: AppModel

    private var license: String {
        guard let data = try? Data(contentsOf: model.runner.engine.appleLicense),
              let text = NSAttributedString(rtf: data, documentAttributes: nil) else { return "The license file is missing." }
        return text.string
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Apple D3DMetal license").font(.headline)
            Text("DirectX 12 games need this free part of Apple's Game Porting Toolkit. Apple licenses it for developing, testing and evaluating games. Other games work without it.")
                .foregroundStyle(.secondary)
            ScrollView {
                Text(license).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Not Now", role: .cancel) { model.showLicense = false }
                Spacer()
                Button("Agree") { model.acceptLicense() }
            }
        }
        .padding(20)
        .frame(width: 520, height: 460)
    }
}

struct GameSettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var game: Game
    @State private var detected = Detection(renderer: .dxmt, summary: "")
    @State private var confirmRemove = false

    /// What the game will really run with, so switches that would do nothing are greyed out.
    private var effective: Renderer { game.graphics.renderer == .automatic ? detected.renderer : game.graphics.renderer }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Graphics") {
                    Picker("Renderer", selection: $game.graphics.renderer) {
                        ForEach(Renderer.allCases) { Text($0.label).tag($0) }
                    }
                    if game.graphics.renderer == .automatic {
                        LabeledContent("Detected", value: "\(detected.summary): \(detected.renderer.label)")
                    }
                    Picker("Frame rate limit", selection: $game.graphics.fpsCap) {
                        ForEach(fpsChoices, id: \.self) { Text($0 == 0 ? "Off" : "\($0) FPS").tag($0) }
                    }
                    .disabled(!GraphicsSettings.supportsFPSCap(effective))
                    Toggle("MetalFX upscaling (2x)", isOn: $game.graphics.metalFXUpscaling)
                        .disabled(!GraphicsSettings.supportsUpscaling(effective))
                    Toggle("Use MetalFX for the game's DLSS (experimental)", isOn: $game.graphics.dlssToMetalFX)
                        .disabled(!GraphicsSettings.supportsDLSS(effective))
                    Toggle("Ray tracing (DirectX 12)", isOn: $game.graphics.rayTracing)
                        .disabled(!GraphicsSettings.supportsRayTracing(effective))
                    Toggle("Full Retina resolution (slower)", isOn: $game.graphics.retina)
                    Toggle("Show FPS overlay", isOn: $game.graphics.performanceHUD)
                        .disabled(effective == .wined3d)
                }
                if !game.mods.isEmpty {
                    Section("Mods") {
                        ForEach(game.mods.indices, id: \.self) { i in
                            Toggle(game.mods[i].name, isOn: Binding(get: { game.mods[i].on }, set: { game.setMod(i, on: $0) }))
                        }
                        Text("Changes count from the next start.").font(.callout).foregroundStyle(.secondary)
                    }
                }
                Section("Game") {
                    TextField("Name", text: $game.name)
                    TextField("Launch options", text: $game.arguments)
                    Toggle("Speed up old 32-bit games (turn off if it crashes)", isOn: $game.fastX87)
                    Toggle("Fast sync (turn off if it freezes)", isOn: $game.msync)
                    Menu("Install missing Windows files") {
                        Button("Visual C++ runtime") { model.installComponent("vcrun2022", for: game) }
                        Button("DirectX 9 extras") { model.installComponent("d3dx9", for: game) }
                        Button("Shader compiler") { model.installComponent("d3dcompiler_47", for: game) }
                        Button(".NET Framework 4.8") { model.installComponent("dotnet48", for: game) }
                    }
                    .disabled(locked)
                    Button("Make Package…") { model.makePackage(game) }.disabled(locked || model.working != nil)
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Remove…", role: .destructive) { confirmRemove = true }.disabled(locked)
                Button("Show Log") { model.showLog(game) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") {
                    model.update(game)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 500, height: 580)
        .onAppear { detected = Detect.renderer(for: game.exeURL) }
        .confirmationDialog("Remove \(game.name)?", isPresented: $confirmRemove) {
            Button("Move to Trash", role: .destructive) {
                model.remove(game)
                dismiss()
            }
        } message: {
            Text("Anything installed or unpacked by Uncork for this game, including saves, goes to the Trash. Game files elsewhere on your Mac aren't touched.")
        }
    }

    /// A package can bring a limit that isn't in the usual list.
    private var fpsChoices: [Int] { Set([0, 30, 40, 60, 90, 120, game.graphics.fpsCap]).sorted() }

    private var locked: Bool { model.running.contains(game.id) || model.busy[game.id] != nil }
}
