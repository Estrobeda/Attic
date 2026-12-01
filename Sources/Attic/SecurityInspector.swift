import Foundation
import Security
import SQLite3

/// What an app is allowed to do, read from its code signature, its Info.plist and macOS's
/// privacy database (TCC). Read-only.
struct SecurityReport {
    struct Permission: Hashable {
        let name: String
        let allowed: Bool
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

        if let bundleID { report.granted = grantedPermissions(bundleID: bundleID) }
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
    private static func grantedPermissions(bundleID: String) -> [SecurityReport.Permission]? {
        let paths = [
            FileInfo.home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db").path,
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
        var result: [String: Bool] = [:]
        var readAny = false
        for path in paths {
            guard let rows = readTCC(path: path, client: bundleID) else { continue }
            readAny = true
            for (service, allowed) in rows {
                let name = serviceNames[service] ?? service.replacingOccurrences(of: "kTCCService", with: "")
                result[name] = (result[name] ?? false) || allowed
            }
        }
        guard readAny else { return nil }
        return result.map { SecurityReport.Permission(name: $0.key, allowed: $0.value) }
            .sorted { $0.name < $1.name }
    }

    private static func readTCC(path: String, client: String) -> [(String, Bool)]? {
        guard FileManager.default.isReadableFile(atPath: path) else { return nil }
        var db: OpaquePointer?
        // immutable=1: open strictly read-only, never touching the database's journal files.
        let uri = "file:" + path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)! + "?immutable=1"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT service, auth_value FROM access WHERE client = ?", -1, &stmt, nil)
                == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, client, -1, transient)
        var rows: [(String, Bool)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let c = sqlite3_column_text(stmt, 0) else { continue }
            // auth_value: 0 denied, 2 allowed, 3 limited
            rows.append((String(cString: c), sqlite3_column_int(stmt, 1) >= 2))
        }
        return rows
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

    static let serviceNames: [String: String] = [
        "kTCCServiceCamera": "Camera",
        "kTCCServiceMicrophone": "Microphone",
        "kTCCServiceScreenCapture": "Screen recording",
        "kTCCServiceAccessibility": "Accessibility (control your Mac)",
        "kTCCServiceSystemPolicyAllFiles": "Full Disk Access",
        "kTCCServiceListenEvent": "Input monitoring",
        "kTCCServicePostEvent": "Send keystrokes",
        "kTCCServiceAppleEvents": "Automation",
        "kTCCServiceSystemPolicyDesktopFolder": "Desktop folder",
        "kTCCServiceSystemPolicyDocumentsFolder": "Documents folder",
        "kTCCServiceSystemPolicyDownloadsFolder": "Downloads folder",
        "kTCCServiceSystemPolicyRemovableVolumes": "Removable drives",
        "kTCCServiceSystemPolicyNetworkVolumes": "Network drives",
        "kTCCServiceSystemPolicyAppBundles": "App management",
        "kTCCServiceSystemPolicyAppData": "Other apps' data",
        "kTCCServicePhotos": "Photos",
        "kTCCServiceAddressBook": "Contacts",
        "kTCCServiceCalendar": "Calendars",
        "kTCCServiceReminders": "Reminders",
        "kTCCServiceBluetoothAlways": "Bluetooth",
        "kTCCServiceSpeechRecognition": "Speech recognition",
        "kTCCServiceMediaLibrary": "Media library",
        "kTCCServiceDeveloperTool": "Developer tool",
        "kTCCServiceFileProviderDomain": "File provider",
        "kTCCServiceLocation": "Location",
    ]
}
