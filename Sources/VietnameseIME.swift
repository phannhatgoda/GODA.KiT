import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum InputMethodType: Int, CaseIterable {
    case telex = 0
    case vni = 1

    var title: String {
        switch self {
        case .telex: return "Telex"
        case .vni: return "VNI"
        }
    }
}

enum TonePlacementStyle: Int, CaseIterable {
    case modern = 0      // hoà, thuỷ
    case traditional = 1 // hòa, thủy

    var title: String {
        switch self {
        case .modern: return "Kiểu mới (hoà, thuỷ)"
        case .traditional: return "Kiểu cũ (hòa, thủy)"
        }
    }
}

// MARK: - Vietnamese Composition Engine (Telex + VNI + Laban-style Smart Auto-Fix)

final class TelexEngine {
    enum Tone: Int {
        case none = 0, acute = 1, grave = 2, hook = 3, tilde = 4, dot = 5
    }

    enum VowelMod: Int {
        case none = 0, circumflex = 1, breve = 2, horn = 3
    }

    private struct CharSlot {
        var base: Character
        var isUpper: Bool
        var mod: VowelMod = .none
        var tone: Tone = .none
        var isDStroke: Bool = false
    }

    var inputMethod: InputMethodType = .telex
    var toneStyle: TonePlacementStyle = .modern
    var smartAutoFix: Bool = true
    var macrosEnabled: Bool = true
    var macros: [String: String] = [
        "ko": "không",
        "k": "không",
        "dc": "được",
        "đc": "được",
        "ng": "người",
        "vn": "Việt Nam",
        "bt": "bình thường",
        "ntn": "như thế nào"
    ]

    private var slots: [CharSlot] = []
    private var lastRendered: String = ""
    private var rawHistory: [Character] = []
    private var restoredAsForeign = false
    private var autoUpgradedUO = false

    var currentOutput: String { lastRendered }

    func reset() {
        slots.removeAll(keepingCapacity: true)
        rawHistory.removeAll(keepingCapacity: true)
        lastRendered = ""
        restoredAsForeign = false
        autoUpgradedUO = false
    }

    /// Handles Backspace cleanly without locking out Vietnamese composition
    func handleBackspace() -> Bool {
        guard !slots.isEmpty else { return false }
        slots.removeLast()
        if !rawHistory.isEmpty { rawHistory.removeLast() }
        restoredAsForeign = false
        rebalanceToneIfNeeded()
        lastRendered = render()
        return true
    }

    /// Called when Space/Punctuation finishes a word:
    /// 1) Applies macros (gõ tắt) if enabled.
    /// 2) Applies Laban-style smart typo & transposition autocorrect if enabled.
    func processWordCommit() -> (backspaces: Int, text: String)? {
        guard !lastRendered.isEmpty else { return nil }
        let original = lastRendered
        let wasForeign = restoredAsForeign
        defer { reset() }

        // 1. User macros (gõ tắt)
        if macrosEnabled && !wasForeign {
            let key = original.lowercased()
            if let expansion = macros[key] {
                return (original.count, matchCapitalization(from: original, to: expansion))
            }
        }

        // 2. Laban-style smart typo & transposition autocorrect
        if smartAutoFix {
            if let fixed = labanAutocorrect(word: original), fixed != original {
                return (original.count, matchCapitalization(from: original, to: fixed))
            }
        }

        return nil
    }

    private func matchCapitalization(from source: String, to target: String) -> String {
        guard let first = source.first else { return target }
        if source.count > 1 && source == source.uppercased() && source != source.lowercased() {
            return target.uppercased()
        }
        if String(first) != String(first).lowercased() {
            return target.prefix(1).uppercased() + target.dropFirst()
        }
        return target
    }

    /// Instant (<0.1ms) Laban-style Vietnamese autocorrect for fast-typing transpositions & common typos
    private func labanAutocorrect(word: String) -> String? {
        let lower = word.lowercased()

        // 1. Direct high-frequency fast-typing typo map
        let quickFixes: [String: String] = [
            "đnag": "đang",
            "dnag": "đang",
            "đnah": "đánh",
            "kôhng": "không",
            "khôg": "không",
            "nhưg": "nhưng",
            "nhữg": "những",
            "chúg": "chúng",
            "cũg": "cũng",
            "đúg": "đúng",
            "ngưoi": "người",
            "ngừoi": "người",
            "ngưòi": "người",
            "đưoc": "được",
            "đựoc": "được",
            "đưọc": "được",
            "trưoc": "trước",
            "trưóc": "trước",
            "trứoc": "trước",
            "nưoc": "nước",
            "nưóc": "nước",
            "nứoc": "nước",
            "bưoc": "bước",
            "bưóc": "bước",
            "bứoc": "bước",
            "thưong": "thương",
            "thưòng": "thường",
            "thừong": "thường",
            "trưòng": "trường",
            "trừong": "trường",
            "đưòng": "đường",
            "đừong": "đường",
            "phưong": "phương",
            "chưong": "chương",
            "tưỏng": "tưởng",
            "hưóng": "hướng",
            "lưọng": "lượng",
            "mưòi": "mười",
            "cưòi": "cười",
            "tiếg": "tiếng",
            "viêtk": "việt",
            "gới": "giới"
        ]
        if let hit = quickFixes[lower] {
            return hit
        }

        // 2. General coda transposition fix:
        //    gn -> ng (khôgn -> không, nhưgn -> nhưng, cũgn -> cũng, đagn -> đang, đườgn -> đường)
        //    hn -> nh (mìhn -> mình, tìhn -> tình, chíhn -> chính, thàhn -> thành)
        //    hc -> ch (cáhc -> cách, thíhc -> thích, sáhc -> sách)
        var candidate = lower
        if candidate.count >= 3 {
            if candidate.hasSuffix("gn") {
                candidate = String(candidate.dropLast(2)) + "ng"
            } else if candidate.hasSuffix("hn") {
                candidate = String(candidate.dropLast(2)) + "nh"
            } else if candidate.hasSuffix("hc") {
                candidate = String(candidate.dropLast(2)) + "ch"
            }
        }

        // 3. General ư + o (with any tone on o or ư) -> ươ with tone on ơ
        let uoReplacements: [(String, String)] = [
            ("ưo", "ươ"), ("ưó", "ướ"), ("ưò", "ườ"), ("ưỏ", "ưở"), ("ưõ", "ưỡ"), ("ưọ", "ượ"),
            ("ứo", "ướ"), ("ừo", "ườ"), ("ửo", "ưở"), ("ữo", "ưỡ"), ("ựo", "ượ")
        ]
        for (bad, good) in uoReplacements {
            if candidate.contains(bad) {
                candidate = candidate.replacingOccurrences(of: bad, with: good)
                break
            }
        }

        // 4. Double trailing identical consonant on a Vietnamese-marked word (e.g. "được" -> "đượcc", "khôngg" -> "không")
        let chars = Array(candidate)
        if chars.count >= 3 && hasVietnameseMark() {
            let last = chars[chars.count - 1]
            let prev = chars[chars.count - 2]
            if last == prev && !isVowel(last) && isValidCodaChar(last) {
                candidate = String(chars.dropLast())
            }
        }

        return (candidate != lower) ? candidate : nil
    }

    /// Processes an ASCII letter or VNI digit.
    /// Returns `(backspacesToSend, replacementText)` if the screen text needs updating, or `nil` to pass through.
    func processLetter(_ ch: Character) -> (backspaces: Int, text: String)? {
        let lower = Character(String(ch).lowercased())
        let isUpper = String(ch) != String(ch).lowercased()

        guard let ascii = lower.asciiValue else {
            reset()
            return nil
        }

        let isLetter = (ascii >= 97 && ascii <= 122)
        let isVNIDigit = (inputMethod == .vni && ascii >= 48 && ascii <= 57)

        guard isLetter || isVNIDigit else {
            reset()
            return nil
        }

        // If this word was already detected as English/foreign (e.g. "laban", "google"), pass through raw chars
        if restoredAsForeign {
            rawHistory.append(ch)
            slots.append(CharSlot(base: lower, isUpper: isUpper))
            lastRendered.append(ch)
            return nil
        }

        let prevRendered = lastRendered
        var modified = false

        if inputMethod == .telex {
            // 1. Tone keys: s, f, r, x, j, z
            if let tone = telexToneForKey(lower), !slots.isEmpty, hasAnyVowel() {
                if applyTone(tone) { modified = true }
            }
            // 2. dd -> đ
            if !modified && lower == "d" {
                if applyDStroke() { modified = true }
            }
            // 3. Circumflex: aa -> â, ee -> ê, oo -> ô (preserves existing tone: choxo -> chỗ)
            if !modified && (lower == "a" || lower == "e" || lower == "o") {
                if applyCircumflex(for: lower) { modified = true }
            }
            // 4. w -> ă, ơ, ư, ươ
            if !modified && lower == "w" {
                if applyWModifier(isUpper: isUpper) { modified = true }
            }
        } else {
            // VNI input method
            if let tone = vniToneForKey(lower), !slots.isEmpty, hasAnyVowel() {
                if applyTone(tone) { modified = true }
            }
            if !modified && lower == "9" {
                if applyDStroke() { modified = true }
            }
            if !modified && lower == "6" {
                if applyVNICircumflex() { modified = true }
            }
            if !modified && lower == "7" {
                if applyVNIHorn() { modified = true }
            }
            if !modified && lower == "8" {
                if applyVNIBreve() { modified = true }
            }
        }

        if !modified {
            slots.append(CharSlot(base: lower, isUpper: isUpper))

            // Laban-style Smart Auto-Fix #1 (Telex):
            // If 'ư' is followed by 'o' (e.g. dduwjoc -> đựoc, nguwfoi -> ngừoi), auto-upgrade 'ưo' -> 'ươ' and rebalance tone!
            if smartAutoFix && inputMethod == .telex && lower == "o" && slots.count >= 2 {
                let prevIdx = slots.count - 2
                if slots[prevIdx].base == "u" && slots[prevIdx].mod == .horn && slots[prevIdx + 1].mod == .none {
                    slots[prevIdx + 1].mod = .horn
                    autoUpgradedUO = true
                }
            }

            rebalanceToneIfNeeded()
        }

        rawHistory.append(ch)

        // Laban-style Smart Auto-Fix #2:
        // Detect impossible Vietnamese syllable structure (Vowel -> Consonant -> Vowel, e.g. "lâban", "gôgle", "sẻver")
        // and automatically restore the raw English word!
        if smartAutoFix && hasVietnameseMark() && violatesVietnameseSyllable() {
            restoredAsForeign = true
            let rawStr = String(rawHistory)
            lastRendered = rawStr
            return computeDiff(from: prevRendered, to: rawStr, typedChar: ch)
        }

        let newRendered = render()
        lastRendered = newRendered
        return computeDiff(from: prevRendered, to: newRendered, typedChar: ch)
    }

    private func computeDiff(from prevRendered: String, to newRendered: String, typedChar: Character) -> (backspaces: Int, text: String)? {
        if newRendered == prevRendered + String(typedChar) {
            return nil
        }
        let prevChars = Array(prevRendered)
        let newChars = Array(newRendered)
        var common = 0
        while common < prevChars.count && common < newChars.count && prevChars[common] == newChars[common] {
            common += 1
        }
        let backspaces = prevChars.count - common
        let replacement = String(newChars[common...])
        return (backspaces, replacement)
    }

    // MARK: - Phonotactic Validation (English Auto-Restore)

    private func hasVietnameseMark() -> Bool {
        slots.contains { $0.mod != .none || $0.tone != .none || $0.isDStroke }
    }

    /// Returns true if slots contain Vowel -> Consonant -> Vowel (impossible in a single Vietnamese syllable, e.g. "laban", "google", "server").
    private func violatesVietnameseSyllable() -> Bool {
        var seenVowel = false
        var seenConsonantAfterVowel = false
        for s in slots {
            // f, j, w, z never exist as base letters in Vietnamese syllables (e.g. "word", "work", "file", "json")
            if s.base == "f" || s.base == "j" || s.base == "w" || s.base == "z" {
                return true
            }
            if isVowel(s.base) {
                if seenConsonantAfterVowel {
                    return true
                }
                seenVowel = true
            } else {
                if seenVowel {
                    seenConsonantAfterVowel = true
                }
            }
        }
        return false
    }

    // MARK: - Composition Helpers

    private func isVowel(_ c: Character) -> Bool {
        c == "a" || c == "e" || c == "i" || c == "o" || c == "u" || c == "y"
    }

    private func hasAnyVowel() -> Bool {
        slots.contains(where: { isVowel($0.base) })
    }

    private func telexToneForKey(_ c: Character) -> Tone? {
        switch c {
        case "s": return .acute
        case "f": return .grave
        case "r": return .hook
        case "x": return .tilde
        case "j": return .dot
        case "z": return Tone.none
        default: return nil
        }
    }

    private func vniToneForKey(_ c: Character) -> Tone? {
        switch c {
        case "1": return .acute
        case "2": return .grave
        case "3": return .hook
        case "4": return .tilde
        case "5": return .dot
        case "0": return Tone.none
        default: return nil
        }
    }

    private func currentTone() -> Tone {
        for s in slots where s.tone != .none {
            return s.tone
        }
        return .none
    }

    private func clearTones() {
        for i in slots.indices {
            slots[i].tone = .none
        }
    }

    private func applyTone(_ tone: Tone) -> Bool {
        let existing = currentTone()
        if tone == .none {
            guard existing != .none else { return false }
            clearTones()
            return true
        }
        if existing == tone {
            clearTones()
            return false
        }
        guard let targetIdx = bestToneVowelIndex() else { return false }
        clearTones()
        slots[targetIdx].tone = tone
        return true
    }

    private func applyDStroke() -> Bool {
        guard let idx = slots.lastIndex(where: { $0.base == "d" }) else { return false }
        if idx == 0 || idx == slots.count - 1 {
            if slots[idx].isDStroke {
                slots[idx].isDStroke = false
                return false
            } else {
                slots[idx].isDStroke = true
                return true
            }
        }
        return false
    }

    private func isValidCodaChar(_ c: Character) -> Bool {
        c == "c" || c == "h" || c == "m" || c == "n" || c == "g" || c == "p" || c == "t"
    }

    private func applyCircumflex(for vowel: Character) -> Bool {
        guard let idx = slots.lastIndex(where: { $0.base == vowel }) else { return false }
        // Do not merge vowel across non-coda consonants (e.g. "server", "laban", "developer")
        for i in (idx + 1)..<slots.count {
            let b = slots[i].base
            if !isVowel(b) && !isValidCodaChar(b) {
                return false
            }
        }
        if slots[idx].mod == .circumflex {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return false
        }
        if slots[idx].mod == .none {
            slots[idx].mod = .circumflex
            rebalanceToneIfNeeded()
            return true
        }
        return false
    }

    private func applyVNICircumflex() -> Bool {
        guard let idx = slots.lastIndex(where: { $0.base == "a" || $0.base == "e" || $0.base == "o" }) else { return false }
        if slots[idx].mod == .circumflex {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return false
        }
        slots[idx].mod = .circumflex
        rebalanceToneIfNeeded()
        return true
    }

    private func applyVNIHorn() -> Bool {
        if slots.count >= 2 {
            for i in stride(from: slots.count - 2, through: 0, by: -1) {
                if slots[i].base == "u" && slots[i + 1].base == "o" {
                    if slots[i].mod == .horn && slots[i + 1].mod == .horn {
                        if autoUpgradedUO {
                            // User typed habitual "uwow" -> absorb the redundant 'w' and keep "ươ"
                            autoUpgradedUO = false
                            return true
                        }
                        slots[i].mod = .none
                        slots[i + 1].mod = .none
                        return false
                    }
                    slots[i].mod = .horn
                    slots[i + 1].mod = .horn
                    rebalanceToneIfNeeded()
                    return true
                }
            }
        }
        guard let idx = slots.lastIndex(where: { $0.base == "o" || $0.base == "u" }) else { return false }
        if slots[idx].mod == .horn {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return false
        }
        slots[idx].mod = .horn
        rebalanceToneIfNeeded()
        return true
    }

    private func applyVNIBreve() -> Bool {
        guard let idx = slots.lastIndex(where: { $0.base == "a" }) else { return false }
        if slots[idx].mod == .breve {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return false
        }
        slots[idx].mod = .breve
        rebalanceToneIfNeeded()
        return true
    }

    private func applyWModifier(isUpper: Bool) -> Bool {
        if slots.count >= 2 {
            for i in stride(from: slots.count - 2, through: 0, by: -1) {
                if slots[i].base == "u" && slots[i + 1].base == "o" {
                    if slots[i].mod == .horn && slots[i + 1].mod == .horn {
                        if autoUpgradedUO {
                            // User typed habitual "uwow" -> absorb the redundant 'w' and keep "ươ"
                            autoUpgradedUO = false
                            return true
                        }
                        slots[i].mod = .none
                        slots[i + 1].mod = .none
                        return false
                    }
                    if slots[i].mod == .none || slots[i + 1].mod == .none {
                        slots[i].mod = .horn
                        slots[i + 1].mod = .horn
                        rebalanceToneIfNeeded()
                        return true
                    }
                }
            }
        }

        if let idx = slots.lastIndex(where: { $0.base == "a" || $0.base == "o" || $0.base == "u" }) {
            let b = slots[idx].base
            let targetMod: VowelMod = (b == "a") ? .breve : .horn
            if slots[idx].mod == targetMod {
                slots[idx].mod = .none
                rebalanceToneIfNeeded()
                return false
            }
            if slots[idx].mod == .none {
                slots[idx].mod = targetMod
                rebalanceToneIfNeeded()
                return true
            }
        }

        // Only convert 'w' to 'ư' when modifying a preceding vowel (a/o/u);
        // keep leading/standalone 'w' literal so "website", "www", "windows", "word" always type cleanly!
        return false
    }

    private func rebalanceToneIfNeeded() {
        let tone = currentTone()
        guard tone != .none else { return }
        guard let targetIdx = bestToneVowelIndex() else { return }
        clearTones()
        slots[targetIdx].tone = tone
    }

    private func bestToneVowelIndex() -> Int? {
        var vowelIndices = slots.indices.filter { isVowel(slots[$0].base) }
        guard !vowelIndices.isEmpty else { return nil }

        if vowelIndices.count >= 2 {
            let first = vowelIndices[0]
            if first > 0 && slots[first - 1].base == "q" && slots[first].base == "u" {
                vowelIndices.removeFirst()
            } else if first > 0 && slots[first - 1].base == "g" && slots[first].base == "i" {
                vowelIndices.removeFirst()
            }
        }

        if vowelIndices.count == 1 {
            return vowelIndices[0]
        }

        // Priority 1: ê or ơ always takes the tone (e.g. tiên, nước, người, được)
        if let special = vowelIndices.first(where: {
            (slots[$0].base == "e" && slots[$0].mod == .circumflex) ||
            (slots[$0].base == "o" && slots[$0].mod == .horn)
        }) {
            return special
        }

        // Priority 2: Any vowel with circumflex/breve/horn
        if let modded = vowelIndices.last(where: { slots[$0].mod != .none }) {
            return modded
        }

        let lastV = vowelIndices.last!
        let hasFinalConsonant = (lastV < slots.count - 1)
        if vowelIndices.count == 2 {
            let v0 = slots[vowelIndices[0]].base
            let v1 = slots[vowelIndices[1]].base
            if hasFinalConsonant {
                return vowelIndices[1]
            }
            if toneStyle == .modern && ((v0 == "o" && (v1 == "a" || v1 == "e")) || (v0 == "u" && v1 == "y")) {
                return vowelIndices[1]
            }
            return vowelIndices[0]
        }

        return vowelIndices[1]
    }

    private func render() -> String {
        var out = ""
        out.reserveCapacity(slots.count)
        for s in slots {
            out.append(renderSlot(s))
        }
        return out
    }

    private func renderSlot(_ s: CharSlot) -> Character {
        if s.base == "d" && s.isDStroke {
            return s.isUpper ? "Đ" : "đ"
        }
        let table: [Character]?
        switch (s.base, s.mod) {
        case ("a", .none):       table = ["a", "á", "à", "ả", "ã", "ạ"]
        case ("a", .circumflex): table = ["â", "ấ", "ầ", "ẩ", "ẫ", "ậ"]
        case ("a", .breve):      table = ["ă", "ắ", "ằ", "ẳ", "ẵ", "ặ"]
        case ("e", .none):       table = ["e", "é", "è", "ẻ", "ẽ", "ẹ"]
        case ("e", .circumflex): table = ["ê", "ế", "ề", "ể", "ễ", "ệ"]
        case ("i", .none):       table = ["i", "í", "ì", "ỉ", "ĩ", "ị"]
        case ("o", .none):       table = ["o", "ó", "ò", "ỏ", "õ", "ọ"]
        case ("o", .circumflex): table = ["ô", "ố", "ồ", "ổ", "ỗ", "ộ"]
        case ("o", .horn):       table = ["ơ", "ớ", "ờ", "ở", "ỡ", "ợ"]
        case ("u", .none):       table = ["u", "ú", "ù", "ủ", "ũ", "ụ"]
        case ("u", .horn):       table = ["ư", "ứ", "ừ", "ử", "ữ", "ự"]
        case ("y", .none):       table = ["y", "ý", "ỳ", "ỷ", "ỹ", "ỵ"]
        default:                 table = nil
        }

        let ch: Character = table?[s.tone.rawValue] ?? s.base
        if s.isUpper {
            return Character(String(ch).uppercased())
        }
        return ch
    }
}

// MARK: - CGEventTap Vietnamese IME Manager (Dedicated Background RunLoop — Zero Freeze Risk)

final class VietnameseIMEManager: @unchecked Sendable {
    static let shared = VietnameseIMEManager()
    static let syntheticTag: Int64 = 0x474F4441 // 'GODA'

    private let engine = TelexEngine()
    private let stateLock = NSLock()
    private var eventTap: CFMachPort?
    private var tapRunLoop: CFRunLoop?
    private var tapThread: Thread?
    private var mouseMonitor: Any?
    private var appObserver: NSObjectProtocol?

    private var _isRunning = false
    private var _isVietnameseMode = true
    private var _frontmostBundleID: String = ""
    private var _excludedBundleIDs: Set<String> = []

    var isRunning: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _isRunning
    }

    var isVietnameseMode: Bool {
        stateLock.lock(); defer { stateLock.unlock() }
        return _isVietnameseMode
    }

    var excludedBundleIDs: Set<String> {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _excludedBundleIDs }
        set { stateLock.lock(); _excludedBundleIDs = newValue; stateLock.unlock() }
    }

    var onModeChanged: ((Bool) -> Void)?

    var inputMethod: InputMethodType {
        get { stateLock.lock(); defer { stateLock.unlock() }; return engine.inputMethod }
        set { stateLock.lock(); engine.inputMethod = newValue; engine.reset(); stateLock.unlock() }
    }

    var toneStyle: TonePlacementStyle {
        get { stateLock.lock(); defer { stateLock.unlock() }; return engine.toneStyle }
        set { stateLock.lock(); engine.toneStyle = newValue; stateLock.unlock() }
    }

    var smartAutoFix: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return engine.smartAutoFix }
        set { stateLock.lock(); engine.smartAutoFix = newValue; stateLock.unlock() }
    }

    var macrosEnabled: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return engine.macrosEnabled }
        set { stateLock.lock(); engine.macrosEnabled = newValue; stateLock.unlock() }
    }

    var macrosFileURL: URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/GODA.KiT")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("macros.txt")
    }

    func loadMacrosFromDisk() {
        let url = macrosFileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            let defaultContent = """
            # Gõ tắt cho GODA.KiT (mỗi dòng theo định dạng: từ_viết_tắt = từ_đầy_đủ)
            ko = không
            k = không
            dc = được
            đc = được
            ng = người
            vn = Việt Nam
            bt = bình thường
            ntn = như thế nào
            """
            try? defaultContent.write(to: url, atomically: true, encoding: .utf8)
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var loaded: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                let k = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                let v = parts[1].trimmingCharacters(in: .whitespaces)
                if !k.isEmpty && !v.isEmpty {
                    loaded[k] = v
                }
            }
        }
        if !loaded.isEmpty {
            stateLock.lock()
            engine.macros = loaded
            stateLock.unlock()
        }
    }

    /// Non-blocking Accessibility check (never spawns a blocking TCC modal over our UI!)
    func hasAccessibilityPermission() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }
        guard hasAccessibilityPermission() else { return false }

        loadMacrosFromDisk()

        // Cache frontmost app passively on Main Thread (never query NSWorkspace inside CGEventTap!)
        stateLock.lock()
        _frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        stateLock.unlock()

        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let bid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            self?.stateLock.lock()
            self?._frontmostBundleID = bid
            self?.engine.reset()
            self?.stateLock.unlock()
        }

        // Passive, read-only mouse monitor (NEVER intercepts or blocks mouse clicks!)
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.stateLock.lock()
            self?.engine.reset()
            self?.stateLock.unlock()
        }

        // Start CGEventTap (keyDown ONLY) on a dedicated background thread so UI modals NEVER deadlock macOS!
        let ready = DispatchSemaphore(value: 0)
        var startedOK = false

        let thread = Thread { [weak self] in
            guard let self = self else {
                ready.signal()
                return
            }

            let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
            let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                    guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
                    let mgr = Unmanaged<VietnameseIMEManager>.fromOpaque(userInfo).takeUnretainedValue()
                    return mgr.handleEvent(type: type, event: event)
                },
                userInfo: refcon
            ) else {
                ready.signal()
                return
            }

            let rl = CFRunLoopGetCurrent()
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(rl, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)

            self.stateLock.lock()
            self.eventTap = tap
            self.tapRunLoop = rl
            self._isRunning = true
            self.stateLock.unlock()

            startedOK = true
            ready.signal()

            CFRunLoopRun()

            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(rl, source, .commonModes)
            self.stateLock.lock()
            self.eventTap = nil
            self.tapRunLoop = nil
            self._isRunning = false
            self.stateLock.unlock()
        }
        thread.name = "com.goda.kit.ime-tap"
        thread.qualityOfService = .userInteractive
        tapThread = thread
        thread.start()

        _ = ready.wait(timeout: .now() + 2.0)
        if !startedOK {
            cleanupObservers()
        }
        return startedOK
    }

    func stop() {
        cleanupObservers()
        stateLock.lock()
        let rl = tapRunLoop
        let tap = eventTap
        engine.reset()
        _isRunning = false
        stateLock.unlock()

        if let tap = tap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let rl = rl {
            CFRunLoopStop(rl)
        }
        tapThread = nil
    }

    private func cleanupObservers() {
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
        if let obs = appObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            appObserver = nil
        }
    }

    func toggleVietnameseMode() -> Bool {
        stateLock.lock()
        _isVietnameseMode.toggle()
        let mode = _isVietnameseMode
        engine.reset()
        stateLock.unlock()

        let cb = onModeChanged
        DispatchQueue.main.async {
            cb?(mode)
        }
        return mode
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            stateLock.lock()
            let tap = eventTap
            stateLock.unlock()
            if let tap = tap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticTag {
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        // Option+Z (⌥Z) toggles Vietnamese <-> English
        if flags.contains(.maskAlternate) && !flags.contains(.maskCommand) && !flags.contains(.maskControl) && keyCode == UInt16(kVK_ANSI_Z) {
            _ = toggleVietnameseMode()
            return nil
        }

        stateLock.lock()
        let vnMode = _isVietnameseMode
        let excluded = !_excludedBundleIDs.isEmpty && _excludedBundleIDs.contains(_frontmostBundleID)
        stateLock.unlock()

        guard vnMode, !excluded else {
            return Unmanaged.passUnretained(event)
        }

        if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate) {
            stateLock.lock()
            engine.reset()
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }

        if keyCode == UInt16(kVK_Delete) {
            stateLock.lock()
            _ = engine.handleBackspace()
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }

        if keyCode == UInt16(kVK_Space) {
            stateLock.lock()
            let commit = engine.processWordCommit()
            stateLock.unlock()
            if let commit = commit {
                sendReplacement(backspaces: commit.backspaces, text: commit.text + " ")
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        let breakers: Set<UInt16> = [
            UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter),
            UInt16(kVK_Tab), UInt16(kVK_Escape),
            UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow), UInt16(kVK_UpArrow), UInt16(kVK_DownArrow)
        ]
        if breakers.contains(keyCode) {
            stateLock.lock()
            engine.reset()
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }

        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        guard length == 1, let scalar = UnicodeScalar(chars[0]) else {
            stateLock.lock()
            engine.reset()
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }

        let ch = Character(scalar)
        stateLock.lock()
        let result = engine.processLetter(ch)
        stateLock.unlock()

        guard let result = result else {
            return Unmanaged.passUnretained(event)
        }

        sendReplacement(backspaces: result.backspaces, text: result.text)
        return nil
    }

    private func sendReplacement(backspaces: Int, text: String) {
        let src = CGEventSource(stateID: .hidSystemState)

        for _ in 0..<backspaces {
            if let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Delete), keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Delete), keyDown: false) {
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                down.post(tap: .cgSessionEventTap)
                up.post(tap: .cgSessionEventTap)
            }
        }

        // Tiny 1.5ms yield so Chrome/Electron/IDE finishes processing Backspaces before inserting Unicode text
        if backspaces > 0 && !text.isEmpty {
            usleep(1500)
        }

        if !text.isEmpty {
            let utf16 = Array(text.utf16)
            if let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
                down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
                down.post(tap: .cgSessionEventTap)
                up.post(tap: .cgSessionEventTap)
            }
        }
    }
}
