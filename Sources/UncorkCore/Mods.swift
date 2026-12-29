import Foundation

/// A mod the player can switch on or off. It is one line in the mod loader's settings file:
/// on writes the line as it is, off puts a ";" in front of it.
public struct Mod: Codable, Equatable, Sendable {
    public var name: String
    public var on = false
    public var file: String             // relative to uncork.json in a package, a full path in the library
    public var line: String
    public var excludes: [String] = []  // names of mods that can't be on at the same time

    public init(name: String, on: Bool = false, file: String, line: String, excludes: [String] = []) {
        self.name = name; self.on = on; self.file = file; self.line = line; self.excludes = excludes
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? false
        file = try c.decode(String.self, forKey: .file)
        line = try c.decode(String.self, forKey: .line)
        excludes = try c.decodeIfPresent([String].self, forKey: .excludes) ?? []
    }

    func conflicts(with other: Mod) -> Bool { excludes.contains(other.name) || other.excludes.contains(name) }

    /// Writes the switches into the mod loader's files. Everything else in them stays as it was.
    static func apply(_ mods: [Mod]) throws {
        for (path, group) in Dictionary(grouping: mods, by: \.file) {
            let url = URL(fileURLWithPath: path)
            // Latin-1 maps every byte to itself, so text in any encoding survives.
            guard let old = try? Data(contentsOf: url), let text = String(data: old, encoding: .isoLatin1) else {
                throw UncorkError("\(url.lastPathComponent) is missing, so the mods can't be switched.")
            }
            let newline = text.contains("\r\n") ? "\r\n" : "\n"
            var lines = text.components(separatedBy: newline)
            for mod in group {
                let line = mod.line.trimmingCharacters(in: .whitespaces)
                let known = lines.indices.filter { bare(lines[$0]) == line }
                for i in known { lines[i] = (mod.on && i == known[0] ? "" : ";") + line }
                if known.isEmpty, mod.on { lines.insert(line, at: lines.last == "" ? lines.count - 1 : lines.count) }
            }
            guard let new = lines.joined(separator: newline).data(using: .isoLatin1) else {
                throw UncorkError("A mod has letters that \(url.lastPathComponent) can't hold.")
            }
            if new != old { try new.write(to: url, options: .atomic) }
        }
    }

    private static func bare(_ line: String) -> String {
        line.trimmingCharacters(in: CharacterSet(charactersIn: "; \t"))
    }
}

extension Game {
    /// Switches a mod, and turns off the ones that can't run next to it.
    public mutating func setMod(_ index: Int, on: Bool) {
        mods[index].on = on
        guard on else { return }
        for i in mods.indices where i != index && mods[i].conflicts(with: mods[index]) { mods[i].on = false }
    }
}
