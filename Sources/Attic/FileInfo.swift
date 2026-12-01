import Foundation
import CoreServices

/// Small helpers for disk size, dates and folders. All read-only.
enum FileInfo {
    static let fm = FileManager.default
    static let home = URL(fileURLWithPath: NSHomeDirectory())

    private static let sizeKeys: Set<URLResourceKey> = [
        .isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey,
        .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
    ]

    /// Space used on disk by a file or folder, including everything inside app bundles.
    /// A symlink counts as nothing (what it points to is counted where it lives).
    static func diskSize(_ url: URL) -> Int64 {
        guard let v = try? url.resourceValues(forKeys: sizeKeys) else { return 0 }
        if v.isSymbolicLink == true { return 0 }
        if v.isDirectory != true {
            return Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
        }
        var total: Int64 = 0
        let e = fm.enumerator(at: url, includingPropertiesForKeys: Array(sizeKeys), options: [],
                              errorHandler: { _, _ in true })
        while let f = e?.nextObject() as? URL {
            guard let fv = try? f.resourceValues(forKeys: sizeKeys), fv.isRegularFile == true else { continue }
            total += Int64(fv.totalFileAllocatedSize ?? fv.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// "Last opened" date that macOS keeps for apps.
    static func spotlightLastUsed(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    /// When a file was last read. For a program that is roughly when it last ran. Follows symlinks.
    static func accessDate(_ path: String) -> Date? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(info.st_atimespec.tv_sec))
    }

    static func modifiedDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    static func latest(_ dates: [Date?]) -> Date? {
        dates.compactMap { $0 }.max()
    }

    static func children(_ url: URL) -> [URL] {
        (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                     options: [])) ?? []
    }

    static func exists(_ url: URL) -> Bool {
        // lstat-style check, so a broken symlink still counts as existing.
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey])) != nil || fm.fileExists(atPath: url.path)
    }

    static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    static func readJSON(_ url: URL) -> Any? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    struct VolumeInfo {
        let total: Int64
        let available: Int64
    }

    static func startupVolume() -> VolumeInfo? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity
        else { return nil }
        return VolumeInfo(total: Int64(total), available: v.volumeAvailableCapacityForImportantUsage ?? 0)
    }
}

/// When each command was last typed in the shell, from ~/.zsh_history.
/// zsh only stores times when EXTENDED_HISTORY is on (Oh My Zsh turns it on); otherwise this is empty.
struct ShellHistory {
    private(set) var lastRun: [String: Date] = [:]

    init() {
        let url = FileInfo.home.appendingPathComponent(".zsh_history")
        guard let data = try? Data(contentsOf: url) else { return }
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n") {
            // Format: ": 1700000000:0;git status"
            guard line.hasPrefix(": "), let semi = line.firstIndex(of: ";") else { continue }
            let header = line[line.index(line.startIndex, offsetBy: 2)..<semi]
            guard let stamp = header.split(separator: ":").first, let seconds = TimeInterval(stamp) else { continue }
            let date = Date(timeIntervalSince1970: seconds)
            let command = line[line.index(after: semi)...]
            for part in command.split(whereSeparator: { "|;&(".contains($0) }) {
                var words = part.split(separator: " ").map(String.init)
                while let first = words.first, ["sudo", "time", "env", "exec", "nohup", "command"].contains(first)
                    || first.contains("=") {
                    words.removeFirst()
                }
                guard let first = words.first else { continue }
                let name = (first as NSString).lastPathComponent
                if let old = lastRun[name], old >= date { continue }
                lastRun[name] = date
            }
        }
    }

    func lastRun(of commands: [String]) -> Date? {
        FileInfo.latest(commands.map { lastRun[$0] })
    }
}

/// Runs command line tools. A Mac app started from Finder has a very short PATH,
/// so the usual install locations are added.
enum Shell {
    static let searchPath: [String] = [
        "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin",
        NSHomeDirectory() + "/.cargo/bin", NSHomeDirectory() + "/.local/bin",
        NSHomeDirectory() + "/.volta/bin", NSHomeDirectory() + "/.bun/bin",
        "/usr/bin", "/bin", "/usr/sbin", "/sbin",
    ]

    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (searchPath + [env["PATH"] ?? ""]).joined(separator: ":")
        env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        env["HOMEBREW_NO_ENV_HINTS"] = "1"
        env["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        env["NONINTERACTIVE"] = "1"
        // With no terminal, sudo asks for the password through this helper (a dialog) instead of failing.
        if let askpass = Bundle.main.path(forAuxiliaryExecutable: "attic-askpass") {
            env["SUDO_ASKPASS"] = askpass
        }
        return env
    }

    static func which(_ name: String) -> String? {
        for dir in searchPath {
            let p = dir + "/" + name
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    struct Result {
        let status: Int32
        let output: String
        let error: String
        var ok: Bool { status == 0 }
    }

    static func run(_ executable: String, _ arguments: [String]) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.environment = environment
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch {
            return Result(status: -1, output: "", error: error.localizedDescription)
        }
        // Read both pipes at once so a chatty tool can't stall on a full pipe.
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        return Result(status: p.terminationStatus,
                      output: String(decoding: outData, as: UTF8.self),
                      error: String(decoding: errData, as: UTF8.self))
    }
}
