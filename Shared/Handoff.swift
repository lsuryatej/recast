import Foundation

/// What the user picked, either from the Finder menu or the dialog.
enum ConvertChoice: Hashable, Codable {
    case format(TargetFormat)
    case shrink(ShrinkTarget)

    var displayName: String {
        switch self {
        case .format(let f): return f.displayName
        case .shrink(let s): return s.displayName
        }
    }

    /// Compact string form used for the URL scheme and for "remember last choice".
    var token: String {
        switch self {
        case .format(let f): return "fmt:\(f.rawValue)"
        case .shrink(let s): return "shrink:\(s.number)"
        }
    }

    init?(token: String) {
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "fmt":
            guard let f = TargetFormat(rawValue: parts[1]) else { return nil }
            self = .format(f)
        case "shrink":
            guard let s = ShrinkTarget(text: parts[1]) else { return nil }
            self = .shrink(s)
        default:
            return nil
        }
    }
}

/// The sandboxed Finder extension can't run ffmpeg, so it hands work to the app through
/// a recast:// URL. Paths travel as repeated `f` query items.
///
///   recast://convert?choice=fmt:mp3&f=/path/a.opus&f=/path/b.opus
///   recast://dialog?f=/path/folder
///   recast://dialog?mode=shrink&f=/path/a.mp4
enum Handoff {
    static let scheme = "recast"

    enum Request {
        case convert(ConvertChoice, [URL])
        /// `shrink` opens the dialog on the size box instead of a format.
        case dialog([URL], shrink: Bool = false)
    }

    static func url(for request: Request) -> URL? {
        var comps = URLComponents()
        comps.scheme = scheme
        var items: [URLQueryItem] = []
        let files: [URL]
        switch request {
        case .convert(let choice, let urls):
            comps.host = "convert"
            items.append(URLQueryItem(name: "choice", value: choice.token))
            files = urls
        case .dialog(let urls, let shrink):
            comps.host = "dialog"
            if shrink { items.append(URLQueryItem(name: "mode", value: "shrink")) }
            files = urls
        }
        items += files.map { URLQueryItem(name: "f", value: $0.path) }
        // URLComponents leaves & = + unescaped inside values, which breaks names like
        // "Tom & Jerry.mp4". Encode values ourselves with a strict character set.
        comps.percentEncodedQueryItems = items.map {
            URLQueryItem(name: $0.name, value: $0.value?.addingPercentEncoding(withAllowedCharacters: strictQueryValue))
        }
        return comps.url
    }

    private static let strictQueryValue: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=+?#/:")
        set.insert(charactersIn: "/:")
        return set
    }()

    static func parse(_ url: URL) -> Request? {
        guard url.scheme == scheme,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let items = comps.queryItems ?? []
        let files = items.filter { $0.name == "f" }.compactMap { $0.value }.map { URL(fileURLWithPath: $0) }
        switch comps.host {
        case "convert":
            guard let token = items.first(where: { $0.name == "choice" })?.value,
                  let choice = ConvertChoice(token: token) else { return nil }
            return .convert(choice, files)
        case "dialog":
            return .dialog(files, shrink: items.contains { $0.name == "mode" && $0.value == "shrink" })
        default:
            return nil
        }
    }
}
