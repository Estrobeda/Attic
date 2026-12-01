import SwiftUI

/// Right-hand panel: details and every file that belongs to the selected item.
struct InspectorView: View {
    let items: [Item]
    let threshold: Int
    let onRemove: ([Item]) -> Void
    let onReveal: (Item) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if items.count == 1, let item = items.first {
                    detail(item)
                } else if items.count > 1 {
                    multiple
                } else {
                    howItWorks
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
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

    // MARK: Nothing selected

    @ViewBuilder
    private var howItWorks: some View {
        Text("HOW IT WORKS").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
        VStack(alignment: .leading, spacing: 8) {
            Text("1. Sort by **size** or **last used**, or click **Unused** to see what you don't touch.")
            Text("2. Click a row to see every file that belongs to it, including settings and caches in your Library.")
            Text("3. Uninstall one item, or select several (⌘-click) and remove them together. Apps and folders go to the Trash, so you can undo.")
            Text("4. Open **Leftovers** to find folders from apps and tools you already removed.")
        }
        .font(.callout)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        NoteBox(text: "Last-used dates come from macOS's own app usage records for apps, and from zsh history and file access times for command-line tools.")
    }
}
