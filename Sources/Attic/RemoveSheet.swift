import SwiftUI

/// The confirmation step. Nothing is removed until the person presses the red button here.
struct RemoveSheet: View {
    @EnvironmentObject private var model: CleanupModel
    @Environment(\.dismiss) private var dismiss

    let request: RemovalRequest
    let onFinished: (Set<Item.ID>) -> Void

    @State private var keepData = false
    @State private var working = false
    @State private var failures: [(name: String, message: String)] = []

    private var items: [Item] { request.items.filter(\.canRemove) }
    private var skipped: [Item] { request.items.filter { !$0.canRemove } }
    private var isLeftovers: Bool { items.allSatisfy { $0.kind == .leftover } }
    private var hasData: Bool { items.contains { !$0.dataFiles.isEmpty } }
    private var freed: Int64 { items.reduce(0) { $0 + $1.sizeRemoved(keepData: keepData) } }

    private var commands: [String] {
        let withCommand = items.compactMap(\.command)
        let groups = Dictionary(grouping: withCommand, by: \.groupKey)
        return groups.keys.sorted().compactMap { key -> String? in
            guard let group = groups[key], let first = group.first else { return nil }
            return ([first.tool] + first.arguments + group.map(\.name)).joined(separator: " ")
        }
    }

    private var title: String {
        if items.count == 1, let only = items.first {
            return isLeftovers ? "Move this to the Trash?" : "Uninstall \(only.name)?"
        }
        return isLeftovers ? "Move \(items.count) items to the Trash?" : "Uninstall \(items.count) items?"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.title3.weight(.semibold))
                Text(isLeftovers
                     ? "These go to the Trash. You can put them back until you empty it."
                     : "Apps and the files listed below go to the Trash, so you can put them back until you empty it. "
                       + "Command-line tools are removed with their own package manager.")
                    .font(.callout)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 10)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(warnings, id: \.self) { WarningBox(text: $0) }
                    ForEach(failures.indices, id: \.self) { i in
                        WarningBox(text: "\(failures[i].name) wasn't removed: \(failures[i].message)")
                    }

                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            itemRow(item)
                            if item.id != items.last?.id { Divider() }
                        }
                    }
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))

                    if hasData && !isLeftovers {
                        Toggle(isOn: $keepData) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Keep settings and data")
                                Text("Leaves Application Support, caches and preferences in place, in case you reinstall later.")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }

                    if !commands.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("COMMANDS THAT WILL RUN").font(.caption2.weight(.semibold)).foregroundColor(.secondary)
                            Text(commands.joined(separator: "\n"))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(Color(red: 0.81, green: 0.91, blue: 0.84))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.09, green: 0.09, blue: 0.11)))
                            Text("Undo can't bring these back. Reinstall them with the same tool if you need them again.")
                                .font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
            }
            .frame(maxHeight: 420)

            Divider()
            HStack(spacing: 8) {
                Text(working ? "Working…" : "\(Format.bytes(freed)) will be freed")
                    .font(.callout).foregroundColor(.secondary).monospacedDigit()
                Spacer()
                if !failures.isEmpty && !working {
                    Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(working)
                    Button(role: .destructive, action: confirm) {
                        if working {
                            ProgressView().controlSize(.small)
                        } else {
                            Text(isLeftovers ? "Move to Trash" : "Uninstall")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(working || items.isEmpty)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 540)
        .interactiveDismissDisabled(working)
    }

    private func itemRow(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                ItemIcon(item: item, size: 22)
                Text(rowTitle(item))
                    .fontWeight(.medium)
                    .lineLimit(2)
                Spacer()
                Text(Format.bytes(item.sizeRemoved(keepData: keepData))).monospacedDigit()
            }
            ForEach(item.files) { file in
                let kept = !file.isCore && keepData
                HStack(alignment: .top) {
                    Text(file.displayPath)
                        .strikethrough(kept)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text(Format.bytes(file.size))
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(.secondary)
                .opacity(kept ? 0.6 : 1)
                .padding(.leading, 32)
            }
        }
        .padding(10)
    }

    private func rowTitle(_ item: Item) -> String {
        guard item.kind == .leftover, let url = item.mainURL else { return item.name }
        return (url.path as NSString).abbreviatingWithTildeInPath
    }

    private var warnings: [String] {
        var list: [String] = []
        for app in CleanupModel.runningApps(in: items) {
            list.append("\(app.name) is open. It will be quit first.")
        }
        let names = Set(items.map(\.name))
        for item in items where !item.neededBy.isEmpty && !item.neededBy.allSatisfy(names.contains) {
            let others = item.neededBy.joined(separator: ", ")
            list.append("\(others) needs \(item.name). Homebrew will refuse unless you remove \(others) too.")
        }
        for item in items {
            if let w = item.warning { list.append("\(item.name): \(w)") }
            if item.confidence == .checkFirst {
                list.append("\(item.name): the owner isn't certain. Check it first.")
            }
        }
        if !skipped.isEmpty {
            list.append("Skipped, can't be removed here: " + skipped.map(\.name).joined(separator: ", "))
        }
        return list
    }

    private func confirm() {
        working = true
        failures = []
        Task {
            let outcome = await model.remove(items, keepData: keepData)
            onFinished(Set(outcome.removed.map(\.id)))
            working = false
            if outcome.failures.isEmpty {
                dismiss()
            } else {
                failures = outcome.failures
            }
        }
    }
}
