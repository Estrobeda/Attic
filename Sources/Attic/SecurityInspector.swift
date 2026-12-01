import Foundation
import Security
import SQLite3
import AppKit

/// What an app is allowed to do, read from its code signature, its Info.plist and macOS's
/// privacy database (TCC). Read-only.
struct SecurityReport {
    /// One switch in System Settings > Privacy & Security.
    struct Permission: Hashable {
        /// The category as System Settings names it, e.g. "Camera" or "Files & Folders".
        let category: String
        /// Extra detail within the category, e.g. "Downloads folder" or the app it automates.
        let detail: String?
        let allowed: Bool
        /// Anchor of the matching pane, for x-apple.systempreferences:com.apple.preference.security?<anchor>
        let pane: String

        var settingsURL: URL? {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?" + pane)
        }
    }

    var signedBy: String
    var isSigned: Bool
    var sandboxed: Bool
    var hardenedRuntime: Bool
    /// From entitlements: what a sandboxed app is allowed to reach.
    var allowed: [String]
    /// Entitlements that switch off some of macOS's protections.
    var weakened: [String]
    /// From Info.plist: what the app may ask you for.
    var canAskFor: [String]
    /// What you've allowed or denied in Privacy & Security. nil = Attic can't read it
    /// (needs Full Disk Access).
    var granted: [Permission]?
    /// Why `granted` is nil, for the details panel: what went wrong reading each database.
    var privacyProblem: String?
    /// Gatekeeper's verdict, e.g. "Notarized Developer ID". Filled in separately because it's slower.
    var gatekeeper: String?
}

enum SecurityInspector {
    static func report(for appURL: URL, bundleID: String?) -> SecurityReport {
        var report = SecurityReport(signedBy: "Not signed", isSigned: false, sandboxed: false, hardenedRuntime: false,
                                    allowed: [], weakened: [], canAskFor: [], granted: nil, gatekeeper: nil)

        // Code signature and entitlements
        var staticCode: SecStaticCode?
        if SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess, let code = staticCode {
            var infoCF: CFDictionary?
            let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
            if SecCodeCopySigningInformation(code, flags, &infoCF) == errSecSuccess,
               let info = infoCF as? [String: Any] {
                let codeFlags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
                let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate] ?? []
                let leaf = certificates.first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
                report.isSigned = info[kSecCodeInfoIdentifier as String] != nil
                report.hardenedRuntime = codeFlags & 0x10000 != 0   // kSecCodeSignatureRuntime
                report.signedBy = describeSigner(leaf: leaf, adhoc: codeFlags & 0x2 != 0,
                                                 team: info[kSecCodeInfoTeamIdentifier as String] as? String,
                                                 signed: report.isSigned)
                let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
                report.sandboxed = entitlements["com.apple.security.app-sandbox"] as? Bool ?? false
                for (key, label) in allowedEntitlements where isOn(entitlements[key]) {
                    report.allowed.append(label)
                }
                for (key, label) in weakeningEntitlements where isOn(entitlements[key]) {
                    report.weakened.append(label)
                }
            }
        }

        // Usage descriptions in Info.plist: what it may ask for
        if let info = Bundle(url: appURL)?.infoDictionary {
            var seen = Set<String>()
            for (key, label) in usageDescriptions where info[key] != nil && seen.insert(label).inserted {
                report.canAskFor.append(label)
            }
        }

        if let bundleID {
            let (granted, problem) = grantedPermissions(bundleID: bundleID)
            report.granted = granted
            report.privacyProblem = problem
        }
        return report
    }

    /// Gatekeeper's assessment, e.g. "Notarized Developer ID" or "Mac App Store". Takes a second or two.
    static func gatekeeper(for appURL: URL) -> String {
        let r = Shell.run("/usr/sbin/spctl", ["--assess", "--type", "execute", "-vv", appURL.path])
        let text = r.error + r.output
        if let line = text.split(separator: "\n").first(where: { $0.hasPrefix("source=") }) {
            let source = String(line.dropFirst("source=".count))
            return r.ok ? source : "Rejected (\(source))"
        }
        return r.ok ? "Accepted" : "Rejected"
    }

    private static func isOn(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let a = value as? [Any] { return !a.isEmpty }
        return value != nil
    }

    private static func describeSigner(leaf: String?, adhoc: Bool, team: String?, signed: Bool) -> String {
        guard signed else { return "Not signed" }
        guard let leaf else { return adhoc ? "Ad-hoc (no identified developer)" : "Signed" }
        if leaf.hasPrefix("Apple Mac OS Application Signing") { return "Mac App Store" }
        if leaf.hasPrefix("Software Signing") { return "Apple" }
        if leaf.hasPrefix("Developer ID Application: ") {
            return String(leaf.dropFirst("Developer ID Application: ".count)) + " (Developer ID)"
        }
        if let team { return "\(leaf) · team \(team)" }
        return leaf
    }

    // MARK: Privacy database

    /// Reads the user and system TCC databases. Both need Full Disk Access; without it this returns nil.
    private static func grantedPermissions(bundleID: String) -> ([SecurityReport.Permission]?, String?) {
        let paths = [
            FileInfo.home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path,
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        var result = Set<SecurityReport.Permission>()
        var readAny = false
        var problems: [String] = []
        for path in paths {
            let rows: [TCCRow]
            switch readTCC(path: path, client: bundleID) {
            case .success(let r): rows = r
            case .failure(let problem):
                problems.append("\((path as NSString).abbreviatingWithTildeInPath): \(problem.message)")
                continue
            }
            readAny = true
            for row in rows {
                let known = categories[row.service]
                var detail = known?.detail
                if row.service == "kTCCServiceAppleEvents", let target = row.target {
                    detail = appName(forBundleID: target) ?? target
                }
                result.insert(SecurityReport.Permission(
                    category: known?.category ?? row.service.replacingOccurrences(of: "kTCCService", with: ""),
                    detail: detail,
                    allowed: row.allowed,
                    pane: known?.pane ?? "Privacy"))
            }
        }
        guard readAny else { return (nil, problems.joined(separator: "\n")) }
        return (result.sorted { ($0.category, $0.detail ?? "") < ($1.category, $1.detail ?? "") }, nil)
    }

    private static func appName(forBundleID id: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    private struct TCCRow {
        let service: String
        let allowed: Bool
        let target: String?
    }

    struct TCCProblem: Error { let message: String }

    /// Tries a normal read-only open first (sees the latest changes, which sit in the
    /// write-ahead log), then "immutable" mode, which needs no access to the log files.
    private static func readTCC(path: String, client: String) -> Result<[TCCRow], TCCProblem> {
        guard FileManager.default.isReadableFile(atPath: path) else {
            return .failure(TCCProblem(message: "not readable (Attic doesn't have Full Disk Access yet)"))
        }
        let immutableURI = "file:" + path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)! + "?immutable=1"
        var problems: [String] = []
        for (name, flags) in [(path, SQLITE_OPEN_READONLY), (immutableURI, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)] {
            switch queryTCC(name, flags: flags, client: client) {
            case .success(let rows): return .success(rows)
            case .failure(let p): problems.append(p.message)
            }
        }
        return .failure(TCCProblem(message: problems.joined(separator: "; ")))
    }

    private static func queryTCC(_ name: String, flags: Int32, client: String) -> Result<[TCCRow], TCCProblem> {
        var db: OpaquePointer?
        guard sqlite3_open_v2(name, &db, flags, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open"
            sqlite3_close(db)
            return .failure(TCCProblem(message: "open failed: \(message)"))
        }
        defer { sqlite3_close(db) }
        // The newer query names the app an Automation permission controls. Fall back to the
        // basic one if this macOS has a different table layout.
        let queries = [
            "SELECT service, auth_value, indirect_object_identifier FROM access WHERE client = ?",
            "SELECT service, auth_value, NULL FROM access WHERE client = ?",
        ]
        var stmt: OpaquePointer?
        var lastError = ""
        for sql in queries {
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK { break }
            lastError = String(cString: sqlite3_errmsg(db))
            stmt = nil
        }
        guard let stmt else { return .failure(TCCProblem(message: "query failed: \(lastError)")) }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, client, -1, transient)
        var rows: [TCCRow] = []
        var step = sqlite3_step(stmt)
        while step == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) {
                let target = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
                // auth_value: 0 denied, 2 allowed, 3 limited
                rows.append(TCCRow(service: String(cString: c), allowed: sqlite3_column_int(stmt, 1) >= 2,
                                   target: target == "UNUSED" ? nil : target))
            }
            step = sqlite3_step(stmt)
        }
        if step != SQLITE_DONE {
            return .failure(TCCProblem(message: "read failed: \(String(cString: sqlite3_errmsg(db)))"))
        }
        return .success(rows)
    }

    // MARK: Labels

    static let allowedEntitlements: [(String, String)] = [
        ("com.apple.security.network.client", "Connect to the internet"),
        ("com.apple.security.network.server", "Accept incoming network connections"),
        ("com.apple.security.device.camera", "Camera"),
        ("com.apple.security.device.audio-input", "Microphone"),
        ("com.apple.security.device.microphone", "Microphone"),
        ("com.apple.security.device.usb", "USB devices"),
        ("com.apple.security.device.bluetooth", "Bluetooth"),
        ("com.apple.security.device.serial", "Serial ports"),
        ("com.apple.security.print", "Printing"),
        ("com.apple.security.personal-information.location", "Location"),
        ("com.apple.security.personal-information.addressbook", "Contacts"),
        ("com.apple.security.personal-information.calendars", "Calendars"),
        ("com.apple.security.personal-information.photos-library", "Photos library"),
        ("com.apple.security.files.user-selected.read-only", "Files you choose (read)"),
        ("com.apple.security.files.user-selected.read-write", "Files you choose (read and write)"),
        ("com.apple.security.files.downloads.read-write", "Downloads folder"),
        ("com.apple.security.assets.pictures.read-write", "Pictures folder"),
        ("com.apple.security.assets.music.read-write", "Music folder"),
        ("com.apple.security.assets.movies.read-write", "Movies folder"),
        ("com.apple.security.automation.apple-events", "Control other apps (Apple Events)"),
        ("com.apple.security.temporary-exception.files.absolute-path.read-write", "Extra folders outside its sandbox"),
        ("com.apple.security.temporary-exception.files.home-relative-path.read-write", "Extra folders in your home"),
        ("com.apple.developer.endpoint-security.client", "Monitor system activity (Endpoint Security)"),
        ("com.apple.developer.networking.networkextension", "Network extension (VPN, filter or proxy)"),
        ("com.apple.developer.system-extension.install", "Install system extensions"),
    ]

    static let weakeningEntitlements: [(String, String)] = [
        ("com.apple.security.cs.allow-jit", "Can generate code while running (JIT)"),
        ("com.apple.security.cs.allow-unsigned-executable-memory", "Can run unsigned code in memory"),
        ("com.apple.security.cs.disable-library-validation", "Can load plug-ins signed by others"),
        ("com.apple.security.cs.allow-dyld-environment-variables", "Can be injected with libraries via environment"),
        ("com.apple.security.cs.disable-executable-page-protection", "Executable memory protection is off"),
        ("com.apple.security.get-task-allow", "Other programs can attach a debugger"),
    ]

    static let usageDescriptions: [(String, String)] = [
        ("NSCameraUsageDescription", "Camera"),
        ("NSMicrophoneUsageDescription", "Microphone"),
        ("NSLocationUsageDescription", "Location"),
        ("NSLocationWhenInUseUsageDescription", "Location"),
        ("NSLocationAlwaysAndWhenInUseUsageDescription", "Location"),
        ("NSContactsUsageDescription", "Contacts"),
        ("NSCalendarsUsageDescription", "Calendars"),
        ("NSCalendarsFullAccessUsageDescription", "Calendars"),
        ("NSRemindersUsageDescription", "Reminders"),
        ("NSRemindersFullAccessUsageDescription", "Reminders"),
        ("NSPhotoLibraryUsageDescription", "Photos"),
        ("NSBluetoothAlwaysUsageDescription", "Bluetooth"),
        ("NSAppleEventsUsageDescription", "Control other apps"),
        ("NSDesktopFolderUsageDescription", "Desktop folder"),
        ("NSDocumentsFolderUsageDescription", "Documents folder"),
        ("NSDownloadsFolderUsageDescription", "Downloads folder"),
        ("NSRemovableVolumesUsageDescription", "Removable drives"),
        ("NSNetworkVolumesUsageDescription", "Network drives"),
        ("NSLocalNetworkUsageDescription", "Devices on your local network"),
        ("NSSpeechRecognitionUsageDescription", "Speech recognition"),
        ("NSSystemAdministrationUsageDescription", "Administrator actions"),
        ("NSHomeKitUsageDescription", "Home"),
        ("NSMotionUsageDescription", "Motion sensors"),
    ]

    /// TCC service → how System Settings > Privacy & Security shows it.
    static let categories: [String: (category: String, detail: String?, pane: String)] = [
        "kTCCServiceCamera": ("Camera", nil, "Privacy_Camera"),
        "kTCCServiceMicrophone": ("Microphone", nil, "Privacy_Microphone"),
        "kTCCServiceScreenCapture": ("Screen & System Audio Recording", nil, "Privacy_ScreenCapture"),
        "kTCCServiceAudioCapture": ("Screen & System Audio Recording", "System audio", "Privacy_ScreenCapture"),
        "kTCCServiceAccessibility": ("Accessibility", nil, "Privacy_Accessibility"),
        "kTCCServiceSystemPolicyAllFiles": ("Full Disk Access", nil, "Privacy_AllFiles"),
        "kTCCServiceListenEvent": ("Input Monitoring", nil, "Privacy_ListenEvent"),
        "kTCCServicePostEvent": ("Accessibility", "Send keystrokes", "Privacy_Accessibility"),
        "kTCCServiceAppleEvents": ("Automation", nil, "Privacy_Automation"),
        "kTCCServiceSystemPolicyDesktopFolder": ("Files & Folders", "Desktop folder", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyDocumentsFolder": ("Files & Folders", "Documents folder", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyDownloadsFolder": ("Files & Folders", "Downloads folder", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyRemovableVolumes": ("Files & Folders", "Removable volumes", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyNetworkVolumes": ("Files & Folders", "Network volumes", "Privacy_FilesAndFolders"),
        "kTCCServiceFileProviderDomain": ("Files & Folders", "File provider", "Privacy_FilesAndFolders"),
        "kTCCServiceSystemPolicyAppBundles": ("App Management", nil, "Privacy_AppBundles"),
        "kTCCServiceSystemPolicyAppData": ("App Management", "Other apps' data", "Privacy_AppBundles"),
        "kTCCServiceDeveloperTool": ("Developer Tools", nil, "Privacy_DevTools"),
        "kTCCServicePhotos": ("Photos", nil, "Privacy_Photos"),
        "kTCCServiceAddressBook": ("Contacts", nil, "Privacy_Contacts"),
        "kTCCServiceCalendar": ("Calendars", nil, "Privacy_Calendars"),
        "kTCCServiceReminders": ("Reminders", nil, "Privacy_Reminders"),
        "kTCCServiceBluetoothAlways": ("Bluetooth", nil, "Privacy_Bluetooth"),
        "kTCCServiceSpeechRecognition": ("Speech Recognition", nil, "Privacy_SpeechRecognition"),
        "kTCCServiceMediaLibrary": ("Media & Apple Music", nil, "Privacy_Media"),
        "kTCCServiceWillow": ("Home", nil, "Privacy_HomeKit"),
        "kTCCServiceFocusStatus": ("Focus", nil, "Privacy_Focus"),
        "kTCCServiceMotion": ("Motion & Fitness", nil, "Privacy_Motion"),
        "kTCCServiceRemoteDesktop": ("Remote Desktop", nil, "Privacy_RemoteDesktop"),
    ]
}
