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
                // Checkbox per row. The "select all" box for the header is drawn over the table below.
                TableColumn("") { item in
                    // A ticked row is also a highlighted (blue) row, so its box is drawn in white.
                    CheckBox(state: selection.contains(item.id) ? .on : .off, onHighlight: true) {
                        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
                    }
                    .help(selection.contains(item.id) ? "Deselect" : "Select")
                }
                .width(min: Self.checkColumnWidth, ideal: Self.checkColumnWidth, max: Self.checkColumnWidth)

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
            // Header checkbox: selects or clears every row the list shows.
            .overlay(alignment: .topLeading) {
                let visible = Set(items.map(\.id))
                let chosen = visible.intersection(selection).count
                CheckBox(state: chosen == 0 ? .off : chosen == visible.count ? .on : .mixed) {
                    selection = chosen == visible.count ? [] : visible
                }
                .help(chosen == visible.count ? "Deselect all" : "Select all \(visible.count)")
                .accessibilityLabel(chosen == visible.count ? "Deselect all" : "Select all")
                .padding(.leading, Self.headerCheckLeading)
                .frame(height: Self.headerHeight)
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

extension ItemTable {
    static let checkColumnWidth: CGFloat = 22
    /// Where the first column's content starts and how tall the header is, on macOS's inset table style.
    static let headerCheckLeading: CGFloat = 16
    static let headerHeight: CGFloat = 28
}

/// Square checkbox drawn like the system one, with an "all / some / none" state for the header.
struct CheckBox: View {
    enum State { case off, on, mixed }
    let state: State
    /// Drawn on a selected (accent-coloured) row: use white so the tick stays visible.
    var onHighlight = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: state == .on ? "checkmark.square.fill" : state == .mixed ? "minus.square.fill" : "square")
                .font(.system(size: 14))
                .foregroundStyle(state == .off ? Color.secondary : onHighlight ? Color.white : Color.accentColor)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
