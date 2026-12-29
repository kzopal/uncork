import Foundation

public enum Renderer: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, dxmt, d3dmetal, dxvk, wined3d
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .dxmt: return "DXMT (DirectX 10/11)"
        case .d3dmetal: return "Apple D3DMetal (DirectX 11/12)"
        case .dxvk: return "DXVK (DirectX 9/10/11)"
        case .wined3d: return "Wine built-in (old games)"
        }
    }
}

public struct Detection: Equatable, Sendable {
    public let renderer: Renderer
    public let summary: String
    public init(renderer: Renderer, summary: String) { self.renderer = renderer; self.summary = summary }
}

public enum Detect {
    /// Picks a renderer from what the game's own files ask for.
    public static func renderer(for exe: URL) -> Detection {
        let real = unrealGame(besideLauncher: exe) ?? exe
        guard let main = try? WindowsProgram(url: real) else { return Detection(renderer: .dxmt, summary: "Unknown program") }
        let folder = real.deletingLastPathComponent()
        var dlls = main.allImports
        // Unity games put everything in UnityPlayer.dll; the .exe itself imports nothing useful.
        if let unity = try? WindowsProgram(url: folder.appendingPathComponent("UnityPlayer.dll")) { dlls.formUnion(unity.allImports) }
        let has = { (name: String) in FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }
        let bits = main.is64Bit ? "64-bit" : "32-bit"
        let uses12 = dlls.contains("d3d12.dll")
        let uses11 = dlls.contains("d3d11.dll") || dlls.contains { $0.hasPrefix("d3d10") }
        // D3D12Core.dll is Microsoft's DirectX 12 runtime; only DirectX 12 games ship it.
        let ships12 = has("D3D12Core.dll") || has("D3D12/D3D12Core.dll")
        if main.is64Bit, ships12 || (uses12 && !uses11) { return Detection(renderer: .d3dmetal, summary: "DirectX 12, \(bits)") }
        if uses11 { return Detection(renderer: .dxmt, summary: "DirectX 11, \(bits)") }
        if dlls.contains("d3d9.dll") { return Detection(renderer: .wined3d, summary: "DirectX 9, \(bits)") }
        return Detection(renderer: .dxmt, summary: bits)
    }

    /// Unreal games start from a tiny launcher; the real game is in <Project>/Binaries/Win64.
    static func unrealGame(besideLauncher exe: URL) -> URL? {
        let fm = FileManager.default, root = exe.deletingLastPathComponent()
        guard fm.fileExists(atPath: root.appendingPathComponent("Engine/Binaries").path) else { return nil }
        for dir in ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).sorted(by: { $0.path < $1.path })
        where dir.lastPathComponent != "Engine" {
            let bin = dir.appendingPathComponent("Binaries/Win64")
            if let hit = (try? fm.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil))?
                .first(where: { $0.lastPathComponent.lowercased().hasSuffix("shipping.exe") }) { return hit }
        }
        return nil
    }

    public static func looksLikeInstaller(_ file: URL) -> Bool {
        if file.pathExtension.lowercased() == "msi" { return true }
        let name = file.deletingPathExtension().lastPathComponent.lowercased()
        return name.contains("setup") || name.contains("install")
    }

    /// Programs an installer left behind, most likely game first.
    public static func installedPrograms(in prefix: URL) -> [URL] {
        programs(in: prefix.appendingPathComponent("drive_c"))
    }

    public static func programs(in folder: URL) -> [URL] {
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey, .isDirectoryKey],
                                                        options: [.skipsHiddenFiles]) else { return [] }
        let skipFolders: Set<String> = ["windows", "users", "internet explorer", "windows media player", "windows nt", "common files",
                                        "_commonredist", "redist", "__macosx", "__installer", "directx"]
        let junk = ["unins", "crash", "redist", "vc_", "dxsetup", "dotnet", "setup", "report", "helper", "updater", "cefsubprocess"]
        var found: [(URL, Int)] = []
        for case let url as URL in walk {
            let name = url.lastPathComponent.lowercased()
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey])
            if v?.isDirectory == true { if skipFolders.contains(name) { walk.skipDescendants() }; continue }
            guard url.pathExtension.lowercased() == "exe", !junk.contains(where: name.contains) else { continue }
            found.append((url, v?.fileSize ?? 0))
        }
        // Shallow first (the launcher a shortcut would use), then the bigger file.
        return found.sorted { a, b in
            let da = a.0.pathComponents.count, db = b.0.pathComponents.count
            return da != db ? da < db : a.1 > b.1
        }.map(\.0)
    }
}
