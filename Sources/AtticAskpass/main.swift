import AppKit

// A tiny password prompt for `sudo`. When Homebrew needs administrator rights (for example to
// remove a cask that installed a system package), sudo runs this program because Attic sets
// SUDO_ASKPASS, then reads the password from its output. The password is never stored.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    let alert = NSAlert()
    alert.messageText = "Administrator password needed"
    alert.informativeText = "Homebrew needs administrator rights to finish uninstalling. "
        + "Enter the password you use to log in to this Mac. It goes straight to macOS and isn't stored."
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    alert.accessoryView = field
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = field

    // This helper is a background process spawned by Attic, so macOS won't bring its window
    // forward on its own. Activate after the window exists and keep it above other apps.
    alert.window.level = .floating
    alert.window.center()
    alert.window.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)

    guard alert.runModal() == .alertFirstButtonReturn else { exit(1) }
    FileHandle.standardOutput.write(Data((field.stringValue + "\n").utf8))
    exit(0)
}
