// Turns a game's settings into the exact environment Wine is started with.
// Renderer paths and overrides follow Highball's Bottle.swift (GPL-3.0).
import Foundation

public struct GraphicsSettings: Codable, Equatable, Sendable {
    public var renderer: Renderer = .automatic
    public var fpsCap = 0                 // 0 = off
    public var metalFXUpscaling = false   // DXMT: renders the window at 1x, MetalFX scales it 2x
    public var dlssToMetalFX = false      // the game's own DLSS option drives MetalFX
    public var rayTracing = false         // D3DMetal, M3 or newer
    public var retina = false             // full Retina pixels instead of scaled
    public var performanceHUD = false
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        renderer = (try? c.decodeIfPresent(Renderer.self, forKey: .renderer)) ?? .automatic
        fpsCap = try c.decodeIfPresent(Int.self, forKey: .fpsCap) ?? 0
        metalFXUpscaling = try c.decodeIfPresent(Bool.self, forKey: .metalFXUpscaling) ?? false
        dlssToMetalFX = try c.decodeIfPresent(Bool.self, forKey: .dlssToMetalFX) ?? false
        rayTracing = try c.decodeIfPresent(Bool.self, forKey: .rayTracing) ?? false
        retina = try c.decodeIfPresent(Bool.self, forKey: .retina) ?? false
        performanceHUD = try c.decodeIfPresent(Bool.self, forKey: .performanceHUD) ?? false
    }

    /// Which switches do anything with a renderer. The settings screen greys out the rest.
    public static func supportsFPSCap(_ r: Renderer) -> Bool { r == .dxmt || r == .dxvk }
    public static func supportsUpscaling(_ r: Renderer) -> Bool { r == .dxmt }
    public static func supportsDLSS(_ r: Renderer) -> Bool { r == .dxmt || r == .d3dmetal }
    public static func supportsRayTracing(_ r: Renderer) -> Bool { r == .d3dmetal }
}

public enum Launch {
    /// What every Wine program in a prefix needs, whatever it is.
    public static func baseEnvironment(engine: Engine, prefix: URL, msync: Bool,
                                       inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env: [String: String] = [:]
        for key in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "SHELL"] { env[key] = inherited[key] }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        let fw = engine.frameworks.path
        env["DYLD_FALLBACK_LIBRARY_PATH"] = "\(fw):\(fw)/GStreamer.framework/Versions/1.0/lib"
        env["DYLD_FALLBACK_FRAMEWORK_PATH"] = fw
        env["GST_PLUGIN_PATH"] = "\(fw)/GStreamer.framework/Versions/1.0/lib/gstreamer-1.0"
        env["WINEPREFIX"] = prefix.path
        env["WINEDEBUG"] = "fixme-all"
        env["MVK_CONFIG_LOG_LEVEL"] = "2"
        env["CX_FWD_COMPAT_GL_CTX"] = "1"
        env["DXMT_ALLOW_CROSS_PROCESS_SWAPCHAIN"] = "1"   // launchers draw their window from a second process
        // Explicit zeros: this Wine treats a missing WINEMSYNC as on.
        env["WINEMSYNC"] = msync ? "1" : "0"
        env["WINEESYNC"] = "0"
        // Keeps installers from putting shortcuts on the Mac's desktop.
        env["WINEDLLOVERRIDES"] = "winemenubuilder.exe=d"
        return env
    }

    public static func gameEnvironment(engine: Engine, game: Game, prefix: URL, renderer: Renderer, x87: Bool = false,
                                       inherited: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = baseEnvironment(engine: engine, prefix: prefix, msync: game.msync, inherited: inherited)
        let g = game.graphics
        let dxmt = engine.folder.appendingPathComponent("dxmt").path
        let extra = engine.frameworks.appendingPathComponent("renderer").path
        var overrides = [env["WINEDLLOVERRIDES"]!]
        var dxmtConfig: [String] = []
        switch renderer {
        case .automatic, .dxmt:
            // DirectX 9 isn't in here, so it runs on Wine's own renderer: faster than d9vk on this
            // Wine (Half-Life 2: 131 against 17 fps, measured by Highball).
            env["WINEDLLPATH_PREPEND"] = dxmt
        case .d3dmetal:
            // D3DMetal is 64-bit only; 32-bit programs in the same prefix fall through to DXMT.
            env["WINEDLLPATH_PREPEND"] = "\(extra)/d3dmetal/wine:\(dxmt)"
            let external = "\(extra)/d3dmetal/external"
            env["CX_D3DMETALPATH"] = external
            env["DYLD_FALLBACK_LIBRARY_PATH"]! += ":" + external
            env["DYLD_FALLBACK_FRAMEWORK_PATH"]! += ":" + external
            if g.rayTracing { env["D3DM_SUPPORT_DXR"] = "1" }
        case .dxvk:
            env["WINEDLLPATH_PREPEND"] = "\(extra)/d9vk/wine:\(extra)/dxvk/wine"
            overrides.append("dxgi,d3d9,d3d10core,d3d11=n,b")
        case .wined3d: break
        }
        if g.fpsCap > 0 {
            if renderer == .dxvk { env["DXVK_FRAME_RATE"] = String(g.fpsCap) }
            else if GraphicsSettings.supportsFPSCap(renderer) { dxmtConfig.append("d3d11.preferredMaxFrameRate=\(g.fpsCap)") }
        }
        if g.metalFXUpscaling, GraphicsSettings.supportsUpscaling(renderer) {
            env["DXMT_METALFX_SPATIAL_SWAPCHAIN"] = "1"
            dxmtConfig.append("d3d11.metalSpatialUpscaleFactor=2.0")
        }
        if g.dlssToMetalFX, GraphicsSettings.supportsDLSS(renderer) {
            env[renderer == .d3dmetal ? "D3DM_ENABLE_METALFX" : "DXMT_ENABLE_NVEXT"] = "1"
            overrides.append("nvapi64,nvngx=n,b")
        }
        if g.performanceHUD { env["MTL_HUD_ENABLED"] = "1" }
        if game.advertiseAVX { env["ROSETTA_ADVERTISE_AVX"] = "1" }
        if x87 { env["ROSETTA_X87_PATH"] = engine.x87Sidecar.path }   // Wine runs 32-bit programs through it
        if !dxmtConfig.isEmpty { env["DXMT_CONFIG"] = dxmtConfig.joined(separator: ";") + ";" }
        // The player's own variables win, except that DLL overrides are added to ours.
        for (key, value) in game.environment {
            if key == "WINEDLLOVERRIDES" { overrides.append(value) } else { env[key] = value }
        }
        env["WINEDLLOVERRIDES"] = overrides.joined(separator: ";")
        return env
    }

    /// Wine's arguments for a file: installers, scripts and programs start differently.
    public static func wineArguments(file: URL, arguments: [String]) -> [String] {
        switch file.pathExtension.lowercased() {
        case "msi": return ["msiexec", "/i", windowsPath(file)] + arguments
        case "bat", "cmd": return ["cmd", "/c", windowsPath(file)] + arguments
        default: return [file.path] + arguments
        }
    }

    /// Wine maps the Mac's whole disk as drive Z:.
    public static func windowsPath(_ url: URL) -> String { "Z:" + url.path.replacingOccurrences(of: "/", with: "\\") }
}
