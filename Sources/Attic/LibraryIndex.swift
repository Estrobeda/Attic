import Foundation

/// Everything directly inside the ~/Library folders where apps keep settings, caches and data.
/// Read once per scan, then used to find each app's own files and to spot leftovers.
struct LibraryIndex {
    struct Entry {
        let url: URL
        /// Name without .plist / .savedState, lowercased.
        let key: String
        let label: String
        /// Login items only match by app ID, never by name.
        let idOnly: Bool
    }

    static let locations: [(folder: String, label: String, idOnly: Bool)] = [
        ("Application Support", "Application Support", false),
        ("Caches", "Caches", false),
        ("Preferences", "Preferences", false),
        ("Saved Application State", "Saved window state", false),
        ("Logs", "Logs", false),
        ("HTTPStorages", "Web data", false),
        ("WebKit", "Web data", false),
        ("LaunchAgents", "Login item", true),
    ]
    // ~/Library/Containers is left out on purpose: reading other apps' containers makes macOS
    // ask for permission over and over unless the app has Full Disk Access.

    static let strippedExtensions: Set<String> = ["plist", "savedState", "binarycookies"]

    let entries: [Entry]

    init() {
        let library = FileInfo.home.appendingPathComponent("Library")
        var entries: [Entry] = []
        for loc in Self.locations {
            for url in FileInfo.children(library.appendingPathComponent(loc.folder)) {
                let name = url.lastPathComponent
                if name.hasPrefix(".") { continue }
                if loc.folder == "Preferences" && url.pathExtension != "plist" { continue }
                entries.append(Entry(url: url, key: Self.key(for: url), label: loc.label, idOnly: loc.idOnly))
            }
        }
        self.entries = entries
    }

    static func key(for url: URL) -> String {
        var name = url.lastPathComponent
        if strippedExtensions.contains(url.pathExtension) {
            name = (name as NSString).deletingPathExtension
        }
        return name.lowercased()
    }

    /// The settings, caches and data that belong to one app.
    /// Matches by bundle ID (also "<id>.helper" and "<id>-ide" style variants) and by exact
    /// names, ignoring case and spaces: the app's display name, CFBundleName and executable name.
    func files(bundleID: String?, names: [String]) -> [ItemFile] {
        let id = bundleID?.lowercased()
        if let id, id.hasPrefix("com.apple.") { return [] }
        let wanted = Set(names.map { $0.lowercased().replacingOccurrences(of: " ", with: "") }.filter { $0.count >= 3 })
        return entries.compactMap { e -> ItemFile? in
            var match = false
            if let id, e.key == id || e.key.hasPrefix(id + ".") || e.key.hasPrefix(id + "-") { match = true }
            if !e.idOnly, wanted.contains(e.key.replacingOccurrences(of: " ", with: "")) { match = true }
            guard match else { return nil }
            return ItemFile(label: e.label, url: e.url, size: 0, isCore: false)
        }
    }
}
