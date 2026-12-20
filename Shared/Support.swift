import CryptoKit
import Foundation

/// SHA-256 checks for downloaded tools.
enum Checksum {
    /// Reads a `sha256sum`-style file ("<64 hex chars>  name") and returns the lowercased hash.
    static func expectedSHA256(fromChecksumFile data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8),
              let first = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let hash = first.lowercased()
        guard hash.count == 64, hash.allSatisfy(\.isHexDigit) else { return nil }
        return hash
    }

    static func sha256Hex(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe))
            .map { String(format: "%02x", $0) }.joined()
    }
}

/// MP3 bitrates LAME encodes as-is. Anything in between gets rounded up by the encoder,
/// which can push a "shrink to fit" file over its limit.
enum MP3Bitrate {
    static let standard = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]

    /// The highest standard bitrate at or below `budget` kbps, or nil when even 32 kbps is too much.
    static func floor(_ budget: Int) -> Int? {
        standard.last { $0 <= budget }
    }
}

enum FileKind {
    /// A real folder, not a package such as .app or .photoslibrary. Folder names may contain dots
    /// ("Shoot.v2"), so the path extension alone doesn't tell.
    static func isPlainFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        let isDirectory = values?.isDirectory ?? url.hasDirectoryPath
        let isPackage = values?.isPackage ?? false
        return isDirectory && !isPackage
    }
}

/// Preferences both the app and the Finder extension read. With a team-signed build they share an
/// App Group, so a choice made in the dialog also shows up as "Again" in Finder. Ad-hoc builds have
/// no App Group and each side keeps its own copy.
enum SharedDefaults {
    static let groupID: String? = {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "RecastAppGroup") as? String,
              !id.isEmpty, !id.hasPrefix("$(") else { return nil }
        return id
    }()

    static let store: UserDefaults = groupID.flatMap(UserDefaults.init(suiteName:)) ?? .standard
}
