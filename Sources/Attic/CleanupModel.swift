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

@MainActor
final class CleanupModel: ObservableObject {
    @Published var items: [Item] = []
    @Published var isScanning = false
    @Published var scanStatus = ""
    @Published var lastScan: Date?
    @Published var toast: Toast?

    private var lastOutcome: RemovalOutcome?

    // MARK: Scan

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        scanStatus = "Starting…"
        Task {
            let found = await Task.detached(priority: .userInitiated) { () -> [Item] in
                SoftwareScanner().scanAll { message in
                    Task { @MainActor [weak self] in self?.scanStatus = message }
                }
            }.value
            items = found
            isScanning = false
            scanStatus = ""
            lastScan = Date()
        }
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
                // Check the disk rather than trusting the exit code: some packages may have gone and some not.
                if item.coreFiles.allSatisfy({ !FileInfo.exists($0.url) }) {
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
                if case .success(let inTrash) = trash(file.url) {
                    if let inTrash { outcome.trashed.append((file.url, inTrash)) }
                    outcome.freed += file.size
                }
            }
        }
        outcome.removed = gone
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
            let script = "tell application \"Finder\" to delete (POSIX file \"\(escaped)\" as alias)"
            let r = Shell.run("/usr/bin/osascript", ["-e", script])
            if r.ok && !FileInfo.exists(url) { return .success(nil) }
            return .failure(error)
        }
    }
}
