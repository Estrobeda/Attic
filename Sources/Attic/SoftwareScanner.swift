import Foundation
import AppKit

/// Finds installed apps and command-line tools. Read-only: nothing here changes the disk.
struct SoftwareScanner {
    let fm = FileManager.default
    let home = FileInfo.home
    let index = LibraryIndex()
    let history = ShellHistory()

    enum Event {
        case status(String)
        case add([Item])
        case remove(Set<String>)
    }

    /// Finds everything without measuring sizes, so the list can show up within seconds.
    /// Fast sources go first; each batch is sent to the window as soon as it's ready.
    /// Sizes are measured afterwards (see CleanupModel).
    func discover(emit: (Event) async -> Void) async -> [Item] {
        var all: [Item] = []

        await emit(.status("Finding apps…"))
        let apps = scanApps()
        all += apps
        await emit(.add(apps))

        await emit(.status("Finding command-line tools…"))
        let tools = scanNpm() + scanPipx() + scanCargo() + scanLooseBinaries()
        all += tools
        await emit(.add(tools))

        await emit(.status("Reading Homebrew…"))
        let brew = scanHomebrew()
        // Apps installed by a cask are shown once, as the cask.
        let duplicateIDs = Set(all.filter { item in
            item.kind == .app && item.command == nil
                && brew.caskAppPaths.contains(item.mainURL?.resolvingSymlinksInPath().path ?? "")
        }.map(\.id))
        all.removeAll { duplicateIDs.contains($0.id) }
        all += brew.items
        await emit(.remove(duplicateIDs))
        await emit(.add(brew.items))

        await emit(.status("Looking for leftovers…"))
        let leftovers = LeftoverFinder(installed: all, index: index).scan()
        all += leftovers
        await emit(.add(leftovers))
        return all
    }

    /// For command-line tools: the later of "last typed in the shell" and "file last read".
    private func toolLastUsed(commands: [String], programFiles: [URL]) -> (Date?, String) {
        let typed = history.lastRun(of: commands)
        let read = FileInfo.latest(programFiles.map { FileInfo.accessDate($0.path) })
        let note = "Last run comes from your zsh history and when the program file was last read."
        return (FileInfo.latest([typed, read]), note)
    }

    // MARK: Apps

    private func appFolders() -> [URL] {
        let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        var folders: [URL] = []
        for root in roots where FileInfo.isDirectory(root) {
            folders.append(root)
            // One level of subfolders, e.g. /Applications/Utilities or "/Applications/Some Suite".
            for child in FileInfo.children(root) where child.pathExtension != "app" && FileInfo.isDirectory(child) {
                folders.append(child)
            }
        }
        return folders
    }

    private func scanApps() -> [Item] {
        var items: [Item] = []
        for folder in appFolders() {
            for url in FileInfo.children(folder) where url.pathExtension == "app" {
                items.append(appItem(url))
            }
        }
        return items
    }

    private func appItem(_ url: URL) -> Item {
        let bundle = Bundle(url: url)
        let bundleID = bundle?.bundleIdentifier
        let version = bundle?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let name = (fm.displayName(atPath: url.path) as NSString).deletingPathExtension
        let fromAppStore = fm.fileExists(atPath: url.appendingPathComponent("Contents/_MASReceipt/receipt").path)

        var source = fromAppStore ? "App Store" : "Direct download"
        var protectedReason: String?
        if let bundleID, bundleID.hasPrefix("com.apple."), !fromAppStore {
            // Apple apps from the App Store (Xcode, Pages, …) can go. The ones that ship with macOS can't.
            source = "Comes with macOS"
            protectedReason = "Comes with macOS and can't be removed."
        }

        var files = [ItemFile(label: "App", url: url, size: 0, isCore: true)]
        files += index.files(bundleID: bundleID, names: Self.appNames(name, bundle))

        let usage = Self.appUsage(spotlight: FileInfo.spotlightLastUsed(url), files: files, bundleID: bundleID)
        return Item(
            id: "app:" + url.path,
            kind: .app,
            name: name,
            source: source,
            version: version,
            bundleID: bundleID,
            files: files,
            lastUsed: usage.date,
            lastUsedNote: usage.note,
            protectedReason: protectedReason
        )
    }

    // MARK: Homebrew

    struct BrewResult {
        var items: [Item] = []
        /// Apps that belong to a cask, so they aren't listed twice.
        var caskAppPaths: Set<String> = []
    }

    /// Paths a cask's uninstall step deletes, and the receipts of installer packages it
    /// removes with pkgutil, that exist on this Mac right now.
    private func caskInstalledFiles(_ artifacts: [[String: Any]]) -> [URL] {
        func strings(_ value: Any?) -> [String] {
            if let s = value as? String { return [s] }
            return value as? [String] ?? []
        }
        var urls: [URL] = []
        var receiptPatterns: [String] = []
        for artifact in artifacts {
            for step in artifact["uninstall"] as? [[String: Any]] ?? [] {
                for path in strings(step["delete"]) where !path.contains("*") {
                    let u = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                    if fm.fileExists(atPath: u.path) { urls.append(u) }
                }
                receiptPatterns += strings(step["pkgutil"])
            }
        }
        guard !receiptPatterns.isEmpty else { return urls }
        // pkgutil IDs in casks are regular expressions, e.g. "com.microsoft.21.jdk" or "com\\.foo\\..*".
        let receipts = URL(fileURLWithPath: "/var/db/receipts")
        let regexes = receiptPatterns.compactMap { try? NSRegularExpression(pattern: "^(?:\($0))$") }
        for file in FileInfo.children(receipts) where file.pathExtension == "plist" {
            let id = file.deletingPathExtension().lastPathComponent
            let range = NSRange(id.startIndex..., in: id)
            if regexes.contains(where: { $0.firstMatch(in: id, range: range) != nil }) { urls.append(file) }
        }
        return urls
    }

    /// Names an app's folders may use: what Finder shows, CFBundleName and the executable's name
    /// (Electron apps often use a lowercase product name, e.g. "blockbench").
    static func appNames(_ displayName: String, _ bundle: Bundle?) -> [String] {
        // Generic executable names that many apps share (VS Code's is "Electron") must never match.
        let generic: Set<String> = ["electron", "app", "main", "launcher", "run", "start", "java", "python",
                                    "node", "applet", "stub", "wrapper", "universal", "macos", "mac"]
        let appPath = bundle?.bundleURL.resolvingSymlinksInPath().path
        let extra = [bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String,
                     bundle?.object(forInfoDictionaryKey: "CFBundleExecutable") as? String]
            .compactMap { $0 }
            .filter { !generic.contains($0.lowercased()) }
            // A name that's also a command-line tool from somewhere else (e.g. "eim") may be a folder
            // the tool shares. Commands the app installs itself (VS Code's `code`) don't count.
            .filter { name in
                guard let tool = Shell.which(name.lowercased()) else { return true }
                let real = URL(fileURLWithPath: tool).resolvingSymlinksInPath().path
                return appPath.map { real.hasPrefix($0 + "/") } ?? false
            }
        return [displayName] + extra
    }

    /// When an app was last used, from two sources. Spotlight's "last opened" date is wiped when an
    /// app updates, and misses apps that start at login, stay open or run as an extension. An app's
    /// own settings and data change when it runs, so their latest change is a second signal.
    /// Caches, logs and login items are left out: updaters and helpers write those on their own.
    static func appUsage(spotlight: Date?, files: [ItemFile], bundleID: String?) -> (date: Date?, note: String) {
        let ignored: Set<String> = ["Caches", "Logs", "Login item"]
        let activity = FileInfo.latest(files.filter { !$0.isCore && !ignored.contains($0.label) }.map { file in
            // A folder's own date only changes when something is added or removed directly in it,
            // so also look one level down.
            FileInfo.latest([FileInfo.modifiedDate(file.url)]
                            + FileInfo.children(file.url).prefix(200).map { FileInfo.modifiedDate($0) })
        } + [containerActivity(bundleID: bundleID)])
        switch (spotlight, activity) {
        case let (s?, a?) where a > s:
            return (a, "Last activity in its settings or data. macOS's own record (Spotlight) last saw it opened "
                    + Format.date(s) + ".")
        case (nil, let a?):
            return (a, "Last activity in its settings or data. macOS has no record of it being opened, "
                    + "which happens after an update, or when it starts at login or runs as an extension.")
        case (let s?, _):
            return (s, "Last opened, from macOS's own app usage records (Spotlight).")
        default:
            return (nil, hasFullDiskAccess
                    ? "macOS has no record of it being opened, and Attic found no recent changes in its settings or data."
                    : "macOS has no record of it being opened, and Attic found no recent changes in its settings or data. "
                      + "With Full Disk Access, Attic can also check sandboxed apps' data.")
        }
    }

    /// Whether Attic can read protected places such as other apps' sandbox containers.
    static let hasFullDiskAccess = FileManager.default.isReadableFile(
        atPath: FileInfo.home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path)

    /// Latest change in a sandboxed app's container and its extensions' containers
    /// (~/Library/Containers/<bundle ID>[.*]). Only with Full Disk Access: without it, macOS
    /// asks for permission for every app's container.
    static func containerActivity(bundleID: String?) -> Date? {
        guard hasFullDiskAccess, let bundleID else { return nil }
        let containers = FileInfo.home.appendingPathComponent("Library/Containers")
        var dates: [Date?] = []
        for container in FileInfo.children(containers)
        where container.lastPathComponent == bundleID || container.lastPathComponent.hasPrefix(bundleID + ".") {
            let library = container.appendingPathComponent("Data/Library")
            for sub in FileInfo.children(library) where !["Caches", "Logs"].contains(sub.lastPathComponent) {
                dates.append(FileInfo.modifiedDate(sub))
                dates += FileInfo.children(sub).prefix(200).map { FileInfo.modifiedDate($0) }
            }
            dates.append(FileInfo.modifiedDate(container.appendingPathComponent("Data/Documents")))
        }
        return FileInfo.latest(dates)
    }

    private func scanHomebrew() -> BrewResult {
        var result = BrewResult()
        guard let brew = Shell.which("brew") else { return result }
        let prefix = URL(fileURLWithPath: brew).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent()
        let info = Shell.run(brew, ["info", "--json=v2", "--installed"])
        guard info.ok,
              let json = try? JSONSerialization.jsonObject(with: Data(info.output.utf8)) as? [String: Any]
        else { return result }

        let formulae = json["formulae"] as? [[String: Any]] ?? []
        // Who needs whom, among installed formulae.
        var neededBy: [String: [String]] = [:]
        for f in formulae {
            guard let name = f["name"] as? String else { continue }
            for dep in f["dependencies"] as? [String] ?? [] {
                neededBy[(dep as NSString).lastPathComponent, default: []].append(name)
            }
        }

        for f in formulae {
            guard let name = f["name"] as? String else { continue }
            let fullName = f["full_name"] as? String ?? name
            let installed = (f["installed"] as? [[String: Any]])?.last
            let version = installed?["version"] as? String ?? ""
            let asDependency = installed?["installed_as_dependency"] as? Bool ?? false
            // A renamed formula keeps its old keg folder, e.g. sdl2-compat lives in Cellar/sdl2.
            let cellar = prefix.appendingPathComponent("Cellar")
            let kegNames = [name] + (f["oldnames"] as? [String] ?? []) + (f["aliases"] as? [String] ?? [])
            let keg = kegNames.map { cellar.appendingPathComponent($0) }.first { FileInfo.exists($0) }
                ?? cellar.appendingPathComponent(name)

            var programs: [URL] = []
            for versionDir in FileInfo.children(keg) {
                programs += FileInfo.children(versionDir.appendingPathComponent("bin"))
                programs += FileInfo.children(versionDir.appendingPathComponent("sbin"))
            }
            let (lastUsed, toolNote) = toolLastUsed(commands: programs.map(\.lastPathComponent), programFiles: programs)
            let note = programs.isEmpty
                ? "This is a library with no programs of its own, so there's no use to track." : toolNote

            var summary = f["desc"] as? String ?? ""
            if asDependency { summary = "Installed as a dependency. " + summary }

            var warning: String?
            if ["postgresql", "mysql", "mariadb", "mongodb", "redis"].contains(where: { name.hasPrefix($0) }) {
                warning = "May hold local databases in \(prefix.path)/var. Uninstalling leaves those in place."
            }

            result.items.append(Item(
                id: "brew:" + fullName,
                kind: .cli,
                name: name,
                source: "brew",
                version: version,
                summary: summary,
                files: [ItemFile(label: "Installed files", url: keg, size: 0, isCore: true)],
                lastUsed: lastUsed,
                lastUsedNote: note,
                command: UninstallCommand(executable: brew, arguments: ["uninstall"], name: fullName),
                neededBy: neededBy[name] ?? [],
                warning: warning
            ))
        }

        let appDirs = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
        for c in json["casks"] as? [[String: Any]] ?? [] {
            guard let token = c["token"] as? String else { continue }
            let fullToken = c["full_token"] as? String ?? token
            let displayName = (c["name"] as? [String])?.first ?? token
            let version = c["installed"] as? String ?? ""
            let caskroom = prefix.appendingPathComponent("Caskroom").appendingPathComponent(token)

            var appURLs: [URL] = []
            for artifact in c["artifacts"] as? [[String: Any]] ?? [] {
                for entry in artifact["app"] as? [Any] ?? [] {
                    guard let appName = entry as? String else { continue }
                    for dir in appDirs {
                        let u = dir.appendingPathComponent(appName)
                        if fm.fileExists(atPath: u.path) { appURLs.append(u) }
                    }
                }
            }
            for u in appURLs { result.caskAppPaths.insert(u.resolvingSymlinksInPath().path) }

            let bundleID = appURLs.first.flatMap { Bundle(url: $0)?.bundleIdentifier }
            var files = appURLs.map { ItemFile(label: "App", url: $0, size: 0, isCore: true) }
            files.append(ItemFile(label: "Homebrew files", url: caskroom, size: 0, isCore: true))
            // What the cask installed outside Homebrew's folder (e.g. a JDK from an installer
            // package). Counted as part of the app itself, so Attic only calls it removed once
            // these are really gone.
            let known = Set(files.map(\.url))
            files += caskInstalledFiles(c["artifacts"] as? [[String: Any]] ?? [])
                .filter { !known.contains($0) }
                .map { ItemFile(label: $0.pathExtension == "plist" && $0.path.hasPrefix("/var/db/receipts")
                                    ? "Installer receipt" : "Installed by its package",
                                url: $0, size: 0, isCore: true) }
            files += index.files(bundleID: bundleID, names: Self.appNames(displayName, appURLs.first.flatMap { Bundle(url: $0) }))

            let usage = Self.appUsage(spotlight: FileInfo.latest(appURLs.map { FileInfo.spotlightLastUsed($0) }),
                                      files: files, bundleID: bundleID)
            result.items.append(Item(
                id: "cask:" + fullToken,
                kind: .app,
                name: displayName,
                source: "Homebrew cask",
                version: version,
                bundleID: bundleID,
                summary: c["desc"] as? String ?? "",
                files: files,
                lastUsed: usage.date,
                lastUsedNote: usage.note,
                command: UninstallCommand(executable: brew, arguments: ["uninstall", "--cask"], name: fullToken)
            ))
        }
        return result
    }

    // MARK: npm

    private func scanNpm() -> [Item] {
        guard let npm = Shell.which("npm") else { return [] }
        let root = Shell.run(npm, ["root", "-g"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return [] }

        var packageDirs: [URL] = []
        for child in FileInfo.children(URL(fileURLWithPath: root)) where !child.lastPathComponent.hasPrefix(".") {
            if child.lastPathComponent.hasPrefix("@") {
                packageDirs += FileInfo.children(child)   // scoped packages, e.g. @angular/cli
            } else {
                packageDirs.append(child)
            }
        }

        return packageDirs.map { dir -> Item in
            let pkg = FileInfo.readJSON(dir.appendingPathComponent("package.json")) as? [String: Any] ?? [:]
            let name = pkg["name"] as? String ?? dir.lastPathComponent
            var commands: [String] = []
            var programs: [URL] = []
            if let b = pkg["bin"] as? String {
                commands = [(name as NSString).lastPathComponent]
                programs = [dir.appendingPathComponent(b)]
            } else if let b = pkg["bin"] as? [String: String] {
                commands = Array(b.keys)
                programs = b.values.map { dir.appendingPathComponent($0) }
            }
            let (lastUsed, note) = toolLastUsed(commands: commands, programFiles: programs)
            let bundled = ["npm", "corepack"].contains(name)
            return Item(
                id: "npm:" + name,
                kind: .cli,
                name: name,
                source: "npm",
                version: pkg["version"] as? String ?? "",
                summary: pkg["description"] as? String ?? "",
                files: [ItemFile(label: "Installed files", url: dir, size: 0, isCore: true)],
                lastUsed: lastUsed,
                lastUsedNote: note,
                command: UninstallCommand(executable: npm, arguments: ["uninstall", "-g"], name: name),
                protectedReason: bundled ? "Comes with Node.js." : nil
            )
        }
    }

    // MARK: pipx

    private func scanPipx() -> [Item] {
        var homes = [home.appendingPathComponent(".local/pipx"), home.appendingPathComponent(".local/share/pipx")]
        if let custom = ProcessInfo.processInfo.environment["PIPX_HOME"] {
            homes.insert(URL(fileURLWithPath: custom), at: 0)
        }
        let pipx = Shell.which("pipx")
        var items: [Item] = []
        var seen = Set<String>()
        for pipxHome in homes {
            for venv in FileInfo.children(pipxHome.appendingPathComponent("venvs")) where FileInfo.isDirectory(venv) {
                let name = venv.lastPathComponent
                guard seen.insert(name).inserted else { continue }
                let meta = FileInfo.readJSON(venv.appendingPathComponent("pipx_metadata.json")) as? [String: Any]
                let main = meta?["main_package"] as? [String: Any]
                let apps = main?["apps"] as? [String] ?? []
                let (lastUsed, note) = toolLastUsed(
                    commands: apps, programFiles: apps.map { venv.appendingPathComponent("bin/" + $0) })
                items.append(Item(
                    id: "pipx:" + name,
                    kind: .cli,
                    name: name,
                    source: "pipx",
                    version: main?["package_version"] as? String ?? "",
                    files: [ItemFile(label: "Installed files", url: venv, size: 0, isCore: true)],
                    lastUsed: lastUsed,
                    lastUsedNote: note,
                    command: pipx.map { UninstallCommand(executable: $0, arguments: ["uninstall"], name: name) }
                ))
            }
        }
        return items
    }

    // MARK: Cargo

    private func scanCargo() -> [Item] {
        let cargoHome = ProcessInfo.processInfo.environment["CARGO_HOME"].map { URL(fileURLWithPath: $0) }
            ?? home.appendingPathComponent(".cargo")
        guard let json = FileInfo.readJSON(cargoHome.appendingPathComponent(".crates2.json")) as? [String: Any],
              let installs = json["installs"] as? [String: Any]
        else { return [] }
        let cargo = cargoHome.appendingPathComponent("bin/cargo").path
        let hasCargo = fm.isExecutableFile(atPath: cargo)

        var items: [Item] = []
        for (key, value) in installs {
            // Keys look like "ripgrep 14.1.0 (registry+https://…)".
            let parts = key.split(separator: " ")
            guard let crate = parts.first.map(String.init) else { continue }
            let bins = (value as? [String: Any])?["bins"] as? [String] ?? []
            let binURLs = bins.map { cargoHome.appendingPathComponent("bin/" + $0) }
            let (lastUsed, note) = toolLastUsed(commands: bins, programFiles: binURLs)
            items.append(Item(
                id: "cargo:" + crate,
                kind: .cli,
                name: crate,
                source: "cargo",
                version: parts.count > 1 ? String(parts[1]) : "",
                summary: bins.isEmpty ? "" : "Installs " + bins.joined(separator: ", "),
                files: binURLs.map { ItemFile(label: "Program", url: $0, size: 0, isCore: true) },
                lastUsed: lastUsed,
                lastUsedNote: note,
                command: hasCargo ? UninstallCommand(executable: cargo, arguments: ["uninstall"], name: crate) : nil
            ))
        }
        return items
    }

    // MARK: Loose programs

    /// Programs in the usual bin folders that no package manager owns,
    /// e.g. something a .pkg installer put there or that was copied in by hand.
    private func scanLooseBinaries() -> [Item] {
        let dirs = ["/usr/local/bin", "/opt/homebrew/bin",
                    home.appendingPathComponent(".local/bin").path, home.appendingPathComponent("bin").path]
        let owned = ["/Cellar/", "/Caskroom/", "/node_modules/", "/pipx/", "/.cargo/", "/Homebrew/", ".app/Contents/"]
        var items: [Item] = []
        var seen = Set<String>()
        for dir in dirs {
            for url in FileInfo.children(URL(fileURLWithPath: dir)) {
                let name = url.lastPathComponent
                if name.hasPrefix(".") || name == "brew" { continue }
                let target = url.resolvingSymlinksInPath()
                if owned.contains(where: { target.path.contains($0) }) { continue }
                if FileInfo.isDirectory(target) || !fm.isExecutableFile(atPath: target.path) { continue }
                guard seen.insert(url.path).inserted else { continue }
                let isLink = FileInfo.isSymlink(url)
                let (lastUsed, note) = toolLastUsed(commands: [name], programFiles: [url])
                // For a link, only the link is removed (not what it points to), so it frees almost nothing.
                let file = ItemFile(label: isLink ? "Link" : "Program", url: url,
                                    size: 0, isCore: true)
                items.append(Item(
                    id: "bin:" + url.path,
                    kind: .cli,
                    name: name,
                    source: "other",
                    summary: isLink ? "Link to " + (target.path as NSString).abbreviatingWithTildeInPath
                                    : "Not managed by a package manager",
                    files: [file],
                    lastUsed: lastUsed,
                    lastUsedNote: note
                ))
            }
        }
        return items
    }
}
