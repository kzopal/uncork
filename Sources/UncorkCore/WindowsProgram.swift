// Reads Windows .exe files: 32/64-bit, which DirectX they use, and their icon.
// The import-table walk follows ImportTable.swift and the icon walk follows the RSRC parser of
// Whisky (https://github.com/frankea/Whisky, GPL-3.0), rewritten to work on one memory-mapped file.
import Foundation

public struct WindowsProgram {
    public let is64Bit: Bool
    public let imports: Set<String>       // loaded at start, lowercased
    public let delayImports: Set<String>  // loaded on first use, lowercased
    private let bytes: Bytes
    private let sections: [Section]
    private let resourceRVA: Int

    struct Section { let rva, virtualSize, rawSize, rawOffset: Int }

    /// Bounds-checked little-endian reads. A damaged or hostile file must never crash the app.
    struct Bytes {
        let data: Data
        var count: Int { data.count }
        func u8(_ o: Int) -> Int? { o >= 0 && o < data.count ? Int(data[data.startIndex + o]) : nil }
        func u16(_ o: Int) -> Int? { guard let a = u8(o), let b = u8(o + 1) else { return nil }; return a | b << 8 }
        func u32(_ o: Int) -> Int? { guard let a = u16(o), let b = u16(o + 2) else { return nil }; return a | b << 16 }
        func slice(_ o: Int, _ n: Int) -> Data? {
            guard o >= 0, n >= 0, n <= data.count, o <= data.count - n else { return nil }
            return data.subdata(in: data.startIndex + o ..< data.startIndex + o + n)
        }
        func cString(_ o: Int, max: Int = 256) -> String? {
            var out: [UInt8] = []
            while out.count < max, let c = u8(o + out.count) {
                if c == 0 { return out.isEmpty ? nil : String(decoding: out, as: UTF8.self) }
                guard c >= 0x20, c < 0x7F else { return nil }
                out.append(UInt8(c))
            }
            return nil
        }
    }

    public init(url: URL) throws {
        let b = Bytes(data: try Data(contentsOf: url, options: .mappedIfSafe))
        let bad = UncorkError("\(url.lastPathComponent) is not a Windows program.")
        guard b.u16(0) == 0x5A4D, let pe = b.u32(0x3C), b.u32(pe) == 0x4550,
              let sectionCount = b.u16(pe + 6), let optSize = b.u16(pe + 20) else { throw bad }
        let opt = pe + 24
        guard let magic = b.u16(opt), magic == 0x10B || magic == 0x20B else { throw bad }
        let wide = magic == 0x20B
        let dirs = opt + (wide ? 112 : 96)
        let dirCount = b.u32(opt + (wide ? 108 : 92)) ?? 0
        var secs: [Section] = []
        for i in 0 ..< min(sectionCount, 96) {
            let s = opt + optSize + i * 40
            guard let vs = b.u32(s + 8), let va = b.u32(s + 12), let rs = b.u32(s + 16), let ro = b.u32(s + 20) else { break }
            secs.append(Section(rva: va, virtualSize: vs, rawSize: rs, rawOffset: ro))
        }
        func directory(_ i: Int) -> Int { i < dirCount ? (b.u32(dirs + i * 8) ?? 0) : 0 }
        // Old delay-load tables hold absolute addresses; the image base turns them back into RVAs.
        let imageBase = wide ? (b.u32(opt + 24) ?? 0) | (b.u32(opt + 28) ?? 0) << 32 : (b.u32(opt + 28) ?? 0)

        func names(at rva: Int, stride: Int, nameField: Int, delay: Bool) -> Set<String> {
            var found: Set<String> = []
            guard rva > 0, let start = Self.offset(rva, secs) else { return [] }
            for i in 0 ..< 1024 {
                let d = start + i * stride
                guard let row = b.slice(d, stride), row.contains(where: { $0 != 0 }), var name = b.u32(d + nameField) else { break }
                if delay, let attributes = b.u32(d), attributes & 1 == 0 { name -= imageBase }
                if let o = Self.offset(name, secs), let s = b.cString(o) { found.insert(s.lowercased()) }
            }
            return found
        }
        is64Bit = wide
        imports = names(at: directory(1), stride: 20, nameField: 12, delay: false)
        delayImports = names(at: directory(13), stride: 32, nameField: 4, delay: true)
        resourceRVA = directory(2)
        bytes = b
        sections = secs
    }

    private static func offset(_ rva: Int, _ sections: [Section]) -> Int? {
        for s in sections where rva >= s.rva && rva - s.rva < max(s.virtualSize, s.rawSize) {
            return rva - s.rva < s.rawSize ? s.rawOffset + rva - s.rva : nil
        }
        return nil
    }

    public var allImports: Set<String> { imports.union(delayImports) }

    /// The program's icon as the contents of an .ico file, which macOS can draw directly.
    public func iconFile() -> Data? {
        guard resourceRVA > 0, let base = Self.offset(resourceRVA, sections) else { return nil }
        // A directory's entries: (id, offset, isDirectory)
        func entries(_ at: Int) -> [(id: Int, at: Int, dir: Bool)] {
            guard let named = bytes.u16(at + 12), let ids = bytes.u16(at + 14) else { return [] }
            return (0 ..< min(named + ids, 4096)).compactMap { i in
                guard let id = bytes.u32(at + 16 + i * 8), let o = bytes.u32(at + 20 + i * 8) else { return nil }
                return (id, base + (o & 0x7FFF_FFFF), o & 0x8000_0000 != 0)
            }
        }
        func payload(_ at: Int, _ isDir: Bool, depth: Int = 0) -> Data? {
            if isDir { guard depth < 3, let first = entries(at).first else { return nil }; return payload(first.at, first.dir, depth: depth + 1) }
            guard let rva = bytes.u32(at), let size = bytes.u32(at + 4), size < 16 << 20, let o = Self.offset(rva, sections) else { return nil }
            return bytes.slice(o, size)
        }
        let types = entries(base)
        guard let groups = types.first(where: { $0.id == 14 && $0.dir }), let icons = types.first(where: { $0.id == 3 && $0.dir }),
              let group = entries(groups.at).first, let header = payload(group.at, group.dir) else { return nil }
        let images = Dictionary(entries(icons.at).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let g = Bytes(data: header)
        guard let count = g.u16(4), count > 0, count <= 64 else { return nil }
        var parts: [(entry: Data, image: Data)] = []
        for i in 0 ..< count {
            guard let entry = g.slice(6 + i * 14, 8), let id = g.u16(6 + i * 14 + 12), let e = images[id],
                  let image = payload(e.at, e.dir) else { continue }
            parts.append((entry, image))
        }
        guard !parts.isEmpty else { return nil }
        func le(_ v: Int, _ n: Int) -> Data { Data((0 ..< n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
        var out = le(0, 2) + le(1, 2) + le(parts.count, 2)
        var at = 6 + parts.count * 16
        for p in parts { out += p.entry + le(p.image.count, 4) + le(at, 4); at += p.image.count }
        for p in parts { out += p.image }
        return out
    }
}
