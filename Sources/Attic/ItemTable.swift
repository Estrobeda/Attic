import SwiftUI

struct ItemTable: View {
    @EnvironmentObject private var model: CleanupModel
    let items: [Item]
    let section: LibrarySection
    let threshold: Int
    @Binding var selection: Set<Item.ID>
    @Binding var sortOrder: [KeyPathComparator<Item>]
    let onRemove: ([Item]) -> Void
    let onReveal: (Set<Item.ID>) -> Void

    var body: some View {
        let maxSize = Double(max(1, items.map(\.totalSize).max() ?? 1))
        let nameTitle: String = section == .leftovers ? "Folder" : "Name"
        let dateTitle: String = section == .leftovers ? "Last modified" : "Last used"
        if items.isEmpty {
            Text(model.isScanning ? "Scanning…" : "Nothing matches. Try another filter.")
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Table(items, selection: $selection, sortOrder: $sortOrder) {
                TableColumn(nameTitle, value: \.name) { item in
                    NameCell(item: item)
                }
                .width(min: 240, ideal: 360)

                TableColumn(dateTitle, value: \.lastUsedSort) { item in
                    Text(Format.ago(item.lastUsed, kind: item.kind))
                        .monospacedDigit()
                        .help(Format.date(item.lastUsed))
                }
                .width(min: 100, ideal: 120)

                TableColumn("Size", value: \.totalSize) { item in
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        SizeBar(fraction: Double(item.totalSize) / maxSize)
                        Text(item.sizeKnown ? Format.bytes(item.totalSize) : "…")
                            .monospacedDigit()
                            .frame(minWidth: 64, alignment: .trailing)
                    }
                }
                .width(min: 140, ideal: 160)

                TableColumn("Status") { item in
                    StatusChip(item: item, threshold: threshold, isRunning: model.isRunning(item))
                }
                .width(min: 100, ideal: 120)
            }
            .contextMenu(forSelectionType: Item.ID.self) { ids in
                let chosen = items.filter { ids.contains($0.id) }
                Button("Show in Finder") { onReveal(ids) }
                Divider()
                Button(section == .leftovers ? "Move to Trash…" : "Uninstall…") { onRemove(chosen) }
                    .disabled(!chosen.contains(where: \.canRemove))
            } primaryAction: { ids in
                onReveal(ids)
            }
        }
    }
}

struct NameCell: View {
    let item: Item

    var body: some View {
        HStack(spacing: 10) {
            ItemIcon(item: item, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(item.kind == .leftover ? .system(.body, design: .monospaced) : .body)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let reason = item.protectedReason {
                        Image(systemName: "lock.fill")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .help(reason)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        if item.kind == .leftover, let url = item.mainURL { return abbreviate(url) }
        return item.name
    }

    private var subtitle: String {
        switch item.kind {
        case .app:
            return [item.source, item.version].filter { !$0.isEmpty }.joined(separator: " · ")
        case .cli:
            var parts = [item.source, item.version].filter { !$0.isEmpty }
            if !item.neededBy.isEmpty { parts.append("needed by " + item.neededBy.joined(separator: ", ")) }
            else if !item.summary.isEmpty { parts.append(item.summary) }
            return parts.joined(separator: " · ")
        case .leftover:
            return item.source + " · " + item.summary
        }
    }

    private func abbreviate(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}
