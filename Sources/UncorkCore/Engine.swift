// The engine: Wine plus the libraries that turn DirectX into Metal.
// This exact set of builds, and the environment in Launch.swift, come from Highball's
// x64-sikarugir10.0_6-r28 recipe (https://github.com/gauthierpiarrette/highball, GPL-3.0),
// which its author measured on Apple Silicon. Every file is pinned by SHA-256.
import Foundation

public struct Component: Sendable {
    public let name: String, url: String, sha256: String, size: Int
    /// (path inside the archive, where it goes in the engine). Empty archive path: the file itself.
    public let places: [(from: String, to: String)]
}

public struct Engine: Sendable {
    public static let version = "wine10-r1"
    static let host = "https://github.com/gauthierpiarrette/highball-engine/releases/download"

    /// Order matters: later ones replace files of earlier ones.
    public static let components: [Component] = [
        Component(name: "Wine", url: "https://github.com/Sikarugir-App/Engines/releases/download/v1.0/WS12WineSikarugir10.0_6.tar.xz",
                  sha256: "9da7ee0cbf386522f3a9906943726d9c3c125dbbd9ab120e3cde80e88d6091b2", size: 166_304_096,
                  places: [("wswine.bundle", "wine")]),
        Component(name: "Libraries and D3DMetal", url: "\(host)/inputs-sikarugir-v1.0/Template-1.0.11.tar.xz",
                  sha256: "9fa15479e7ff6abd99c1d07be285fb95f41fc6991586502427152b1f7d6ccb8a", size: 84_533_420,
                  places: [("Template-1.0.11.app/Contents/Frameworks", "frameworks")]),
        Component(name: "DXMT", url: "\(host)/dxmt-highball-20261017T231707Z-331c552/dxmt-highball-20261017T231707Z-331c552.tar.gz",
                  sha256: "89e731b81cc1ef741accb2e707159f121ed822a083f14f16da445cd8dbbf4703", size: 18_928_717,
                  places: [("highball", "dxmt")]),
        Component(name: "Window focus fix", url: "\(host)/winemac-focus-20261006/winemac-focus-20261006.tar.xz",
                  sha256: "5bf89e7c5c1309d2e4d53c40d70ef98bba33b7d9dbff4e0976524ac537949f08", size: 162_264,
                  places: [("winemac.so", "wine/lib/wine/x86_64-unix/winemac.so")]),
        Component(name: "Fast sync fix", url: "\(host)/wine10-dep-20261003/wine10-dep-20261003.tar.xz",
                  sha256: "be0a6de062b21b111c38aaaded76160c75ba3c167f7f6740b31cff3b8902a298", size: 434_608,
                  places: [("wineserver", "wine/bin/wineserver"), ("ntdll.so", "wine/lib/wine/x86_64-unix/ntdll.so")]),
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
