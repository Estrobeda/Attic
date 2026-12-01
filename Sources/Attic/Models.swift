import Foundation
import SwiftUI

enum ItemKind: Hashable {
    case app, cli, leftover
}

/// The three lists in the sidebar.
enum LibrarySection: String, CaseIterable, Identifiable, Hashable {
    case apps, cli, leftovers
    var id: String { rawValue }

    var title: String {
        switch self {
        case .apps: return "Applications"
        case .cli: return "Command-line tools"
        case .leftovers: return "Leftovers"
        }
    }

    var symbol: String {
        switch self {
        case .apps: return "square.grid.2x2"
        case .cli: return "terminal"
        case .leftovers: return "folder.badge.minus"
        }
    }

    var kind: ItemKind {
        switch self {
        case .apps: return .app
        case .cli: return .cli
        case .leftovers: return .leftover
        }
    }
}

/// One file or folder that belongs to an item.
struct ItemFile: Hashable, Identifiable {
    var id: String { url.path }
    let label: String
    let url: URL
    var size: Int64
    /// The app or tool itself. Everything else is settings, caches and data.
    let isCore: Bool

    var displayPath: String { (url.path as NSString).abbreviatingWithTildeInPath }
}

/// A package manager's own uninstall command, e.g. `brew uninstall wget`.
struct UninstallCommand: Hashable {
    let executable: String
    let arguments: [String]
    let name: String

    var tool: String { URL(fileURLWithPath: executable).lastPathComponent }
    var display: String { ([tool] + arguments + [name]).joined(separator: " ") }
    /// Items with the same key are removed with one command, e.g. `brew uninstall a b c`,
    /// so a tool and the things that need it can go together.
    var groupKey: String { ([executable] + arguments).joined(separator: " ") }
}

enum LeftoverConfidence: String, CaseIterable {
    case safe = "Safe to remove"
    case ownerRemoved = "Owner removed"
    case checkFirst = "Check first"

    var color: Color {
        switch self {
        case .safe: return .green
        case .ownerRemoved: return .orange
        case .checkFirst: return .red
        }
    }
}

enum UsageStatus: String {
    /// Open right now.
    case running = "In use"
    /// Opened within the last 30 days.
    case recent = "Recently used"
    case rare = "Rarely used"
    case unused = "Unused"
    case never = "Never used"
    /// Another installed package depends on it, so it isn't offered for removal on its own.
    case dependency = "Needed by others"

    var color: Color {
        switch self {
        case .running: return .green
        case .recent: return .blue
        case .rare: return .orange
        case .unused: return .red
        case .never: return .purple
        case .dependency: return .gray
        }
    }
}

struct Item: Identifiable, Hashable {
    let id: String
    var kind: ItemKind
    var name: String
    /// Apps: "App Store", "Homebrew cask", "Direct download". Tools: "brew", "npm", …
    /// Leftovers: what kind of folder it is, e.g. "Caches".
    var source: String
    var version: String = ""
    var bundleID: String?
    /// One line under the name: a description, or for leftovers why it's listed.
    var summary: String = ""
    var files: [ItemFile]
    var lastUsed: Date?
    /// Where the date comes from.
    var lastUsedNote: String = ""
    /// nil means "move the core files to the Trash".
    var command: UninstallCommand?
    /// Other installed things that need this one.
    var neededBy: [String] = []
    /// Non-nil means it can't be removed here.
    var protectedReason: String?
    /// Shown before removing, e.g. "may hold local databases".
    var warning: String?
    // Leftovers only
    var confidence: LeftoverConfidence?
    var owner: String = ""
    /// False until the background pass has measured the files on disk.
    var sizeKnown = false

    var coreFiles: [ItemFile] { files.filter(\.isCore) }
    var dataFiles: [ItemFile] { files.filter { !$0.isCore } }
    var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }
    var mainURL: URL? { coreFiles.first?.url ?? files.first?.url }
    var canRemove: Bool { protectedReason == nil }
    var lastUsedSort: Date { lastUsed ?? .distantPast }

    var daysSinceUse: Int? {
        guard let lastUsed else { return nil }
        return max(0, Int(Date().timeIntervalSince(lastUsed) / 86_400))
    }

    func status(threshold: Int, isRunning: Bool = false) -> UsageStatus? {
        if kind == .leftover { return nil }
        if isRunning { return .running }
        if !neededBy.isEmpty { return .dependency }
        guard let days = daysSinceUse else { return .never }
        if days >= threshold { return .unused }
        if days >= 30 { return .rare }
        return .recent
    }

    /// Worth looking at: unused, never used, or any leftover.
    func isCandidate(threshold: Int) -> Bool {
        if kind == .leftover { return true }
        let s = status(threshold: threshold)
        return s == .unused || s == .never
    }

    func sizeRemoved(keepData: Bool) -> Int64 {
        files.filter { $0.isCore || !keepData }.reduce(0) { $0 + $1.size }
    }
}

enum Format {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func ago(_ date: Date?, kind: ItemKind) -> String {
        guard let date else { return kind == .app ? "Never opened" : "No recorded use" }
        let days = Int(Date().timeIntervalSince(date) / 86_400)
        switch days {
        case ..<1: return "Today"
        case 1: return "Yesterday"
        case 2..<14: return "\(days) days ago"
        case 14..<60: return "\(Int((Double(days) / 7).rounded())) weeks ago"
        case 60..<365: return "\(Int((Double(days) / 30).rounded())) months ago"
        default:
            let years = Double(days) / 365
            return years < 1.5 ? "1 year ago" : "\(Int(years.rounded())) years ago"
        }
    }

    /// 90 → "3 months", 365 → "1 year".
    static func period(_ days: Int) -> String {
        days >= 365 ? "1 year" : "\(days / 30) months"
    }

    static func date(_ date: Date?) -> String {
        guard let date else { return "–" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
