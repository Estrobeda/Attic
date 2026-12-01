import SwiftUI

enum UsageFilter: String, CaseIterable, Identifiable {
    case all = "All", unused = "Unused", never = "Never used"
    var id: String { rawValue }
}

enum LeftoverFilter: String, CaseIterable, Identifiable {
    case all = "All", safe = "Safe", ownerRemoved = "Owner removed", checkFirst = "Check first"
    var id: String { rawValue }

    var confidence: LeftoverConfidence? {
        switch self {
        case .all: return nil
        case .safe: return .safe
        case .ownerRemoved: return .ownerRemoved
        case .checkFirst: return .checkFirst
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: CleanupModel

    @State private var section: LibrarySection? = .apps
    @State private var usageFilter: UsageFilter = .all
    @State private var leftoverFilter: LeftoverFilter = .all
    @AppStorage("unusedAfterDays") private var threshold = 180
    @State private var search = ""
    @State private var selection = Set<Item.ID>()
    @State private var sortOrder = [KeyPathComparator(\Item.totalSize, order: .reverse)]
    @State private var removalRequest: RemovalRequest?

    private var current: LibrarySection { section ?? .apps }

    private var sectionItems: [Item] {
        model.items.filter { $0.kind == current.kind }
    }

    private var visibleItems: [Item] {
        var list = sectionItems
        if !search.isEmpty {
            list = list.filter {
                ($0.name + " " + $0.summary + " " + $0.source + " " + $0.owner + " " + ($0.mainURL?.path ?? ""))
                    .localizedCaseInsensitiveContains(search)
            }
        }
        if current == .leftovers {
            if let c = leftoverFilter.confidence { list = list.filter { $0.confidence == c } }
        } else {
            switch usageFilter {
            case .all: break
            case .unused: list = list.filter { $0.isCandidate(threshold: threshold) }
            case .never: list = list.filter { $0.lastUsed == nil }
            }
        }
        return list.sorted(using: sortOrder)
    }

    private var selectedItems: [Item] {
        model.items.filter { selection.contains($0.id) }
    }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $section, threshold: threshold)
                .navigationSplitViewColumnWidth(min: 210, ideal: 230, max: 280)
        } content: {
            VStack(spacing: 0) {
                SummaryHeader(
                    section: current,
                    items: sectionItems,
                    threshold: threshold,
                    showUnusedButton: current != .leftovers && usageFilter != .unused,
                    onShowUnused: { usageFilter = .unused },
                    onSelectCandidates: selectCandidates
                )
                Divider()
                if model.isScanning && model.items.isEmpty {
                    scanningView
                } else {
                    ItemTable(
                        items: visibleItems,
                        section: current,
                        threshold: threshold,
                        selection: $selection,
                        sortOrder: $sortOrder,
                        onRemove: requestRemoval,
                        onReveal: { ids in model.items.filter { ids.contains($0.id) }.forEach(model.reveal) }
                    )
                }
                if !selectedItems.isEmpty {
                    Divider()
                    SelectionBar(items: selectedItems, section: current,
                                 onDeselect: { selection.removeAll() },
                                 onRemove: { requestRemoval(selectedItems) })
                }
            }
            .navigationTitle(current.title)
            .navigationSplitViewColumnWidth(min: 560, ideal: 720)
            .toolbar { toolbarContent }
            .searchable(text: $search, placement: .toolbar, prompt: "Search")
        } detail: {
            InspectorView(items: selectedItems, threshold: threshold, onRemove: requestRemoval,
                          onReveal: model.reveal)
                .navigationSplitViewColumnWidth(min: 270, ideal: 310, max: 420)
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
            usageFilter = .all
            leftoverFilter = .all
            search = ""
        }
        .task {
            if model.items.isEmpty && !model.isScanning { model.scan() }
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            if current == .leftovers {
                Picker("Filter", selection: $leftoverFilter) {
                    ForEach(LeftoverFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Safe: caches and logs. Owner removed: the app or tool is gone. Check first: uncertain match.")
            } else {
                Picker("Filter", selection: $usageFilter) {
                    ForEach(UsageFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
            }
        }
        ToolbarItem(placement: .automatic) {
            if current != .leftovers {
                Picker("Count as unused after", selection: $threshold) {
                    Text("Unused: 3+ months").tag(90)
                    Text("Unused: 6+ months").tag(180)
                    Text("Unused: 1+ year").tag(365)
                }
                .pickerStyle(.menu)
                .fixedSize()
            }
        }
        ToolbarItem(placement: .automatic) {
            Button {
                selection.removeAll()
                model.scan()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .disabled(model.isScanning)
            .help("Scan again (⌘R)")
        }
    }

    private var scanningView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(model.scanStatus).foregroundColor(.secondary)
            Text("Measuring sizes can take a minute the first time.")
                .font(.caption).foregroundColor(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selectCandidates() {
        if current == .leftovers {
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

struct SidebarView: View {
    @EnvironmentObject private var model: CleanupModel
    @Binding var selection: LibrarySection?
    let threshold: Int

    var body: some View {
        List(selection: $selection) {
            Section("Library") {
                ForEach(LibrarySection.allCases) { s in
                    HStack {
                        Label(s.title, systemImage: s.symbol)
                        Spacer()
                        Text(Format.bytes(size(of: s)))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    .tag(s)
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { DiskCard().padding(12) }
    }

    private func size(of section: LibrarySection) -> Int64 {
        model.items.filter { $0.kind == section.kind }.reduce(0) { $0 + $1.totalSize }
    }
}

struct DiskCard: View {
    @EnvironmentObject private var model: CleanupModel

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
            VStack(alignment: .leading, spacing: 3) {
                legend(.accentColor, "Apps \(Format.bytes(apps))")
                legend(.green, "CLI tools \(Format.bytes(cli))")
                legend(.orange, "Leftovers \(Format.bytes(left))")
                legend(.secondary.opacity(0.5), "Everything else")
            }
            HStack {
                if model.isScanning {
                    ProgressView().controlSize(.small)
                    Text(model.scanStatus).lineLimit(1)
                } else if let last = model.lastScan {
                    Text("Scanned \(last.formatted(date: .omitted, time: .shortened))")
                }
                Spacer()
                Button("Rescan") { model.scan() }
                    .buttonStyle(.link)
                    .disabled(model.isScanning)
            }
            .font(.caption2)
            .foregroundColor(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.2)))
    }

    private func size(_ kind: ItemKind) -> Int64 {
        model.items.filter { $0.kind == kind }.reduce(0) { $0 + $1.totalSize }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(text)
        }
        .font(.caption2)
        .foregroundColor(.secondary)
    }
}

// MARK: - Summary header

struct SummaryHeader: View {
    let section: LibrarySection
    let items: [Item]
    let threshold: Int
    let showUnusedButton: Bool
    let onShowUnused: () -> Void
    let onSelectCandidates: () -> Void

    var body: some View {
        let candidates = items.filter { $0.isCandidate(threshold: threshold) && $0.canRemove }
        let size = candidates.reduce(0) { $0 + $1.totalSize }
        HStack(alignment: .center, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(Format.bytes(size)).font(.system(size: 24, weight: .bold)).monospacedDigit()
                Text(section == .leftovers ? "in leftovers" : "could be freed").foregroundColor(.secondary)
            }
            Text(explanation(candidates: candidates.count))
                .font(.callout)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            if showUnusedButton {
                Button("Show unused", action: onShowUnused)
            }
            Button(section == .leftovers ? "Select all safe" : "Select all unused", action: onSelectCandidates)
                .buttonStyle(.borderedProminent)
                .disabled(candidates.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func explanation(candidates: Int) -> String {
        let period = threshold >= 365 ? "a year" : "\(threshold / 30) months"
        switch section {
        case .apps:
            return "\(candidates) of \(items.count) apps haven't been opened in \(period) or were never opened. "
                + "Sizes include each app's settings, caches and data."
        case .cli:
            return "\(candidates) of \(items.count) tools from Homebrew, npm, pipx, Cargo and elsewhere have no "
                + "recorded use in \(period), based on shell history and file access times."
        case .leftovers:
            return "\(items.count) folders and files belong to apps or tools that are no longer installed, "
                + "or are caches that rebuild themselves."
        }
    }
}

// MARK: - Selection bar

struct SelectionBar: View {
    let items: [Item]
    let section: LibrarySection
    let onDeselect: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text("\(items.count) selected").bold()
            Text(Format.bytes(items.reduce(0) { $0 + $1.totalSize }))
                .foregroundColor(.secondary).monospacedDigit()
            Spacer()
            Button("Deselect", action: onDeselect)
            Button(section == .leftovers ? "Move to Trash…" : "Uninstall…", role: .destructive, action: onRemove)
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!items.contains(where: \.canRemove))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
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
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
