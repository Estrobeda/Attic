import SwiftUI
import AppKit

/// Right-hand panel: details and every file that belongs to the selected item.
struct InspectorView: View {
    let items: [Item]
    let threshold: Int
    let onRemove: ([Item]) -> Void
    let onReveal: (Item) -> Void
    let onClose: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.primary.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Close (Esc)")
                    .accessibilityLabel("Close details")
                }
                if items.count == 1, let item = items.first {
                    detail(item)
                    if let url = item.mainURL, url.pathExtension == "app" {
                        SecuritySection(appURL: url, bundleID: item.bundleID)
                            .id(item.id)
                    }
                } else if items.count > 1 {
                    multiple
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultScrollAnchor(.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: One item

    @ViewBuilder
    private func detail(_ item: Item) -> some View {
        HStack(spacing: 12) {
            ItemIcon(item: item, size: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                HStack(spacing: 6) {
                    Text("\(Format.bytes(item.totalSize)) total").foregroundColor(.secondary).monospacedDigit()
                    StatusChip(item: item, threshold: threshold)
                }
                .font(.caption)
            }
        }

        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            ForEach(facts(item)) { fact in
                GridRow {
                    Text(fact.label).foregroundColor(.secondary)
                    Text(fact.value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.callout)

        ForEach(warnings(item), id: \.self) { WarningBox(text: $0) }

        VStack(alignment: .leading, spacing: 10) {
            Text("WHERE IT TAKES SPACE").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
            let total = Double(max(item.totalSize, 1))
            ForEach(item.files) { file in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(file.label)
                        Spacer()
                        Text(Format.bytes(file.size)).monospacedDigit()
                    }
                    .font(.callout)
                    SizeBar(fraction: Double(file.size) / total, width: 250, height: 4)
                    Text(file.displayPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        NoteBox(text: item.lastUsedNote)

        HStack {
            Button(item.kind == .leftover ? "Move to Trash…" : "Uninstall…", role: .destructive) { onRemove([item]) }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!item.canRemove)
            Button("Show in Finder") { onReveal(item) }
        }
    }

    private struct Fact: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    private func facts(_ item: Item) -> [Fact] {
        var rows: [Fact] = []
        switch item.kind {
        case .app:
            rows.append(Fact(label: "Source", value: item.source))
            if !item.version.isEmpty { rows.append(Fact(label: "Version", value: item.version)) }
            rows.append(Fact(label: "Last opened", value: lastUsedText(item)))
            if let id = item.bundleID { rows.append(Fact(label: "Bundle ID", value: id)) }
        case .cli:
            rows.append(Fact(label: "Installed with", value: item.source))
            if !item.version.isEmpty { rows.append(Fact(label: "Version", value: item.version)) }
            rows.append(Fact(label: "Last run", value: lastUsedText(item)))
            rows.append(Fact(label: "Needed by", value: item.neededBy.isEmpty ? "Nothing else" : item.neededBy.joined(separator: ", ")))
            if !item.summary.isEmpty { rows.append(Fact(label: "About", value: item.summary)) }
            if let c = item.command { rows.append(Fact(label: "Removed with", value: c.display)) }
        case .leftover:
            rows.append(Fact(label: "Belonged to", value: item.owner))
            rows.append(Fact(label: "Kind", value: item.source))
            rows.append(Fact(label: "Last modified", value: lastUsedText(item)))
            rows.append(Fact(label: "Why listed", value: item.summary))
        }
        return rows
    }

    private func lastUsedText(_ item: Item) -> String {
        let ago = Format.ago(item.lastUsed, kind: item.kind)
        return item.lastUsed == nil ? ago : ago + " · " + Format.date(item.lastUsed)
    }

    private func warnings(_ item: Item) -> [String] {
        var list: [String] = []
        if let reason = item.protectedReason { list.append(reason) }
        if !CleanupModel.runningApps(in: [item]).isEmpty {
            list.append("\(item.name) is open right now. It will be quit before it's removed.")
        }
        if !item.neededBy.isEmpty {
            list.append("\(item.neededBy.joined(separator: ", ")) needs this. Remove those too, or they'll stop working.")
        }
        if let w = item.warning { list.append(w) }
        if item.confidence == .checkFirst { list.append("The match isn't certain. Look inside before removing.") }
        return list
    }

    // MARK: Several items

    @ViewBuilder
    private var multiple: some View {
        Text("\(items.count) items selected").font(.title3.weight(.semibold))
        Text("\(Format.bytes(items.reduce(0) { $0 + $1.totalSize })) in total, including settings, caches and data.")
            .foregroundColor(.secondary)
        ForEach(items.prefix(12)) { item in
            HStack {
                ItemIcon(item: item, size: 18)
                Text(item.name).lineLimit(1)
                Spacer()
                Text(Format.bytes(item.totalSize)).foregroundColor(.secondary).monospacedDigit()
            }
            .font(.callout)
        }
        if items.count > 12 { Text("and \(items.count - 12) more").foregroundColor(.secondary) }
        Button("Uninstall…", role: .destructive) { onRemove(items) }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!items.contains(where: \.canRemove))
    }
}

/// "What it's allowed to do": signature, sandbox, entitlements and granted permissions.
struct SecuritySection: View {
    let appURL: URL
    let bundleID: String?

    @State private var report: SecurityReport?

    @State private var showSignature = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PRIVACY & SECURITY").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
            if let r = report {
                privacyList(r)

                if !r.canAskFor.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Can ask you for").font(.caption.weight(.medium)).foregroundColor(.secondary)
                        Text(r.canAskFor.joined(separator: ", "))
                            .font(.caption).foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                DisclosureGroup("Code signature and sandbox", isExpanded: $showSignature) {
                    VStack(alignment: .leading, spacing: 10) {
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                            row("Signed by", r.signedBy, ok: r.isSigned)
                            row("Gatekeeper", r.gatekeeper ?? "Checking…", ok: r.gatekeeper.map { !$0.hasPrefix("Rejected") })
                            row("Sandbox", r.sandboxed ? "Yes" : "No", ok: r.sandboxed)
                            row("Hardened runtime", r.hardenedRuntime ? "On" : "Off", ok: r.hardenedRuntime)
                        }
                        if !r.weakened.isEmpty {
                            group("Protections switched off", r.weakened.map { ($0, Color.orange, "exclamationmark.triangle.fill") })
                        }
                        if r.sandboxed {
                            group("Allowed by its sandbox", r.allowed.isEmpty
                                  ? [("Nothing beyond its own container", Color.secondary, "circle")]
                                  : r.allowed.map { ($0, Color.secondary, "checkmark") })
                        }
                    }
                    .font(.callout)
                    .padding(.top, 6)
                }
                .font(.callout)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            let url = appURL, id = bundleID
            var r = await Task.detached { SecurityInspector.report(for: url, bundleID: id) }.value
            report = r
            r.gatekeeper = await Task.detached { SecurityInspector.gatekeeper(for: url) }.value
            report = r
        }
    }

    @ViewBuilder
    private func privacyList(_ r: SecurityReport) -> some View {
        if let granted = r.granted {
            if granted.isEmpty {
                Text("Not listed in any Privacy & Security category.")
                    .font(.callout).foregroundColor(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(granted.enumerated()), id: \.element) { i, p in
                        if i > 0 { Divider() }
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.category)
                                if let d = p.detail {
                                    Text(d).font(.caption).foregroundColor(.secondary)
                                }
                            }
                            Spacer(minLength: 4)
                            Text(p.allowed ? "On" : "Off")
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Capsule().fill(p.allowed ? Color.green.opacity(0.18) : Color.secondary.opacity(0.15)))
                                .foregroundColor(p.allowed ? .green : .secondary)
                            Button {
                                if let url = p.settingsURL { NSWorkspace.shared.open(url) }
                            } label: {
                                Image(systemName: "arrow.up.forward.square")
                            }
                            .buttonStyle(.borderless)
                            .help("Open \(p.category) in System Settings")
                            .accessibilityLabel("Open \(p.category) in System Settings")
                        }
                        .font(.callout)
                        .padding(.vertical, 6)
                    }
                }
                .padding(.horizontal, 10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.04)))
            }
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("To show this app's Privacy & Security settings, Attic needs Full Disk Access (macOS keeps that list private).")
                    .font(.caption).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open Full Disk Access settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private func row(_ label: String, _ value: String, ok: Bool?) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(label).foregroundColor(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if let ok {
                    Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .foregroundColor(ok ? .green : .orange)
                        .font(.caption)
                }
                Text(value).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func group(_ title: String, _ lines: [(String, Color, String)]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout.weight(.medium))
            ForEach(lines.indices, id: \.self) { i in
                Label {
                    Text(lines[i].0).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: lines[i].2).foregroundColor(lines[i].1)
                }
                .font(.callout)
            }
        }
    }
}
