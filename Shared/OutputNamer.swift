import Foundation

enum OutputNamer {
    /// `base.ext`, or `base (1).ext`, `base (2).ext`… if taken. `ext == nil` names a folder.
    static func uniqueURL(in directory: URL, base: String, ext: String?) -> URL {
        let fm = FileManager.default
        func make(_ name: String) -> URL {
            if let ext { return directory.appendingPathComponent(name).appendingPathExtension(ext) }
            return directory.appendingPathComponent(name, isDirectory: true)
        }
        var candidate = make(base)
        var n = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = make("\(base) (\(n))")
            n += 1
        }
        return candidate
    }

    /// Hidden scratch file next to the final destination, so a failed or cancelled job never leaves
    /// a half-written file with a real name.
    static func tempURL(in directory: URL, base: String, ext: String) -> URL {
        directory.appendingPathComponent(".\(base).recast-\(UUID().uuidString.prefix(8))").appendingPathExtension(ext)
    }
}
