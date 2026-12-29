// The engine: Wine plus the libraries that turn DirectX into Metal.
// This exact set of builds, and the environment in Launch.swift, come from Highball's
// x64-crossover26.3-r37 recipe (https://github.com/gauthierpiarrette/highball, GPL-3.0),
// which its author measured on Apple Silicon. Every file is pinned by SHA-256.
import Foundation

public struct Component: Sendable {
    public let name: String, url: String, sha256: String, size: Int
    /// (path inside the archive, where it goes in the engine). Empty archive path: the file itself.
    public let places: [(from: String, to: String)]
}

public struct Engine: Sendable {
    public static let version = "wine11-r1"
    static let host = "https://github.com/gauthierpiarrette/highball-engine/releases/download"

    /// Order matters: later ones replace files of earlier ones.
    public static let components: [Component] = [
        Component(name: "Wine", url: "\(host)/engine-wine-11.0-20261225T230017Z-main-0055-0058/engine-wine-11.0-20261225T230017Z-main-0055-0058.tar.gz",
                  sha256: "ac3212fd95b20b1460c3e9a73c5f3a49ad8a761744733840f9f47f7088837e43", size: 335_795_010,
                  places: [("engine", "wine")]),
        Component(name: "Libraries and D3DMetal", url: "\(host)/inputs-sikarugir-v1.0/Template-1.0.11.tar.xz",
                  sha256: "9fa15479e7ff6abd99c1d07be285fb95f41fc6991586502427152b1f7d6ccb8a", size: 84_533_420,
                  places: [("Template-1.0.11.app/Contents/Frameworks", "frameworks")]),
        Component(name: "MoltenVK", url: "https://github.com/gauthierpiarrette/highball/releases/download/engine-components/moltenvk-1.4.2-shadow-import-1-linear-fallback-1-shadow-readback-1-device-memory-cap-1-cache-drawid-present-1-lenient-interfaces-1-idtech-features-1-fragment-inputs-1-x86_64.tar.gz",
                  sha256: "169f4b1f1d03578aba2ca9bd60b0158b060a32314a7cb18504e545984f61c183", size: 1_738_427,
                  places: [("libMoltenVK.dylib", "frameworks/libMoltenVK.dylib")]),
        Component(name: "DXMT", url: "\(host)/dxmt-highball-20260930T161516Z-a444716/dxmt-highball-20260930T161516Z-a444716.tar.gz",
                  sha256: "96feaf5d98d3c6cdc3edea9503e2891d435df8d5bfdf7d3f6998a56ec62bbd58", size: 18_923_969,
                  places: [("highball", "dxmt")]),
        // athei's x87sidecar (MIT): Rosetta is very slow at the x87 maths old 32-bit games are full of.
        Component(name: "Old game speed-up", url: "\(host)/x87sidecar-052944f-20261225T083553Z/x87sidecar-052944f-20261225T083553Z.tar.xz",
                  sha256: "14fcf1baa0f8b74dc816cc74c3412250cf9c87d9381c3920a54a93d761020588", size: 195_040,
                  places: [("x87sidecar", "x87sidecar")]),
        Component(name: "Winetricks", url: "\(host)/inputs-winetricks-5a59ea07/winetricks",
                  sha256: "f35c29737ca08a583569e6a3752d52fbe23333c5acfad5f16c4177d25eaf3f4b", size: 0,
                  places: [("", "winetricks")]),
    ]

    public let paths: Paths
    public init(paths: Paths) { self.paths = paths }

    public var folder: URL { paths.engines.appendingPathComponent(Self.version, isDirectory: true) }
    public var wine: URL { folder.appendingPathComponent("wine/bin/wine") }
    public var wineserver: URL { folder.appendingPathComponent("wine/bin/wineserver") }
    public var frameworks: URL { folder.appendingPathComponent("frameworks") }
    public var x87Sidecar: URL { folder.appendingPathComponent("x87sidecar/x87sidecar") }
    public var winetricks: URL { folder.appendingPathComponent("winetricks") }
    public var appleLicense: URL { frameworks.appendingPathComponent("renderer/d3dmetal/License.rtf") }

    /// The folder is only given its final name once it is complete, so existing means installed.
    public var isInstalled: Bool { FileManager.default.fileExists(atPath: wine.path) }
    public var d3dMetalAllowed: Bool { FileManager.default.fileExists(atPath: paths.appleLicenseAccepted.path) }

    public func acceptAppleLicense() throws {
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try Data("accepted \(Date())\n".utf8).write(to: paths.appleLicenseAccepted, options: .atomic)
    }

    public static var rosettaInstalled: Bool {
        FileManager.default.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime")
    }

    public static func installRosetta() async throws {
        let status = try await Shell.run(URL(fileURLWithPath: "/usr/sbin/softwareupdate"), ["--install-rosetta", "--agree-to-license"])
        guard status == 0, rosettaInstalled else {
            throw UncorkError("Rosetta didn't install. In Terminal, run: softwareupdate --install-rosetta")
        }
    }

    public struct Progress: Sendable {
        public let fraction: Double, text: String
        public init(fraction: Double, text: String) { self.fraction = fraction; self.text = text }
    }

    /// Downloads, checks and assembles the engine. Interrupted downloads resume.
    public func install(components: [Component] = Engine.components, progress: @escaping @Sendable (Progress) -> Void) async throws {
        if isInstalled { return }
        let fm = FileManager.default
        try fm.createDirectory(at: paths.downloads, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.engines, withIntermediateDirectories: true)
        let total = max(1, components.reduce(0) { $0 + $1.size })
        let files = components.map { paths.downloads.appendingPathComponent(String($0.sha256.prefix(16))) }

        let ticker = Task {
            while !Task.isCancelled {
                let done = files.reduce(0) { $0 + Self.size($1) + Self.size($1.appendingPathExtension("part")) }
                progress(Progress(fraction: min(0.9, 0.9 * Double(done) / Double(total)),
                                  text: "Downloading: \(done / 1_000_000) of \(total / 1_000_000) MB"))
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
        }
        defer { ticker.cancel() }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (c, file) in zip(components, files) { group.addTask { try await Self.download(c, to: file) } }
            try await group.waitForAll()
        }
        ticker.cancel()

        let staging = paths.engines.appendingPathComponent(".building-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let result = staging.appendingPathComponent("engine", isDirectory: true)
        try fm.createDirectory(at: result, withIntermediateDirectories: true)
        for (i, (c, file)) in zip(components, files).enumerated() {
            progress(Progress(fraction: 0.9 + 0.1 * Double(i) / Double(components.count), text: "Unpacking \(c.name)…"))
            var source = file
            if c.places.contains(where: { !$0.from.isEmpty }) {
                source = staging.appendingPathComponent("unpack-\(i)", isDirectory: true)
                try fm.createDirectory(at: source, withIntermediateDirectories: true)
                let status = try await Shell.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-xf", file.path, "-C", source.path])
                guard status == 0 else { throw UncorkError("Couldn't unpack \(c.name).") }
            }
            for place in c.places {
                let from = place.from.isEmpty ? source : source.appendingPathComponent(place.from)
                let to = result.appendingPathComponent(place.to)
                guard fm.fileExists(atPath: from.path) else { throw UncorkError("\(c.name) is missing \(place.from).") }
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
                if place.from.isEmpty { try fm.copyItem(at: from, to: to) } else { try fm.moveItem(at: from, to: to) }
            }
        }
        for tool in ["wine/bin/wine", "wine/bin/wineserver", "winetricks"] {
            let path = result.appendingPathComponent(tool).path
            if fm.fileExists(atPath: path) { try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
        }
        if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
        try fm.moveItem(at: result, to: folder)
        for file in files { try? fm.removeItem(at: file) }
        // Older engines and their templates are never used again.
        for parent in [paths.engines, paths.templates] {
            for old in (try? fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil)) ?? [] where old.lastPathComponent != Self.version && !old.lastPathComponent.hasPrefix(".") {
                try? fm.removeItem(at: old)
            }
        }
        progress(Progress(fraction: 1, text: "Ready"))
    }

    static func size(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    static func download(_ c: Component, to file: URL) async throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: file.path) { return } // only checked files get this name
        let part = file.appendingPathExtension("part")
        // A finished .part (quit between download and check) must not be resumed past its end.
        if c.size == 0 || size(part) != c.size {
            if c.size == 0 || size(part) > c.size { try? fm.removeItem(at: part) }
            let status = try await Shell.run(URL(fileURLWithPath: "/usr/bin/curl"),
                                             ["-fsSL", "--retry", "3", "--connect-timeout", "20", "-C", "-", "-o", part.path, c.url])
            guard status == 0 else { throw UncorkError("Couldn't download \(c.name) (curl error \(status)). Check your connection and try again.") }
        }
        let sum = try Shell.capture("/usr/bin/shasum", ["-a", "256", part.path]).prefix(64)
        guard sum == c.sha256 else {
            try? fm.removeItem(at: part)
            throw UncorkError("\(c.name) didn't match its checksum, so it was thrown away. Try again.")
        }
        try fm.moveItem(at: part, to: file)
    }
}
