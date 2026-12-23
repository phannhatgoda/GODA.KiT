import AppKit
import Foundation

@MainActor
final class ClipboardHistoryManager {
    static let shared = ClipboardHistoryManager()

    private let maxItems = 15
    private var lastChangeCount: Int = NSPasteboard.general.changeCount
    private(set) var items: [String] = []

    /// Piggybacks on the existing 3s stats timer -> 0% extra CPU!
    func poll() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastChangeCount else { return }
        lastChangeCount = pb.changeCount

        guard let text = pb.string(forType: .string) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, text.count <= 5000 else { return }

        items.removeAll { $0 == text }
        items.insert(text, at: 0)
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
    }

    func copyBack(index: Int) {
        guard index >= 0 && index < items.count else { return }
        let text = items[index]
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastChangeCount = pb.changeCount
        NSSound(named: "Pop")?.play()
    }

    func clear() {
        items.removeAll()
    }
}
