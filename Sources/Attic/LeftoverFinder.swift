import Foundation
import AppKit

/// Finds folders and files left behind by apps and tools that are no longer installed.
///
/// This is a best guess, so every result gets one of three labels:
/// - Safe to remove: caches, logs and saved window state of something not installed. They only speed
///   things up or record history.
/// - Owner removed: named after an app ID when nothing from that developer is installed, a login item
///   that starts a program that is gone, or a known tool folder whose tool is gone.
/// - Check first: doesn't match anything installed, but the match is uncertain.
/// Leftovers only ever go to the Trash, so a wrong guess can be put back.
struct LeftoverFinder {
    let fm = FileManager.default
    let home = FileInfo.home
    let index: LibraryIndex
    /// Library entries already shown as part of an installed app.
    let claimed: Set<String>

    private var bundleIDs = Set<String>()     // lowercased
    private var vendors = Set<String>()       // "com.vendor", lowercased
    private var names = Set<String>()         // app and tool names, lowercased

    init(installed: [Item], index: LibraryIndex) {
        self.index = index
        self.claimed = Set(installed.flatMap { $0.files.map { $0.url.path } })

        // Every app Spotlight knows about anywhere on the Mac, so apps outside /Applications count too.
        let found = Shell.run("/usr/bin/mdfind", ["kMDItemContentType == 'com.apple.application-bundle'"])
        for path in found.output.split(separator: "\n") {
            let url = URL(fileURLWithPath: String(path))
            if let id = Bundle(url: url)?.bundleIdentifier { addBundleID(id) }
            addName(url.deletingPathExtension().lastPathComponent)
        }
        for app in NSWorkspace.shared.runningApplications {
            if let id = app.bundleIdentifier { addBundleID(id) }
            if let n = app.localizedName { addName(n) }
        }
        for item in installed {
            if let id = item.bundleID { addBundleID(id) }
            addName(item.name)
        }
        if let own = Bundle.main.bundleIdentifier { addBundleID(own) }
    }

    private mutating func addBundleID(_ id: String) {
        let l = id.lowercased()
        bundleIDs.insert(l)
        let parts = l.split(separator: ".")
        if parts.count >= 2 { vendors.insert(parts[0...1].joined(separator: ".")) }
    }

    private mutating func addName(_ n: String) {
        let l = n.lowercased().trimmingCharacters(in: .whitespaces)
        if !l.isEmpty { names.insert(l) }
    }

    func scan() -> [Item] {
        var items: [Item] = []
        for e in index.entries where !claimed.contains(e.url.path) {
            if e.label == "Login item" {
                if let item = brokenLoginItem(e) { items.append(item) }
                continue
            }
            guard let result = classify(e) else { continue }
            items.append(item(e.url, kind: e.label, owner: guessOwner(e.key),
                              reason: result.reason, confidence: result.confidence))
        }
        items += toolFolders()
        return items
    }

    private func item(_ url: URL, kind: String, owner: String, reason: String,
                      confidence: LeftoverConfidence) -> Item {
        Item(
            id: "leftover:" + url.path,
            kind: .leftover,
            name: url.lastPathComponent,
            source: kind,
            summary: reason,
            files: [ItemFile(label: kind, url: url, size: 0, isCore: true)],
            lastUsed: FileInfo.modifiedDate(url),
            lastUsedNote: "Last modified date of the folder or file.",
            confidence: confidence,
            owner: owner
        )
    }

    private func guessOwner(_ key: String) -> String {
        let parts = key.split(separator: ".")
        if parts.count >= 3, let last = parts.last { return String(last) }
        return key
    }

    /// nil = belongs to something installed or to macOS.
    private func classify(_ e: LibraryIndex.Entry) -> (confidence: LeftoverConfidence, reason: String)? {
        var key = e.key
        if key.hasPrefix("com.apple") || key.hasPrefix("apple") || key.hasPrefix("group.com.apple") { return nil }
        if key.hasPrefix("group.") { key.removeFirst("group.".count) }
        let disposable = ["Caches", "Logs", "Saved window state"].contains(e.label)

        let parts = key.split(separator: ".")
        if parts.count >= 3 && !key.contains(" ") {
            for id in bundleIDs where id == key || key.hasPrefix(id + ".") || id.hasPrefix(key + ".") {
                return nil
            }
            if let last = parts.last, names.contains(String(last)) { return nil }
            if RemovedApps.owns(key) { return (.ownerRemoved, "Belonged to an app you removed with Attic.") }
            if disposable { return (.safe, "\(e.label) of an app that isn't installed. Safe to delete.") }
            let vendor = parts[0...1].joined(separator: ".")
            if vendors.contains(vendor) {
                return (.checkFirst, "No installed app uses this ID, but other apps from the same developer are installed.")
            }
            return (.ownerRemoved, "No app from this developer is installed.")
        }

        if Self.systemNames.contains(key) || isSystemProgram(e.url.deletingPathExtension().lastPathComponent) {
            return nil
        }
        if names.contains(key) { return nil }
        // "Google" matches "Google Chrome", "Code" matches "Visual Studio Code".
        if key.count >= 3 {
            for n in names where n.count >= 3 && (n.contains(key) || key.contains(n)) { return nil }
        }
        if let alias = Self.cliAliases[key], Shell.which(alias) != nil { return nil }
        if Shell.which(key) != nil { return nil }
        if RemovedApps.owns(key) { return (.ownerRemoved, "Belonged to an app you removed with Attic.") }
        if disposable { return (.safe, "\(e.label) of something that isn't installed. Safe to delete.") }
        return (.checkFirst, "Doesn't match any installed app or tool by name. Look inside before removing.")
    }

    /// Folders named after built-in macOS programs (background services).
    private func isSystemProgram(_ name: String) -> Bool {
        let places = ["/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/System/Library/CoreServices/",
                      "/System/Library/PrivateFrameworks/", "/System/Applications/"]
        for p in places {
            for suffix in ["", ".app", ".framework"] where fm.fileExists(atPath: p + name + suffix) {
                return true
            }
        }
        return false
    }

    static let cliAliases: [String: String] = [
        "homebrew": "brew", "go-build": "go", "pypoetry": "poetry", "node-gyp": "node",
        "pip": "pip3", "ms-playwright": "node", "typescript": "tsc",
    ]

    /// Names in ~/Library that belong to macOS itself.
    static let systemNames: Set<String> = [
        "addressbook", "animoji", "callhistorydb", "callhistorytransactions", "clouddocs", "crashreporter",
        "diagnosticreports", "diskimages", "dock", "fileprovider", "knowledge", "mobilesync", "syncservices",
        "icloud", "quick look", "quicklook", "speechrecognitioncore", "familycircle", "identityservices",
        "accounts", "ckmanagedsharing", "geoservices", "cloudkit", "metadata", "assistant", "assistants",
        "siri", "spotlight", "contacts", "mail", "messages", "safari", "photos", "music", "tv", "books",
        "notes", "reminders", "calendars", "keychains", "cookies", "byhost", "parentalcontrols", "passes",
        "personalizationportrait", "shortcuts", "stocks", "weather", "news", "translation", "trial",
        "sharedfilelist", "callservices", "fontcollections", "colorpickers", "colors", "compositions",
        "input methods", "keyboard layouts", "screen savers", "sounds", "spelling", "services",
        "voicetrigger", "accessibility", "audio", "bluetooth", "familysettings", "findmy", "facetime",
        "homekit", "mobile documents", "studentd", "texture", "userdictionary", "networkservices",
        "diagnostics", "sidecar", "universalaccess", "videos", "watchlist", "wallpaper", "photosui",
        "com.crashlytics", "geod", "nsurlsessiond", "cloudd", "akd", "storeassetd", "softwareupdate",
        "appstore", "app store", "finder", "systemsettings", "system preferences", "screentime",
        "coresimulator", "developer", "xcode", "instruments", "smartcard", "jamf", "managed preferences",
    ]

    // MARK: Login items whose program is gone

    private func brokenLoginItem(_ e: LibraryIndex.Entry) -> Item? {
        guard e.url.pathExtension == "plist",
              let data = try? Data(contentsOf: e.url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
        guard let program, program.hasPrefix("/"), !fm.fileExists(atPath: program) else { return nil }
        let short = (program as NSString).abbreviatingWithTildeInPath
        return item(e.url, kind: "Login item", owner: (program as NSString).lastPathComponent,
                    reason: "Tries to start \(short) at login, but it's gone.", confidence: .ownerRemoved)
    }

    // MARK: Hidden folders of developer tools

    /// Hidden folders in the home folder that belong to a known tool, checked against that tool.
    /// Folders that can hold keys or passwords (.ssh, .aws, .kube, .gnupg) are never suggested.
    static let knownToolFolders: [(folder: String, owner: String, commands: [String], bundleIDs: [String])] = [
        (".npm", "npm", ["npm"], []),
        (".node-gyp", "Node.js", ["node"], []),
        (".yarn", "Yarn", ["yarn"], []),
        (".rustup", "Rust", ["rustup", "cargo"], []),
        (".gradle", "Gradle", ["gradle", "java"], ["com.google.android.studio"]),
        (".m2", "Maven", ["mvn"], ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]),
        (".android", "Android tools", ["adb"], ["com.google.android.studio"]),
        (".docker", "Docker", ["docker"], ["com.docker.docker"]),
        (".vscode", "Visual Studio Code", ["code"], ["com.microsoft.vscode"]),
        (".atom", "Atom", ["atom"], ["com.github.atom"]),
        (".cocoapods", "CocoaPods", ["pod"], []),
        (".pyenv", "pyenv", ["pyenv"], []),
        (".rbenv", "rbenv", ["rbenv"], []),
        (".deno", "Deno", ["deno"], []),
        (".pub-cache", "Dart / Flutter", ["dart", "flutter"], []),
        (".dartServer", "Dart / Flutter", ["dart", "flutter"], []),
        (".minikube", "minikube", ["minikube"], []),
        (".colima", "Colima", ["colima"], []),
        (".lima", "Lima", ["limactl"], []),
        (".ollama", "Ollama", ["ollama"], ["com.electron.ollama"]),
        (".vagrant.d", "Vagrant", ["vagrant"], []),
        (".composer", "Composer", ["composer"], []),
        (".conda", "Conda", ["conda"], []),
        (".terraform.d", "Terraform", ["terraform", "tofu"], []),
    ]

    private func toolFolders() -> [Item] {
        var items: [Item] = []
        for t in Self.knownToolFolders {
            let url = home.appendingPathComponent(t.folder)
            guard FileInfo.isDirectory(url) else { continue }
            if t.commands.contains(where: { Shell.which($0) != nil }) { continue }
            if t.bundleIDs.contains(where: { bundleIDs.contains($0) }) { continue }
            items.append(item(url, kind: "Hidden folder", owner: t.owner,
                              reason: "\(t.owner) is no longer installed.", confidence: .ownerRemoved))
        }
        return items
    }
}
