import Foundation
import AppKit
import SwiftUI

struct RemovalRequest: Identifiable {
    let id = UUID()
    let items: [Item]
}

struct RemovalOutcome {
    var removed: [Item] = []
    var failures: [(name: String, message: String)] = []
    var freed: Int64 = 0
    /// (where it was, where it is in the Trash), for Undo.
    var trashed: [(original: URL, inTrash: URL)] = []
    /// Package manager commands that ran. These can't be undone from here.
    var commandsRun: [String] = []
}

struct Toast: Identifiable {
    let id = UUID()
    let text: String
    let canUndo: Bool
}

enum ScanPhase: Equatable {
    case idle
    case discovering(String)
    case measuring(done: Int, total: Int)
}

/// Collects sizes measured on background threads until the window picks them up.
final class SizeCollector: @unchecked Sendable {  // guarded by `lock`
    private let lock = NSLock()
    private var pending: [String: [Int64]] = [:]
    private var doneCount = 0

    func add(id: String, sizes: [Int64]) {
        lock.lock()
        pending[id] = sizes
        doneCount += 1
        lock.unlock()
    }

    func drain() -> (sizes: [String: [Int64]], done: Int) {
        lock.lock()
        defer { lock.unlock() }
        let out = pending
        pending = [:]
        return (out, doneCount)
    }
}

@MainActor
final class CleanupModel: ObservableObject {
    @Published var items: [Item] = []
    @Published var phase: ScanPhase = .idle
    @Published var lastScan: Date?
    @Published var toast: Toast?
    /// Bundle IDs of the apps open right now, kept current as apps launch and quit.
    @Published private(set) var runningBundleIDs: Set<String> = []
    private var workspaceObservers: [NSObjectProtocol] = []

    init() {
        refreshRunning()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshRunning() }
            })
        }
        // Coming back to Attic after removing something in Finder or Terminal: drop what's gone.
        workspaceObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pruneMissing() }
            })
    }

    /// Removes items whose app, tool or folder no longer exists on disk.
    func pruneMissing() {
        guard !isScanning, !items.isEmpty else { return }
        items.removeAll { item in
            let check = item.coreFiles.isEmpty ? item.files : item.coreFiles
            return !check.isEmpty && check.allSatisfy { !FileInfo.exists($0.url) }
        }
    }

    /// When Attic last saw each app running (bundle ID → date), kept between launches.
    /// Covers what Spotlight misses, from the first time Attic runs onwards.
    private var seenRunning: [String: Date] =
        (UserDefaults.standard.dictionary(forKey: "seenRunning") as? [String: Date]) ?? [:]

    private func refreshRunning() {
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let now = Date()
        for id in runningBundleIDs { seenRunning[id] = now }
        UserDefaults.standard.set(seenRunning, forKey: "seenRunning")
        // Keep "Last used" current for apps that just started or quit.
        for i in items.indices where items[i].kind == .app {
            if let id = items[i].bundleID, runningBundleIDs.contains(id) { items[i] = withSeenRunning(items[i]) }
        }
    }

    private func withSeenRunning(_ item: Item) -> Item {
        guard item.kind == .app, let id = item.bundleID, let seen = seenRunning[id],
              seen > (item.lastUsed ?? .distantPast) else { return item }
        var item = item
        item.lastUsed = seen
        item.lastUsedNote = "Attic last saw it running then."
        return item
    }

    func isRunning(_ item: Item) -> Bool {
        guard item.kind == .app, let id = item.bundleID else { return false }
        return runningBundleIDs.contains(id)
    }

    var isScanning: Bool { phase != .idle }

    var scanStatus: String {
        switch phase {
        case .idle: return ""
        case .discovering(let text): return text
        case let .measuring(done, total): return "Measuring sizes · \(done) of \(total)"
        }
    }

    private var lastOutcome: RemovalOutcome?

    // MARK: Scan

    /// Two passes. First everything is listed without sizes, batch by batch, so the window is
    /// usable within seconds. Then sizes are measured in the background and filled in as they
    /// arrive; apps come first.
    func scan() {
        guard !isScanning else { return }
        items = []
        phase = .discovering("Starting…")
        let model = self   // lives as long as the app
        Task {
            await Task.detached(priority: .userInitiated) {
                _ = await SoftwareScanner().discover { event in
                    await model.apply(event)
                }
            }.value
            await measureSizes()
            phase = .idle
            lastScan = Date()
        }
    }

    private func apply(_ event: SoftwareScanner.Event) {
        switch event {
        case .status(let text):
            phase = .discovering(text)
        case .add(let new):
            items += new.map(withSeenRunning)
        case .remove(let ids):
            items.removeAll { ids.contains($0.id) }
        }
    }

    private func measureSizes() async {
        let order: [ItemKind] = [.app, .cli, .leftover]
        let todo = items.filter { !$0.sizeKnown }
            .sorted { (order.firstIndex(of: $0.kind) ?? 0) < (order.firstIndex(of: $1.kind) ?? 0) }
        guard !todo.isEmpty else { return }
        let collector = SizeCollector()
        phase = .measuring(done: 0, total: todo.count)

        let worker = Task.detached(priority: .utility) {
            DispatchQueue.concurrentPerform(iterations: todo.count) { i in
                let sizes = todo[i].files.map { FileInfo.diskSize($0.url) }
                collector.add(id: todo[i].id, sizes: sizes)
            }
        }
        while true {
            try? await Task.sleep(nanoseconds: 400_000_000)
            let (sizes, done) = collector.drain()
            applySizes(sizes)
            phase = .measuring(done: done, total: todo.count)
            if done >= todo.count { break }
        }
        await worker.value
    }

    private func applySizes(_ sizes: [String: [Int64]]) {
        guard !sizes.isEmpty else { return }
        var updated = items
        for i in updated.indices {
            guard let s = sizes[updated[i].id], s.count == updated[i].files.count else { continue }
            for j in s.indices { updated[i].files[j].size = s[j] }
            updated[i].sizeKnown = true
        }
        items = updated
    }

    // MARK: Remove

    /// Removes the items after the person confirmed in the sheet.
    /// Apps and leftovers go to the Trash. Tools are removed with their package manager.
    /// With keepData off, the app's settings, caches and data go to the Trash as well.
    func remove(_ items: [Item], keepData: Bool) async -> RemovalOutcome {
        let removable = items.filter(\.canRemove)
        let outcome = await Task.detached(priority: .userInitiated) {
            Remover().run(removable, keepData: keepData)
        }.value

        let removedIDs = Set(outcome.removed.map(\.id))
        self.items.removeAll { removedIDs.contains($0.id) }
        pruneMissing()   // also drops anything a package manager removed along with it
        if !outcome.removed.isEmpty {
            lastOutcome = outcome
            let what = outcome.removed.count == 1 ? outcome.removed[0].name : "\(outcome.removed.count) items"
            let verb = outcome.trashed.isEmpty ? "uninstalled" : "moved to the Trash"
            showToast("\(what) \(verb) · \(Format.bytes(outcome.freed)) freed", canUndo: !outcome.trashed.isEmpty)
        }
        return outcome
    }

    /// Puts back everything the last removal moved to the Trash.
    /// Tools removed with a package manager need reinstalling with that tool.
    func undo() {
        guard let outcome = lastOutcome else { return }
        lastOutcome = nil
        var failed = 0
        for pair in outcome.trashed.reversed() {
            do {
                try FileManager.default.createDirectory(at: pair.original.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: pair.inTrash, to: pair.original)
            } catch {
                failed += 1
            }
        }
        // Bring back rows whose files are all back in place.
        let restored = outcome.removed.filter { item in
            item.command == nil && item.coreFiles.allSatisfy { FileInfo.exists($0.url) }
        }
        items += restored
        var text = failed == 0 ? "Put back from the Trash" : "Put back, but \(failed) items couldn't be moved back"
        if !outcome.commandsRun.isEmpty {
            text += ". Reinstall tools with their package manager, e.g. brew install"
        }
        showToast(text, canUndo: false)
    }

    func showToast(_ text: String, canUndo: Bool) {
        let t = Toast(text: text, canUndo: canUndo)
        withAnimation { toast = t }
        Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if toast?.id == t.id { withAnimation { toast = nil } }
        }
    }

    func reveal(_ item: Item) {
        guard let url = item.mainURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Helpers for the confirmation sheet

    static func runningApps(in items: [Item]) -> [Item] {
        items.filter { item in
            guard item.kind == .app, let id = item.bundleID else { return false }
            return !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
        }
    }
}

/// Does the actual removing. Runs off the main thread.
struct Remover {
    let fm = FileManager.default

    func run(_ items: [Item], keepData: Bool) -> RemovalOutcome {
        var outcome = RemovalOutcome()
        var gone: [Item] = []

        // 1. Quit apps that are open.
        var stillRunning = Set<String>()
        for item in items where item.kind == .app {
            guard let id = item.bundleID else { continue }
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            running.forEach { $0.terminate() }
            let deadline = Date().addingTimeInterval(8)
            while running.contains(where: { !$0.isTerminated }) && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.2)
            }
            if running.contains(where: { !$0.isTerminated }) { stillRunning.insert(item.id) }
        }
        for item in items where stillRunning.contains(item.id) {
            outcome.failures.append((item.name, "It's still open. Quit it and try again."))
        }
        let toRemove = items.filter { !stillRunning.contains($0.id) }

        // 2. Package manager commands, one per tool, so related packages go together.
        let withCommand = toRemove.filter { $0.command != nil }
        let groups = Dictionary(grouping: withCommand) { $0.command!.groupKey }
        for (_, group) in groups.sorted(by: { $0.key < $1.key }) {
            guard let first = group.first?.command else { continue }
            let args = first.arguments + group.compactMap { $0.command?.name }
            let result = Shell.run(first.executable, args)
            outcome.commandsRun.append(([first.tool] + args).joined(separator: " "))
            for item in group {
                // Check the disk: with several packages in one command, some may have gone and some not.
                // A single package whose command failed counts as not removed, even if some of its
                // files went (Homebrew can drop its own records before an installer step fails).
                let filesGone = item.coreFiles.allSatisfy { !FileInfo.exists($0.url) }
                if filesGone && (result.ok || group.count > 1) {
                    gone.append(item)
                } else {
                    let message = [result.error, result.output]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .first { !$0.isEmpty } ?? "\(first.tool) didn't remove it."
                    outcome.failures.append((item.name, String(message.prefix(400))))
                }
            }
        }

        // 3. Everything else: move the app or folder to the Trash.
        for item in toRemove where item.command == nil {
            var ok = true
            for file in item.coreFiles {
                switch trash(file.url) {
                case .success(let inTrash):
                    if let inTrash { outcome.trashed.append((file.url, inTrash)) }
                case .failure(let error):
                    ok = false
                    outcome.failures.append((item.name, error.localizedDescription))
                }
                if !ok { break }
            }
            if ok { gone.append(item) }
        }

        // 4. Settings, caches and data of what was removed, unless the person chose to keep them.
        for item in gone {
            outcome.freed += item.coreFiles.reduce(0) { $0 + $1.size }
            guard !keepData else { continue }
            for file in item.dataFiles where FileInfo.exists(file.url) {
                switch trash(file.url) {
                case .success(let inTrash):
                    if let inTrash { outcome.trashed.append((file.url, inTrash)) }
                    outcome.freed += file.size
                case .failure(let error):
                    let path = (file.url.path as NSString).abbreviatingWithTildeInPath
                    outcome.failures.append((item.name, "Couldn't move \(path) to the Trash: \(error.localizedDescription)"))
                }
            }
        }
        outcome.removed = gone
        RemovedApps.remember(gone.filter { $0.kind == .app })
        return outcome
    }

    /// Moves to the Trash. Falls back to asking Finder, which can ask for an admin password
    /// (needed for apps installed by another user or by an installer). Finder doesn't report
    /// where the item went, so those can't be undone from here, only from the Trash.
    private func trash(_ url: URL) -> Result<URL?, Error> {
        do {
            var result: NSURL?
            try fm.trashItem(at: url, resultingItemURL: &result)
            return .success(result as URL?)
        } catch {
            let escaped = url.path.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            // Activating Finder first brings its password dialog to the front instead of behind Attic.
            let script = "tell application \"Finder\"\nactivate\ndelete (POSIX file \"\(escaped)\" as alias)\nend tell"
            let r = Shell.run("/usr/bin/osascript", ["-e", script])
            if r.ok && !FileInfo.exists(url) { return .success(nil) }
            return .failure(error)
        }
    }
}

/// Apps removed with Attic, so their leftovers can say so instead of "Check first".
enum RemovedApps {
    private static let key = "removedApps"

    static var keys: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
    }

    static func remember(_ items: [Item]) {
        guard !items.isEmpty else { return }
        var all = keys
        for item in items {
            if let id = item.bundleID?.lowercased() { all.insert(id) }
            all.insert(item.name.lowercased().replacingOccurrences(of: " ", with: ""))
        }
        UserDefaults.standard.set(Array(all), forKey: key)
    }

    /// Whether a Library folder or file key belongs to an app removed with Attic.
    static func owns(_ key: String) -> Bool {
        let k = key.lowercased()
        let compact = k.replacingOccurrences(of: " ", with: "")
        return keys.contains { r in
            r.count >= 3 && (compact == r || k == r || k.hasPrefix(r + ".") || k.hasPrefix(r + "-"))
        }
    }
}
