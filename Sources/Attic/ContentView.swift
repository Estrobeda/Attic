import SwiftUI

enum UsageFilter: String, CaseIterable, Identifiable {
    case all = "All", unused = "Unused", never = "Never opened"
    var id: String { rawValue }

    var dotColor: Color {
        switch self {
        case .all: return .gray
        case .unused: return .red
        case .never: return .purple
        }
    }
}

enum LeftoverFilter: String, CaseIterable, Identifiable {
    case all = "All", safe = "Safe to remove", ownerRemoved = "Owner removed", checkFirst = "Check first"
    var id: String { rawValue }

    var confidence: LeftoverConfidence? {
        switch self {
        case .all: return nil
        case .safe: return .safe
        case .ownerRemoved: return .ownerRemoved
        case .checkFirst: return .checkFirst
        }
    }

    var dotColor: Color { confidence?.color ?? .gray }
}

/// Layout: sidebar (lists and filters) | table. The details panel slides in only while something is selected.
struct ContentView: View {
    @EnvironmentObject private var model: CleanupModel

    @State private var section: LibrarySection = .apps
    @State private var usageFilter: UsageFilter = .all
    @State private var leftoverFilter: LeftoverFilter = .all
    @AppStorage("unusedAfterDays") private var threshold = 180
    @State private var search = ""
    @State private var selection = Set<Item.ID>()
    @State private var sortOrder = [KeyPathComparator(\Item.totalSize, order: .reverse)]
    @State private var removalRequest: RemovalRequest?
    /// Whether the details panel is open. It only appears while something is selected,
    /// and selecting something else opens it again after Hide.
    @State private var detailsOpen = true

    private var sectionItems: [Item] {
        model.items.filter { $0.kind == section.kind }
    }

    private var visibleItems: [Item] {
        var list = sectionItems
        if !search.isEmpty {
            list = list.filter {
                ($0.name + " " + $0.summary + " " + $0.source + " " + $0.owner + " " + ($0.mainURL?.path ?? ""))
                    .localizedCaseInsensitiveContains(search)
            }
        }
        if section == .leftovers {
            if let c = leftoverFilter.confidence { list = list.filter { $0.confidence == c } }
        } else {
            switch usageFilter {
            case .all: break
            case .unused: list = list.filter { $0.isCandidate(threshold: threshold) }
            case .never: list = list.filter { $0.lastUsed == nil && $0.neededBy.isEmpty }
            }
        }
        return list.sorted(using: sortOrder)
    }

    private var selectedItems: [Item] {
        model.items.filter { selection.contains($0.id) }
    }

    private var inspectorShown: Binding<Bool> {
        Binding(get: { detailsOpen && !selection.isEmpty }, set: { if !$0 { detailsOpen = false } })
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(section: $section, usageFilter: $usageFilter, leftoverFilter: $leftoverFilter,
                        threshold: $threshold)
                .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
        } detail: {
            let items = visibleItems
            VStack(spacing: 0) {
                SummaryStrip(section: section, items: sectionItems, threshold: threshold,
                             onSelectCandidates: selectCandidates)
                ItemTable(
                    items: items,
                    section: section,
                    threshold: threshold,
                    selection: $selection,
                    sortOrder: $sortOrder,
                    onRemove: requestRemoval,
                    onReveal: { ids in model.items.filter { ids.contains($0.id) }.forEach { model.reveal($0) } }
                )
                StatusBar(selected: selectedItems, section: section,
                          visibleIDs: Set(items.map(\.id)),
                          onSelect: { selection = $0 },
                          onRemove: { requestRemoval(selectedItems) })
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle(section.title)
            .navigationSubtitle(subtitle(items))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        selection.removeAll()
                        model.scan()
                    } label: {
                        Label("Rescan", systemImage: "arrow.clockwise")
                    }
                    .disabled(model.isScanning)
                    .help("Scan again (⌘R)")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        withAnimation { detailsOpen.toggle() }
                    } label: {
                        Label(detailsOpen ? "Hide details" : "Show details", systemImage: "sidebar.right")
                    }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .help(detailsOpen ? "Hide the details panel (⌥⌘I)" : "Show the details panel (⌥⌘I)")
                }
            }
            .searchable(text: $search, placement: .toolbar, prompt: "Search")
            .inspector(isPresented: inspectorShown) {
                InspectorView(items: selectedItems, threshold: threshold,
                              onRemove: requestRemoval,
                              onReveal: { model.reveal($0) },
                              onClose: { withAnimation { detailsOpen = false } },
                              isRunning: { model.isRunning($0) })
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
            }
        }
        .sheet(item: $removalRequest) { request in
            RemoveSheet(request: request, onFinished: { removedIDs in
                selection.subtract(removedIDs)
            })
            .environmentObject(model)
        }
        .overlay(alignment: .bottom) { ToastView() }
        .onChange(of: section) {
            selection.removeAll()
            search = ""
        }
        .onChange(of: selection) { _, new in
            if !new.isEmpty { withAnimation { detailsOpen = true } }
        }
        .onExitCommand { selection.removeAll() }
        .task {
            if model.items.isEmpty && !model.isScanning { model.scan() }
        }
    }

    private func subtitle(_ items: [Item]) -> String {
        let filter: String
        if section == .leftovers {
            filter = leftoverFilter == .all ? "All" : leftoverFilter.rawValue
        } else {
            switch usageFilter {
            case .all: filter = "All"
            case .unused: filter = "Unused for \(Format.period(threshold))+"
            case .never: filter = "Never opened"
            }
        }
        let size = items.reduce(0) { $0 + $1.totalSize }
        return "\(filter)  |  \(items.count)  |  \(Format.bytes(size))"
    }

    private func selectCandidates() {
        if section == .leftovers {
            leftoverFilter = .safe
            selection = Set(sectionItems.filter { $0.confidence == .safe }.map(\.id))
        } else {
            usageFilter = .unused
            selection = Set(sectionItems.filter { $0.isCandidate(threshold: threshold) && $0.canRemove }.map(\.id))
        }
    }

    private func requestRemoval(_ items: [Item]) {
        guard !items.isEmpty else { return }
        removalRequest = RemovalRequest(items: items)
    }
}

// MARK: - Sidebar

/// Plain buttons rather than a selectable List, so it always draws the same on every macOS version.
struct SidebarView: View {
    @EnvironmentObject private var model: CleanupModel
    @Binding var section: LibrarySection
    @Binding var usageFilter: UsageFilter
    @Binding var leftoverFilter: LeftoverFilter
    @Binding var threshold: Int

    var body: some View {
        // No scroll view: everything fits, and a scroll view here kept jumping to its bottom.
        VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    header("Library")
                    ForEach(LibrarySection.allCases) { s in
                        SidebarRow(title: s.title, trailing: Format.bytes(size(of: s)),
                                   isSelected: section == s, prominent: true) {
                            Image(systemName: s.symbol)
                                .foregroundColor(section == s ? .white : .accentColor)
                                .frame(width: 18)
                        } action: {
                            section = s
                        }
                    }

                    header("Show").padding(.top, 14)
                    if section == .leftovers {
                        ForEach(LeftoverFilter.allCases) { f in
                            filterRow(f.rawValue, color: f.dotColor, items: filtered(leftover: f),
                                      isSelected: leftoverFilter == f) { leftoverFilter = f }
                        }
                    } else {
                        ForEach(UsageFilter.allCases) { f in
                            filterRow(f.rawValue, color: f.dotColor, items: filtered(usage: f),
                                      isSelected: usageFilter == f) { usageFilter = f }
                        }
                        // Segmented, full width: the pop-up menu got squeezed to a single digit.
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Unused after")
                                .font(.callout)
                                .foregroundColor(.secondary)
                            Picker("Unused after", selection: $threshold) {
                                Text("3 months").tag(90)
                                Text("6 months").tag(180)
                                Text("1 year").tag(365)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(maxWidth: .infinity)
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 10)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
            Spacer(minLength: 12)
            DiskCard(threshold: threshold).padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
    }

    private func filterRow(_ title: String, color: Color, items: [Item], isSelected: Bool,
                           action: @escaping () -> Void) -> some View {
        let size = items.reduce(Int64(0)) { $0 + $1.totalSize }
        return SidebarRow(title: title, trailing: "\(items.count)  |  \(Format.bytes(size))",
                          isSelected: isSelected, prominent: false) {
            Circle().fill(color).frame(width: 8, height: 8).frame(width: 18)
        } action: {
            action()
        }
    }

    private func items(_ s: LibrarySection) -> [Item] { model.items.filter { $0.kind == s.kind } }

    private func size(of s: LibrarySection) -> Int64 {
        items(s).reduce(0) { $0 + $1.totalSize }
    }

    private func filtered(usage f: UsageFilter) -> [Item] {
        let list = items(section)
        switch f {
        case .all: return list
        case .unused: return list.filter { $0.isCandidate(threshold: threshold) }
        case .never: return list.filter { $0.lastUsed == nil && $0.neededBy.isEmpty }
        }
    }

    private func filtered(leftover f: LeftoverFilter) -> [Item] {
        let list = items(.leftovers)
        guard let c = f.confidence else { return list }
        return list.filter { $0.confidence == c }
    }
}

struct SidebarRow<Icon: View>: View {
    let title: String
    let trailing: String
    let isSelected: Bool
    let prominent: Bool
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                icon()
                Text(title)
                    .fontWeight(isSelected && !prominent ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(trailing)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundColor(isSelected && prominent ? .white.opacity(0.9) : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .foregroundColor(isSelected && prominent ? .white : .primary)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(isSelected ? (prominent ? Color.accentColor : Color.primary.opacity(0.1)) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct DiskCard: View {
    @EnvironmentObject private var model: CleanupModel
    let threshold: Int

    var body: some View {
        let volume = FileInfo.startupVolume()
        let apps = size(.app), cli = size(.cli), left = size(.leftover)
        VStack(alignment: .leading, spacing: 8) {
            if let volume {
                HStack {
                    Text("Startup disk").foregroundColor(.secondary)
                    Spacer()
                    Text("\(Format.bytes(volume.available)) free").bold().monospacedDigit()
                }
                .font(.caption)
                GeometryReader { geo in
                    let total = max(Double(volume.total), 1)
                    let used = Double(volume.total - volume.available)
                    let other = max(0, used - Double(apps + cli + left))
                    HStack(spacing: 0) {
                        Rectangle().fill(Color.accentColor).frame(width: geo.size.width * Double(apps) / total)
                        Rectangle().fill(Color.green).frame(width: geo.size.width * Double(cli) / total)
                        Rectangle().fill(Color.orange).frame(width: geo.size.width * Double(left) / total)
                        Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: geo.size.width * other / total)
                        Spacer(minLength: 0)
                    }
                    .background(Color.secondary.opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .frame(height: 8)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                legendRow(.accentColor, "Apps", apps)
                legendRow(.green, "Tools", cli)
                legendRow(.orange, "Leftovers", left)
                if let volume {
                    legendRow(.secondary.opacity(0.5), "Other",
                              max(0, volume.total - volume.available - apps - cli - left))
                }
            }
            let unused = model.items.filter { $0.kind != .leftover && $0.isCandidate(threshold: threshold) }
            HStack {
                Text("Unused apps and tools").foregroundColor(.secondary)
                Spacer()
                Text(Format.bytes(unused.reduce(0) { $0 + $1.totalSize })).bold().monospacedDigit()
            }
            .font(.caption)
            .help("Not opened in \(Format.period(threshold)) or more")
            if let last = model.lastScan, !model.isScanning {
                Text("Scanned \(last.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
    }

    private func size(_ kind: ItemKind) -> Int64 {
        model.items.filter { $0.kind == kind }.reduce(0) { $0 + $1.totalSize }
    }

    private func legendRow(_ color: Color, _ text: String, _ bytes: Int64) -> some View {
        GridRow {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            Text(Format.bytes(bytes)).monospacedDigit().gridColumnAlignment(.trailing)
        }
        .font(.caption2)
        .foregroundColor(.secondary)
    }
}

// MARK: - Summary strip

struct SummaryStrip: View {
    let section: LibrarySection
    let items: [Item]
    let threshold: Int
    let onSelectCandidates: () -> Void

    var body: some View {
        let candidates = items.filter {
            section == .leftovers ? $0.confidence == .safe : ($0.isCandidate(threshold: threshold) && $0.canRemove)
        }
        let size = (section == .leftovers ? items : candidates).reduce(0) { $0 + $1.totalSize }
        HStack(alignment: .center, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.bytes(size)).font(.system(size: 22, weight: .bold)).monospacedDigit()
                Text(section == .leftovers ? "in leftovers" : "could be freed").foregroundColor(.secondary)
            }
            .lineLimit(1)
            .fixedSize()
            Text(explanation(candidates: candidates.count))
                .font(.callout)
                .foregroundColor(.secondary)
                // At most two lines. A text that may grow to any height made SwiftUI think the
                // window needed to be ~1,000 pt taller, which pushed every column up past the window's edges.
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(explanation(candidates: candidates.count))
            Button(section == .leftovers ? "Select all \(candidates.count) safe" : "Select all \(candidates.count)",
                   action: onSelectCandidates)
                .buttonStyle(.borderedProminent)
                .disabled(candidates.isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func explanation(candidates: Int) -> String {
        let period = Format.period(threshold)
        switch section {
        case .apps:
            return "\(candidates) of \(items.count) apps haven't been opened in \(period). "
                + "Sizes include each app's settings, caches and data."
        case .cli:
            return "\(candidates) of \(items.count) tools have no recorded use in \(period), "
                + "based on shell history and file access times."
        case .leftovers:
            return "\(items.count) folders and files belong to apps or tools that are no longer installed. "
                + "\(candidates) are caches or logs that are safe to remove."
        }
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @EnvironmentObject private var model: CleanupModel
    let selected: [Item]
    let section: LibrarySection
    /// What the list shows right now (after search and filter), for "Select all".
    let visibleIDs: Set<Item.ID>
    let onSelect: (Set<Item.ID>) -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            switch model.phase {
            case .idle:
                EmptyView()
            case .discovering(let text):
                ProgressView().controlSize(.small)
                Text(text)
            case let .measuring(done, total):
                ProgressView(value: Double(done), total: Double(max(total, 1)))
                    .frame(width: 120)
                Text("Measuring sizes · \(done) of \(total)").monospacedDigit()
            }
            Spacer()
            // Select or clear everything the list shows (also ⌘A in the list).
            if !visibleIDs.isEmpty {
                let allSelected = visibleIDs.isSubset(of: Set(selected.map(\.id)))
                Button(allSelected ? "Deselect all" : "Select all \(visibleIDs.count)") {
                    onSelect(allSelected ? [] : visibleIDs)
                }
                .controlSize(.small)
            }
            if selected.isEmpty {
                Text("Click a row to see its files. ⌘-click to select several.")
            } else {
                Text("\(selected.count) selected  |  \(Format.bytes(selected.reduce(0) { $0 + $1.totalSize }))")
                    .monospacedDigit()
                if selected.count > 1 {
                    Button(section == .leftovers ? "Move to Trash…" : "Uninstall…", role: .destructive, action: onRemove)
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.small)
                        .disabled(!selected.contains(where: \.canRemove))
                }
            }
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - Toast

struct ToastView: View {
    @EnvironmentObject private var model: CleanupModel

    var body: some View {
        if let toast = model.toast {
            HStack(spacing: 14) {
                Text(toast.text)
                if toast.canUndo {
                    Button("Undo") { model.undo() }
                        .buttonStyle(.link)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
            .shadow(radius: 8, y: 2)
            .padding(.bottom, 44)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
