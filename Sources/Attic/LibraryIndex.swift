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
    func files(bundleID: String?, name: String) -> [ItemFile] {
        let id = bundleID?.lowercased()
        if let id, id.hasPrefix("com.apple.") { return [] }
        let lname = name.lowercased()
        return entries.compactMap { e -> ItemFile? in
            var match = false
            if let id, e.key == id || e.key.hasPrefix(id + ".") { match = true }
            if !e.idOnly, lname.count >= 3, e.key == lname { match = true }
            guard match else { return nil }
            return ItemFile(label: e.label, url: e.url, size: FileInfo.diskSize(e.url), isCore: false)
        }
    }
}
