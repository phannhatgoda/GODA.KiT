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

    private enum RawRole: Equatable {
        case base
        case tone
        case dStroke
        case mod
    }

    private struct RawEntry {
        var char: Character
        var role: RawRole
    }

    private struct CommittedSnapshot {
        var slots: [CharSlot]
        var rawHistory: [RawEntry]
        var lastRendered: String
        var restoredAsForeign: Bool
        var autoUpgradedUO: Bool
        var trailingSpaces: Int
    }

    private static let vowelTables: [(base: Character, mod: VowelMod, chars: [Character])] = [
        ("a", .none,       ["a", "á", "à", "ả", "ã", "ạ"]),
        ("a", .circumflex, ["â", "ấ", "ầ", "ẩ", "ẫ", "ậ"]),
        ("a", .breve,      ["ă", "ắ", "ằ", "ẳ", "ẵ", "ặ"]),
        ("e", .none,       ["e", "é", "è", "ẻ", "ẽ", "ẹ"]),
        ("e", .circumflex, ["ê", "ế", "ề", "ể", "ễ", "ệ"]),
        ("i", .none,       ["i", "í", "ì", "ỉ", "ĩ", "ị"]),
        ("o", .none,       ["o", "ó", "ò", "ỏ", "õ", "ọ"]),
        ("o", .circumflex, ["ô", "ố", "ồ", "ổ", "ỗ", "ộ"]),
        ("o", .horn,       ["ơ", "ớ", "ờ", "ở", "ỡ", "ợ"]),
        ("u", .none,       ["u", "ú", "ù", "ủ", "ũ", "ụ"]),
        ("u", .horn,       ["ư", "ứ", "ừ", "ử", "ữ", "ự"]),
        ("y", .none,       ["y", "ý", "ỳ", "ỷ", "ỹ", "ỵ"])
    ]

    private static let reverseVowelMap: [Character: (base: Character, mod: VowelMod, tone: Tone)] = {
        var map: [Character: (Character, VowelMod, Tone)] = [:]
        for entry in vowelTables {
            for (toneIdx, ch) in entry.chars.enumerated() {
                if let tone = Tone(rawValue: toneIdx) {
                    map[ch] = (entry.base, entry.mod, tone)
                }
            }
        }
        return map
    }()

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
    private var rawHistory: [RawEntry] = []
    private var restoredAsForeign = false
    private var autoUpgradedUO = false
    private var editingRestoredWord = false
    private var lastCommitted: CommittedSnapshot?

    var currentOutput: String { lastRendered }

    /// Clears only the current active word buffer.
    func reset() {
        slots.removeAll(keepingCapacity: true)
        rawHistory.removeAll(keepingCapacity: true)
        lastRendered = ""
        restoredAsForeign = false
        autoUpgradedUO = false
        editingRestoredWord = false
    }

    /// Clears active word buffer AND last-committed Space history (e.g. click, Return, Arrows, Cmd shortcuts).
    func resetAll() {
        reset()
        lastCommitted = nil
    }

    /// Parses a rendered Vietnamese word (e.g. macro/autocorrect output like "không" or "được") back into CharSlots.
    private func parseRenderedWord(_ word: String) -> [CharSlot] {
        var out: [CharSlot] = []
        out.reserveCapacity(word.count)
        for ch in word {
            let isUpper = String(ch) != String(ch).lowercased()
            let lower = Character(String(ch).lowercased())
            if lower == "đ" {
                out.append(CharSlot(base: "d", isUpper: isUpper, mod: .none, tone: .none, isDStroke: true))
            } else if let info = Self.reverseVowelMap[lower] {
                out.append(CharSlot(base: info.base, isUpper: isUpper, mod: info.mod, tone: info.tone, isDStroke: false))
            } else {
                out.append(CharSlot(base: lower, isUpper: isUpper, mod: .none, tone: .none, isDStroke: false))
            }
        }
        return out
    }

    /// Handles Backspace cleanly while keeping slots, rawHistory, and lastRendered strictly in sync.
    /// If the active buffer is empty right after Space(s), restores the previously committed word so the user can add/fix tones!
    func handleBackspace() -> Bool {
        if slots.isEmpty {
            if var snap = lastCommitted {
                snap.trailingSpaces -= 1
                if snap.trailingSpaces <= 0 {
                    slots = snap.slots
                    rawHistory = snap.rawHistory
                    lastRendered = snap.lastRendered
                    restoredAsForeign = snap.restoredAsForeign
                    autoUpgradedUO = snap.autoUpgradedUO
                    editingRestoredWord = !snap.restoredAsForeign
                    lastCommitted = nil
                } else {
                    lastCommitted = snap
                }
                return true
            }
            reset()
            return false
        }

        // Editing inside an active word invalidates any older snapshot
        lastCommitted = nil

        if restoredAsForeign {
            slots.removeLast()
            if !rawHistory.isEmpty { rawHistory.removeLast() }
            if slots.isEmpty {
                reset()
                return true
            }
            lastRendered = String(rawHistory.map(\.char))
            // If user backspaced enough that the prefix is valid Vietnamese again (e.g. "Dash" -> "Da"),
            // seamlessly re-enable Vietnamese composition for subsequent typing!
            if isValidVietnameseStructure() {
                restoredAsForeign = false
            }
            return true
        }

        let removed = slots.removeLast()
        // Remove matching last base character from rawHistory
        if let baseIdx = rawHistory.lastIndex(where: { $0.role == .base }) {
            rawHistory.remove(at: baseIdx)
        } else if !rawHistory.isEmpty {
            rawHistory.removeLast()
        }
        // Clean up orphaned modifier/tone/dStroke metadata whose target no longer exists
        if removed.isDStroke || !slots.contains(where: { $0.isDStroke }) {
            rawHistory.removeAll(where: { $0.role == .dStroke })
        }
        if !hasAnyVowel() || !slots.contains(where: { $0.tone != .none }) {
            rawHistory.removeAll(where: { $0.role == .tone })
        }
        if removed.mod != .none && !slots.contains(where: { $0.mod != .none }) {
            rawHistory.removeAll(where: { $0.role == .mod })
        }

        if slots.isEmpty {
            reset()
            return true
        }
        rebalanceToneIfNeeded()
        lastRendered = render()
        return true
    }

    /// Called when Space finishes a word:
    /// 1) Applies macros (gõ tắt) if enabled.
    /// 2) Applies Laban-style smart typo & transposition autocorrect if enabled (never on foreign/English words).
    /// 3) Saves a snapshot of the committed word so pressing Backspace after Space lets the user add/fix tones!
    func processWordCommit() -> (backspaces: Int, text: String)? {
        if lastRendered.isEmpty {
            if var snap = lastCommitted {
                snap.trailingSpaces += 1
                lastCommitted = snap
            }
            return nil
        }

        let original = lastRendered
        let wasForeign = restoredAsForeign
        var replacement: (backspaces: Int, text: String)? = nil

        // 1. User macros (gõ tắt) — works even for consonant-only shortcuts like "vn", "dc", "bt", "ntn"
        if macrosEnabled {
            let key = original.lowercased()
            if let expansion = macros[key] {
                replacement = (original.count, matchCapitalization(from: original, to: expansion))
            }
        }

        // 2. Laban-style smart typo & transposition autocorrect (Vietnamese words only!)
        if replacement == nil && smartAutoFix && !wasForeign {
            if let fixed = labanAutocorrect(word: original), fixed != original {
                replacement = (original.count, matchCapitalization(from: original, to: fixed))
            }
        }

        // Save snapshot reflecting the FINAL text displayed on screen before the Space
        if let rep = replacement {
            let finalSlots = parseRenderedWord(rep.text)
            let finalRaw = rep.text.map { RawEntry(char: $0, role: .base) }
            lastCommitted = CommittedSnapshot(
                slots: finalSlots,
                rawHistory: finalRaw,
                lastRendered: rep.text,
                restoredAsForeign: false,
                autoUpgradedUO: false,
                trailingSpaces: 1
            )
        } else {
            lastCommitted = CommittedSnapshot(
                slots: slots,
                rawHistory: rawHistory,
                lastRendered: original,
                restoredAsForeign: wasForeign,
                autoUpgradedUO: autoUpgradedUO,
                trailingSpaces: 1
            )
        }

        reset()
        return replacement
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

    private func rawString() -> String {
        String(rawHistory.map(\.char))
    }

    /// Restores the word to plain literal characters and resyncs slots + rawHistory + lastRendered
    /// so subsequent keystrokes and Backspaces NEVER desync.
    private func switchToForeign(prevRendered: String, typedChar: Character) -> (backspaces: Int, text: String)? {
        restoredAsForeign = true
        let rawStr = rawString()
        slots = rawHistory.map { entry in
            let lower = Character(String(entry.char).lowercased())
            let isUpper = String(entry.char) != String(entry.char).lowercased()
            return CharSlot(base: lower, isUpper: isUpper)
        }
        rawHistory = rawHistory.map { RawEntry(char: $0.char, role: .base) }
        lastRendered = rawStr
        return computeDiff(from: prevRendered, to: rawStr, typedChar: typedChar)
    }

    private func canAcceptVietnameseToneKey() -> Bool {
        guard !slots.isEmpty, hasAnyVowel() else { return false }
        // Only apply tone keys when the current prefix is a valid Vietnamese syllable structure
        // (prevents "logs" -> "lóg", "dark" -> "dảk", "dash" -> "dáh", while allowing "dduwowccj" -> "được")
        return isValidVietnameseStructure(allowTranspositionG: false, allowDoubleCoda: true)
    }

    /// Processes an ASCII letter or VNI digit.
    /// Returns `(backspacesToSend, replacementText)` if the screen text needs updating, or `nil` to pass through.
    func processLetter(_ ch: Character) -> (backspaces: Int, text: String)? {
        let lower = Character(String(ch).lowercased())
        let isUpper = String(ch) != String(ch).lowercased()

        guard let ascii = lower.asciiValue else {
            resetAll()
            return nil
        }

        let isLetter = (ascii >= 97 && ascii <= 122)
        let isVNIDigit = (inputMethod == .vni && ascii >= 48 && ascii <= 57)

        guard isLetter || isVNIDigit else {
            resetAll()
            return nil
        }

        // Typing a new word after Space discards the previous word snapshot
        lastCommitted = nil

        // If this word was already detected as English/foreign (e.g. "dashboard", "vnexpress", "google"),
        // pass through raw characters directly with zero modification.
        if restoredAsForeign {
            rawHistory.append(RawEntry(char: ch, role: .base))
            slots.append(CharSlot(base: lower, isUpper: isUpper))
            lastRendered.append(ch)
            return nil
        }

        let prevRendered = lastRendered
        var role: RawRole = .base
        var modified = false

        if inputMethod == .telex {
            // 1. Tone keys: s, f, r, x, j, z
            if let tone = telexToneForKey(lower), !slots.isEmpty, hasAnyVowel() {
                if currentTone() == tone && tone != .none {
                    // Double tone key undo (e.g. "das" + "s" -> "das"):
                    // remove the previous consumed tone key so rawHistory NEVER gets a phantom double "ss"/"xx"!
                    clearTones()
                    rawHistory.removeAll(where: { $0.role == .tone })
                    modified = false
                } else if canAcceptVietnameseToneKey(), applyTone(tone) {
                    if tone == .none {
                        // 'z'/'0' explicitly removes tone
                        rawHistory.removeAll(where: { $0.role == .tone })
                    } else {
                        // Different tone key (e.g. "expr" replacing 'x' with 'r', "safar" replacing 'f' with 'r'):
                        // demote the old tone entry to .base instead of deleting it so English auto-restore preserves every letter!
                        for i in rawHistory.indices where rawHistory[i].role == .tone {
                            rawHistory[i].role = .base
                        }
                        role = .tone
                    }
                    modified = true
                }
            }
            // 2. dd -> đ (only at onset/final position when structure is still valid)
            if !modified && lower == "d" {
                let dOutcome = applyDStrokeWithStatus()
                if dOutcome == .applied {
                    role = .dStroke
                    modified = true
                } else if dOutcome == .undone {
                    rawHistory.removeAll(where: { $0.role == .dStroke })
                }
            }
            // 3. Circumflex: aa -> â, ee -> ê, oo -> ô (preserves existing tone: choxo -> chỗ)
            if !modified && (lower == "a" || lower == "e" || lower == "o") {
                let cOutcome = applyCircumflexWithStatus(for: lower)
                if cOutcome == .applied {
                    role = .mod
                    modified = true
                } else if cOutcome == .undone {
                    if let idx = rawHistory.lastIndex(where: { $0.role == .mod && Character(String($0.char).lowercased()) == lower }) {
                        rawHistory.remove(at: idx)
                    }
                }
            }
            // 4. w -> ă, ơ, ư, ươ
            if !modified && lower == "w" {
                let wOutcome = applyWModifierWithStatus()
                if wOutcome == .applied {
                    role = .mod
                    modified = true
                } else if wOutcome == .undone {
                    if let idx = rawHistory.lastIndex(where: { $0.role == .mod && Character(String($0.char).lowercased()) == "w" }) {
                        rawHistory.remove(at: idx)
                    }
                }
            }
        } else {
            // VNI input method
            if let tone = vniToneForKey(lower), !slots.isEmpty, hasAnyVowel() {
                if currentTone() == tone && tone != .none {
                    clearTones()
                    rawHistory.removeAll(where: { $0.role == .tone })
                    modified = false
                } else if canAcceptVietnameseToneKey(), applyTone(tone) {
                    if tone == .none {
                        // 'z'/'0' explicitly removes tone
                        rawHistory.removeAll(where: { $0.role == .tone })
                    } else {
                        // Different tone key (e.g. "expr" replacing 'x' with 'r', "safar" replacing 'f' with 'r'):
                        // demote the old tone entry to .base instead of deleting it so English auto-restore preserves every letter!
                        for i in rawHistory.indices where rawHistory[i].role == .tone {
                            rawHistory[i].role = .base
                        }
                        role = .tone
                    }
                    modified = true
                }
            }
            if !modified && lower == "9" {
                let dOutcome = applyDStrokeWithStatus()
                if dOutcome == .applied {
                    role = .dStroke
                    modified = true
                } else if dOutcome == .undone {
                    rawHistory.removeAll(where: { $0.role == .dStroke })
                }
            }
            if !modified && lower == "6" {
                let cOutcome = applyVNICircumflexWithStatus()
                if cOutcome == .applied { role = .mod; modified = true }
                else if cOutcome == .undone {
                    if let idx = rawHistory.lastIndex(where: { $0.role == .mod && $0.char == "6" }) { rawHistory.remove(at: idx) }
                }
            }
            if !modified && lower == "7" {
                let hOutcome = applyVNIHornWithStatus()
                if hOutcome == .applied { role = .mod; modified = true }
                else if hOutcome == .undone {
                    if let idx = rawHistory.lastIndex(where: { $0.role == .mod && $0.char == "7" }) { rawHistory.remove(at: idx) }
                }
            }
            if !modified && lower == "8" {
                let bOutcome = applyVNIBreveWithStatus()
                if bOutcome == .applied { role = .mod; modified = true }
                else if bOutcome == .undone {
                    if let idx = rawHistory.lastIndex(where: { $0.role == .mod && $0.char == "8" }) { rawHistory.remove(at: idx) }
                }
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

        rawHistory.append(RawEntry(char: ch, role: role))

        // Real-time Vietnamese phonotactic check:
        // Immediately restore English words the instant they violate Vietnamese onset, vowel, or coda rules
        // (e.g. "vn" in vnexpress, "ah" in Dashboard, "pr" in express, "cl" in class, "st" in status, "ơe" in power).
        if smartAutoFix && !isValidVietnameseStructure() {
            return switchToForeign(prevRendered: prevRendered, typedChar: ch)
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

    // MARK: - Phonotactic Validation (Vietnamese vs English/Foreign)

    private func hasVietnameseMark() -> Bool {
        slots.contains { $0.mod != .none || $0.tone != .none || $0.isDStroke }
    }

    private func isForeignBaseChar(_ c: Character) -> Bool {
        c == "f" || c == "j" || c == "w" || c == "z"
    }

    /// Validates whether `slots` is a valid Vietnamese syllable or valid in-progress prefix.
    /// Rejects English onsets ("vn", "st", "cl", "sh", "pr"...), invalid codas ("ah", "hb", "pr", "v", "k", "r", "s"...),
    /// impossible vowel transitions ("ơe", "ei", "ă*", "âi"...), and Vowel-Consonant-Vowel ("google", "laban", "macos").
    private func isValidVietnameseStructure(allowTranspositionG: Bool = true, allowDoubleCoda: Bool = true) -> Bool {
        guard !slots.isEmpty else { return true }

        // 1. No foreign base letters anywhere
        for s in slots {
            if isForeignBaseChar(s.base) { return false }
        }

        // 2. Split into: onset | vowelCluster | coda
        guard let firstVowelIdx = slots.firstIndex(where: { isVowel($0.base) }) else {
            // Consonant-only prefix so far -> validate onset!
            return isValidOnsetPrefix(slots)
        }

        let onsetSlots = Array(slots[0..<firstVowelIdx])
        if !onsetSlots.isEmpty && !isValidOnsetPrefix(onsetSlots) {
            return false
        }

        // Collect vowel cluster; reject Vowel -> Consonant -> Vowel (impossible in 1 Vietnamese syllable)
        var idx = firstVowelIdx
        var vowelEndIdx = firstVowelIdx
        while idx < slots.count && isVowel(slots[idx].base) {
            vowelEndIdx = idx
            idx += 1
        }
        let codaSlots = Array(slots[(vowelEndIdx + 1)...])
        if codaSlots.contains(where: { isVowel($0.base) }) {
            return false
        }

        // 3. Validate vowel cluster transitions (ignore leading 'u' in "qu" and 'i' in "gi")
        var vStart = firstVowelIdx
        if vowelEndIdx > firstVowelIdx {
            if firstVowelIdx > 0 && slots[firstVowelIdx - 1].base == "q" && slots[firstVowelIdx].base == "u" {
                vStart += 1
            } else if firstVowelIdx > 0 && slots[firstVowelIdx - 1].base == "g" && slots[firstVowelIdx].base == "i" {
                vStart += 1
            }
        }
        if vowelEndIdx > vStart {
            for i in vStart..<vowelEndIdx {
                let a = slots[i]
                let b = slots[i + 1]
                // Reject "ei" (e.g. "design", "being", "receive", "height") — does not exist in Vietnamese
                if a.base == "e" && a.mod == .none && b.base == "i" { return false }
                // Reject impossible modded vowel continuations (e.g. "power" -> "pơe", "lower" -> "lơe")
                switch (a.base, a.mod) {
                case ("a", .breve): return false
                case ("a", .circumflex): if b.base != "u" && b.base != "y" { return false }
                case ("e", .circumflex): if b.base != "u" { return false }
                case ("o", .circumflex): if b.base != "i" { return false }
                case ("o", .horn): if b.base != "i" { return false }
                case ("u", .horn): if b.base != "a" && b.base != "i" && b.base != "o" && b.base != "u" { return false }
                default: break
                }
            }
        }

        // 4. Validate coda (consonants after vowel cluster)
        if !codaSlots.isEmpty {
            let codaStr = String(codaSlots.map(\.base))
            let validCodas: Set<String> = ["c", "ch", "m", "n", "ng", "nh", "p", "t"]
            if validCodas.contains(codaStr) {
                return true
            }
            // Allow narrow Laban-style transposition patterns ONLY when the word already has a Vietnamese mark
            if smartAutoFix && hasVietnameseMark() {
                if allowTranspositionG && (codaStr == "g" || codaStr == "gn") {
                    return true // e.g. "khoogn" -> "không", "nhuwgn" -> "nhưng"
                }
                if allowDoubleCoda && codaStr.count == 2 && codaSlots[0].base == codaSlots[1].base && isValidCodaChar(codaSlots[0].base) {
                    return true // e.g. "dduwowccj" -> "được"
                }
            }
            return false
        }

        return true
    }

    private func isValidOnsetPrefix(_ onsetSlots: [CharSlot]) -> Bool {
        if onsetSlots.isEmpty { return true }
        let str = String(onsetSlots.map(\.base))
        if onsetSlots.count == 1 {
            return !isForeignBaseChar(onsetSlots[0].base)
        }
        if onsetSlots.count == 2 {
            // Allow Laban typo "đn..." (e.g. "đnag" -> "đang") when explicitly typed with dd -> đ
            if onsetSlots[0].isDStroke && onsetSlots[1].base == "n" {
                return true
            }
            let valid2: Set<String> = ["ch", "gh", "kh", "ng", "nh", "ph", "th", "tr"]
            return valid2.contains(str)
        }
        if onsetSlots.count == 3 {
            return str == "ngh"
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

    private enum ModOutcome {
        case ignored
        case applied
        case undone
    }

    private func applyDStrokeWithStatus() -> ModOutcome {
        guard let idx = slots.lastIndex(where: { $0.base == "d" }) else { return .ignored }
        if idx == 0 || idx == slots.count - 1 {
            if slots[idx].isDStroke {
                slots[idx].isDStroke = false
                return .undone
            } else {
                slots[idx].isDStroke = true
                return .applied
            }
        }
        return .ignored
    }

    private func isValidCodaChar(_ c: Character) -> Bool {
        c == "c" || c == "h" || c == "m" || c == "n" || c == "g" || c == "p" || c == "t"
    }

    private func applyCircumflexWithStatus(for vowel: Character) -> ModOutcome {
        guard let idx = slots.lastIndex(where: { $0.base == vowel }) else { return .ignored }
        // During normal forward typing, only merge vowels within the same vowel cluster
        // (so English words like "express", "data", "manage", "banana", "photo" never get mangled).
        // When the user just Backspaced after Space to fix a missing mark (e.g. "hien <ej" -> "hiện",
        // "viec <ej" -> "việc", "van <ax" -> "vẫn", "dau <as" -> "dấu"), allow jumping over valid codas!
        for i in (idx + 1)..<slots.count {
            let b = slots[i].base
            if !isVowel(b) {
                if editingRestoredWord && isValidCodaChar(b) {
                    continue
                }
                return .ignored
            }
        }
        if slots[idx].mod == .circumflex {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return .undone
        }
        if slots[idx].mod == .none {
            slots[idx].mod = .circumflex
            rebalanceToneIfNeeded()
            return .applied
        }
        return .ignored
    }

    private func applyVNICircumflexWithStatus() -> ModOutcome {
        guard let idx = slots.lastIndex(where: { $0.base == "a" || $0.base == "e" || $0.base == "o" }) else { return .ignored }
        if slots[idx].mod == .circumflex {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return .undone
        }
        slots[idx].mod = .circumflex
        rebalanceToneIfNeeded()
        return .applied
    }

    private func applyVNIHornWithStatus() -> ModOutcome {
        if slots.count >= 2 {
            for i in stride(from: slots.count - 2, through: 0, by: -1) {
                if slots[i].base == "u" && slots[i + 1].base == "o" {
                    if slots[i].mod == .horn && slots[i + 1].mod == .horn {
                        if autoUpgradedUO {
                            autoUpgradedUO = false
                            return .applied
                        }
                        slots[i].mod = .none
                        slots[i + 1].mod = .none
                        return .undone
                    }
                    slots[i].mod = .horn
                    slots[i + 1].mod = .horn
                    rebalanceToneIfNeeded()
                    return .applied
                }
            }
        }
        guard let idx = slots.lastIndex(where: { $0.base == "o" || $0.base == "u" }) else { return .ignored }
        if slots[idx].mod == .horn {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return .undone
        }
        slots[idx].mod = .horn
        rebalanceToneIfNeeded()
        return .applied
    }

    private func applyVNIBreveWithStatus() -> ModOutcome {
        guard let idx = slots.lastIndex(where: { $0.base == "a" }) else { return .ignored }
        if slots[idx].mod == .breve {
            slots[idx].mod = .none
            rebalanceToneIfNeeded()
            return .undone
        }
        slots[idx].mod = .breve
        rebalanceToneIfNeeded()
        return .applied
    }

    private func applyWModifierWithStatus() -> ModOutcome {
        if slots.count >= 2 {
            for i in stride(from: slots.count - 2, through: 0, by: -1) {
                if slots[i].base == "u" && slots[i + 1].base == "o" {
                    if slots[i].mod == .horn && slots[i + 1].mod == .horn {
                        if autoUpgradedUO {
                            autoUpgradedUO = false
                            return .applied
                        }
                        slots[i].mod = .none
                        slots[i + 1].mod = .none
                        return .undone
                    }
                    if slots[i].mod == .none || slots[i + 1].mod == .none {
                        slots[i].mod = .horn
                        slots[i + 1].mod = .horn
                        rebalanceToneIfNeeded()
                        return .applied
                    }
                }
            }
        }

        // Special case: "ua" (not preceded by 'q', e.g. "chua", "mua", "cua", "sua", "lua") + 'w' -> "ưa"
        // because "uă" does not exist in Vietnamese!
        if slots.count >= 2 {
            for i in stride(from: slots.count - 2, through: 0, by: -1) {
                if slots[i].base == "u" && slots[i + 1].base == "a" && slots[i + 1].mod == .none {
                    let isQu = (i > 0 && slots[i - 1].base == "q")
                    if !isQu {
                        if slots[i].mod == .horn {
                            slots[i].mod = .none
                            rebalanceToneIfNeeded()
                            return .undone
                        }
                        if slots[i].mod == .none {
                            slots[i].mod = .horn
                            rebalanceToneIfNeeded()
                            return .applied
                        }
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
                return .undone
            }
            if slots[idx].mod == .none {
                slots[idx].mod = targetMod
                rebalanceToneIfNeeded()
                return .applied
            }
        }

        // Only convert 'w' to 'ư' when modifying a preceding vowel (a/o/u);
        // keep leading/standalone 'w' literal so "website", "www", "windows", "word" always type cleanly!
        return .ignored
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
        let table = Self.vowelTables.first(where: { $0.base == s.base && $0.mod == s.mod })?.chars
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
    private let syntheticSource = CGEventSource(stateID: .privateState)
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
        set { stateLock.lock(); engine.inputMethod = newValue; engine.resetAll(); stateLock.unlock() }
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
            self?.engine.resetAll()
            self?.stateLock.unlock()
        }

        // Passive, read-only mouse monitor (NEVER intercepts or blocks mouse clicks!)
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.stateLock.lock()
            self?.engine.resetAll()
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
                callback: { proxy, type, event, userInfo -> Unmanaged<CGEvent>? in
                    guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
                    let mgr = Unmanaged<VietnameseIMEManager>.fromOpaque(userInfo).takeUnretainedValue()
                    return mgr.handleEvent(proxy: proxy, type: type, event: event)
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
        engine.resetAll()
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
        engine.resetAll()
        stateLock.unlock()

        let cb = onModeChanged
        DispatchQueue.main.async {
            cb?(mode)
        }
        return mode
    }

    private func handleEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            NSLog("[GODA.KiT IME] Event tap disabled (%d) — re-enabling and resetting buffer", type.rawValue)
            stateLock.lock()
            engine.resetAll()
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
            engine.resetAll()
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
                sendReplacement(proxy: proxy, backspaces: commit.backspaces, text: commit.text + " ")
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
            engine.resetAll()
            stateLock.unlock()
            return Unmanaged.passUnretained(event)
        }

        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        guard length == 1, let scalar = UnicodeScalar(chars[0]) else {
            stateLock.lock()
            engine.resetAll()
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

        sendReplacement(proxy: proxy, backspaces: result.backspaces, text: result.text)
        return nil
    }

    /// Battle-tested hybrid replacement injection for macOS (AppKit + WKWebView + Chromium/Electron):
    /// - Reuses ONE private CGEventSource and clears flags + autorepeat so Shift/CapsLock never leaks
    /// - Injects via `tapPostEvent(proxy)` for strict FIFO ordering (prevents next fast keystroke from overtaking replacement)
    /// - Adds short calibrated micro-delays (Delete -> 3.5–5ms -> 1 Unicode char/event with 0.7ms gap) so
    ///   WKWebView/Electron/Chromium finish applying the Delete before receiving accented Unicode (fixes `vafo -> vo`, `thafnh -> thnh`)
    /// - Uses real `kVK_Space` keyCode for trailing spaces in macro/autocorrect commits
    private func sendReplacement(proxy: CGEventTapProxy, backspaces: Int, text: String) {
        let src = syntheticSource

        let postEvent: (CGEvent) -> Void = { ev in
            ev.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
            ev.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
            ev.flags = []
            ev.tapPostEvent(proxy)
        }

        for i in 0..<backspaces {
            if let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Delete), keyDown: true),
               let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Delete), keyDown: false) {
                postEvent(down)
                usleep(120)
                postEvent(up)
                if i + 1 < backspaces {
                    usleep(450)
                }
            }
        }

        // Critical sync gap so WKWebView (GODA Chat) & Electron/Chromium (Antigravity IDE, Chrome, Zalo)
        // commit the Delete DOM mutation before receiving the replacement Unicode character!
        if backspaces > 0 && !text.isEmpty {
            let syncDelay: useconds_t = (backspaces >= 2) ? 5000 : 3500
            usleep(syncDelay)
        }

        // Send 1 scalar (BMP char or surrogate pair) per keyDown/keyUp pair.
        // CRITICAL: Use unassigned dummy virtualKey `0x7F` (NOT `0x00` == `kVK_ANSI_A`!)
        // so fast key rollover when 'a' is physically held down (e.g. `vafo`, `nafy`, `thafnh`, `kiaf`)
        // never collides with `kVK_ANSI_A` and drops the accented character!
        let unicodeDummyKey: CGKeyCode = 0x7F
        let scalars = Array(text)
        for (idx, ch) in scalars.enumerated() {
            if ch == " " {
                if let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Space), keyDown: true),
                   let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_Space), keyDown: false) {
                    postEvent(down)
                    usleep(120)
                    postEvent(up)
                }
            } else {
                let units = Array(String(ch).utf16)
                if let down = CGEvent(keyboardEventSource: src, virtualKey: unicodeDummyKey, keyDown: true),
                   let up = CGEvent(keyboardEventSource: src, virtualKey: unicodeDummyKey, keyDown: false) {
                    down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                    postEvent(down)
                    usleep(120)
                    postEvent(up)
                }
            }
            if idx + 1 < scalars.count {
                usleep(650)
            }
        }
    }
}
