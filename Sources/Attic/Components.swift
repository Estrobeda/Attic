import SwiftUI
import AppKit

/// App icon from Finder for apps and leftovers, a small terminal tile for command-line tools.
struct ItemIcon: View {
    let item: Item
    var size: CGFloat = 28

    var body: some View {
        if item.kind == .cli {
            RoundedRectangle(cornerRadius: size * 0.22)
                .fill(Color(red: 0.17, green: 0.18, blue: 0.22))
                .overlay(
                    Text(">_")
                        .font(.system(size: size * 0.36, weight: .medium, design: .monospaced))
                        .foregroundColor(Color(red: 0.62, green: 0.89, blue: 0.69))
                )
                .frame(width: size, height: size)
        } else if let url = item.mainURL {
            Image(nsImage: IconCache.icon(for: url))
                .resizable()
                .frame(width: size, height: size)
        } else {
            Image(systemName: "questionmark.square.dashed").frame(width: size, height: size)
        }
    }
}

enum IconCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func icon(for url: URL) -> NSImage {
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Colored pill, e.g. "Unused" or "Safe to remove".
struct Chip: View {
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(text).font(.caption.weight(.semibold))
        }
        .foregroundColor(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.14)))
        .fixedSize()
    }
}

struct StatusChip: View {
    let item: Item
    let threshold: Int
    /// Passed in rather than read from the environment: table cells and the inspector
    /// don't reliably inherit environment objects, and a missing one crashes the app.
    var isRunning = false

    var body: some View {
        if let c = item.confidence {
            Chip(text: c.rawValue, color: c.color)
        } else if let s = item.status(threshold: threshold, isRunning: isRunning) {
            Chip(text: s.rawValue, color: s.color)
        }
    }
}

/// Thin horizontal bar, used for relative sizes.
struct SizeBar: View {
    let fraction: Double
    var width: CGFloat = 64
    var height: CGFloat = 5

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.secondary.opacity(0.2))
            Capsule().fill(Color.accentColor.opacity(0.8))
                .frame(width: max(2, width * CGFloat(min(1, max(0, fraction)))))
        }
        .frame(width: width, height: height)
    }
}

/// Grey box with a short explanation.
struct NoteBox: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
    }
}

/// Orange warning box.
struct WarningBox: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundColor(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
    }
}
