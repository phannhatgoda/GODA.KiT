import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

// MARK: - Telex Vietnamese Composition Engine

final class TelexEngine {
    enum Tone: Int {
        case none = 0, acute = 1, grave = 2, hook = 3, tilde = 4, dot = 5
    }

    enum VowelMod: Int {
        case none = 0, circumflex = 1, breve = 2, horn = 3
    }

    private struct CharSlot {
        var base: Character      // lowercase ASCII base letter (a-z)
        var isUpper: Bool
        var mod: VowelMod = .none
        var tone: Tone = .none
        var isDStroke: Bool = false
    }

    private var slots: [CharSlot] = []
    private var lastRendered: String = ""
    private var rawHistory: [Character] = []

    var currentOutput: String { lastRendered }

    func reset() {
        slots.removeAll(keepingCapacity: true)
        rawHistory.removeAll(keepingCapacity: true)
        lastRendered = ""
    }

    /// Handles Backspace cleanly without locking out Vietnamese composition
    func handleBackspace() -> Bool {
        guard !slots.isEmpty else { return false }
        slots.removeLast()
        if !rawHistory.isEmpty { rawHistory.removeLast() }
        // Re-place tone if a tone still exists on remaining vowels
        rebalanceToneIfNeeded()
        lastRendered = render()
        return true
    }

    /// Processes an ASCII letter. Returns `(backspacesToSend, replacementText)` if the screen text needs updating,
    /// or `nil` if the keystroke should pass through normally as-is.
    func processLetter(_ ch: Character) -> (backspaces: Int, text: String)? {
        let lower = Character(String(ch).lowercased())
        let isUpper = String(ch) != String(ch).lowercased()

        // Only handle ASCII letters a-z
        guard let ascii = lower.asciiValue, ascii >= 97 && ascii <= 122 else {
            reset()
            return nil
        }

        let prevRendered = lastRendered
        var modified = false

        // 1. Check tone keys: s, f, r, x, j, z
        if let tone = toneForKey(lower), !slots.isEmpty, hasAnyVowel() {
            if applyTone(tone) {
                modified = true
            }
        }

        // 2. Check 'd' -> 'đ' (dd -> đ, đd -> dd)
        if !modified && lower == "d" {
            if applyDStroke() {
                modified = true
            }
        }

        // 3. Check circumflex vowel doubling: aa -> â, ee -> ê, oo -> ô
        //    Works even when tone was ALREADY placed earlier (e.g. ch + o + x -> chõ, + o -> chỗ!)
        if !modified && (lower == "a" || lower == "e" || lower == "o") {
            if applyCircumflex(for: lower) {
                modified = true
            }
        }

        // 4. Check 'w' -> ă, ơ, ư (and standalone w -> ư, uow -> ươ)
        if !modified && lower == "w" {
            if applyWModifier(isUpper: isUpper) {
                modified = true
            }
        }

        // 5. If not consumed as a modifier, append as normal character
        if !modified {
            slots.append(CharSlot(base: lower, isUpper: isUpper))
            // If we already have a tone in the word and a new vowel/consonant arrived (e.g. "hòa" -> "hoàn" or "tô" + "i" -> "tôi"),
            // rebalance tone position to the proper Vietnamese vowel!
            rebalanceToneIfNeeded()
        }

        rawHistory.append(ch)
        let newRendered = render()
        lastRendered = newRendered

        // If the new output is simply prevRendered + ch, let the OS handle it natively (zero synthetic events!)
        if newRendered == prevRendered + String(ch) {
            return nil
        }

        // Compute minimal common prefix so we send the fewest possible backspaces!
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

    // MARK: - Composition Helpers

    private func isVowel(_ c: Character) -> Bool {
        c == "a" || c == "e" || c == "i" || c == "o" || c == "u" || c == "y"
    }

    private func hasAnyVowel() -> Bool {
        slots.contains(where: { isVowel($0.base) })
    }

    private func toneForKey(_ c: Character) -> Tone? {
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
            // 'z' removes existing tone
            guard existing != .none else { return false }
            clearTones()
            return true
        }
        if existing == tone {
            // Typing the same tone key twice undoes the tone and inserts the literal letter
            clearTones()
            return false
        }
        guard let targetIdx = bestToneVowelIndex() else { return false }
        clearTones()
        slots[targetIdx].tone = tone
        return true
    }

    private func applyDStroke() -> Bool {
        // Find most recent 'd' in the current word (usually at index 0)
        guard let idx = slots.lastIndex(where: { $0.base == "d" }) else { return false }
        // Only allow dd when 'd' is at the start or immediately preceding
        if idx == 0 || idx == slots.count - 1 {
            if slots[idx].isDStroke {
                // Undo đ -> d and let literal 'd' be appended -> "dd"
                slots[idx].isDStroke = false
                return false
            } else {
                slots[idx].isDStroke = true
                return true
            }
        }
        return false
    }

    private func applyCircumflex(for vowel: Character) -> Bool {
        guard let idx = slots.lastIndex(where: { $0.base == vowel }) else { return false }
        if slots[idx].mod == .circumflex {
            // Undo circumflex (e.g. aaa -> aa, ooo -> oo)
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

    private func applyWModifier(isUpper: Bool) -> Bool {
        // Special case: "uo" + w -> "ươ"
        if slots.count >= 2 {
            for i in stride(from: slots.count - 2, through: 0, by: -1) {
                if slots[i].base == "u" && slots[i + 1].base == "o" {
                    if slots[i].mod == .horn && slots[i + 1].mod == .horn {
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

        // Single vowel a -> ă, o -> ơ, u -> ư
        if let idx = slots.lastIndex(where: { $0.base == "a" || $0.base == "o" || $0.base == "u" }) {
            let b = slots[idx].base
            let targetMod: VowelMod = (b == "a") ? .breve : .horn
            if slots[idx].mod == targetMod {
                // Undo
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

        // Standalone 'w' -> 'ư' (if word is empty or ends in consonant)
        if slots.isEmpty || !isVowel(slots.last!.base) {
            slots.append(CharSlot(base: "u", isUpper: isUpper, mod: .horn, tone: .none))
            return true
        }
        return false
    }

    /// Places the active tone on the linguistically correct Vietnamese vowel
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

        // Exclude leading 'u' in "qu..." and 'i' in "gi..." when followed by another vowel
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

        // Priority 1: Vowel with ê or ơ always takes the tone (e.g. tiên, nước, người)
        if let special = vowelIndices.first(where: {
            (slots[$0].base == "e" && slots[$0].mod == .circumflex) ||
            (slots[$0].base == "o" && slots[$0].mod == .horn)
        }) {
            return special
        }

        // Priority 2: Any vowel with circumflex/breve/horn (â, ă, ô, ư)
        if let modded = vowelIndices.last(where: { slots[$0].mod != .none }) {
            return modded
        }

        // Priority 3: Modern Vietnamese rule
        // If there is a trailing consonant after the last vowel, put tone on the second-to-last (or last) vowel
        let lastV = vowelIndices.last!
        let hasFinalConsonant = (lastV < slots.count - 1)
        if vowelIndices.count == 2 {
            let v0 = slots[vowelIndices[0]].base
            let v1 = slots[vowelIndices[1]].base
            if hasFinalConsonant {
                return vowelIndices[1]
            }
            // Open syllable: oa, oe, uy -> tone on 2nd vowel (hòa, khỏe, thủy); others (ai, ao, au, ay, ia, iu, oi, ui, ua, ưu) -> 1st vowel
            if (v0 == "o" && (v1 == "a" || v1 == "e")) || (v0 == "u" && v1 == "y") {
                return vowelIndices[1]
            }
            return vowelIndices[0]
        }

        // 3 vowels (e.g. oai, uya, uyê, ươi): middle vowel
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

// MARK: - CGEventTap Vietnamese IME Manager

final class VietnameseIMEManager: @unchecked Sendable {
    static let shared = VietnameseIMEManager()
    static let syntheticTag: Int64 = 0x474F4441 // 'GODA'

    private let engine = TelexEngine()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private(set) var isRunning = false
    private(set) var isVietnameseMode = true
    var onModeChanged: ((Bool) -> Void)?

    func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    @discardableResult
    func start(promptIfNeeded: Bool = true) -> Bool {
        guard !isRunning else { return true }
        guard hasAccessibilityPermission(prompt: promptIfNeeded) else { return false }

        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.rightMouseDown.rawValue)
        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, userInfo -> Unmanaged<CGEvent>? in
                guard let userInfo = userInfo else { return Unmanaged.passUnretained(event) }
                let mgr = Unmanaged<VietnameseIMEManager>.fromOpaque(userInfo).takeUnretainedValue()
                return mgr.handleEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            return false
        }

        eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        isRunning = true
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        isRunning = false
        engine.reset()
    }

    func toggleVietnameseMode() -> Bool {
        isVietnameseMode.toggle()
        engine.reset()
        onModeChanged?(isVietnameseMode)
        return isVietnameseMode
    }

    func setVietnameseMode(_ enabled: Bool) {
        isVietnameseMode = enabled
        engine.reset()
        onModeChanged?(isVietnameseMode)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        // Auto-recover immediately if macOS ever disables the tap on timeout!
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Ignore our own synthetic events
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticTag {
            return Unmanaged.passUnretained(event)
        }

        // Mouse clicks move cursor -> reset current word buffer
        if type == .leftMouseDown || type == .rightMouseDown {
            engine.reset()
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let flags = event.flags
        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))

        // Quick switch Vietnamese <-> English with Option+Z (⌥Z)
        if flags.contains(.maskAlternate) && !flags.contains(.maskCommand) && !flags.contains(.maskControl) && keyCode == UInt16(kVK_ANSI_Z) {
            _ = toggleVietnameseMode()
            return nil
        }

        guard isVietnameseMode else {
            return Unmanaged.passUnretained(event)
        }

        // Ignore Cmd / Ctrl / Opt shortcuts and reset buffer
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate) {
            engine.reset()
            return Unmanaged.passUnretained(event)
        }

        // Handle Backspace: update internal word buffer cleanly so retyping ALWAYS works!
        if keyCode == UInt16(kVK_Delete) {
            _ = engine.handleBackspace()
            return Unmanaged.passUnretained(event)
        }

        // Word-breaking keys (Space, Return, Tab, Esc, Arrows)
        let breakers: Set<UInt16> = [
            UInt16(kVK_Space), UInt16(kVK_Return), UInt16(kVK_ANSI_KeypadEnter),
            UInt16(kVK_Tab), UInt16(kVK_Escape),
            UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow), UInt16(kVK_UpArrow), UInt16(kVK_DownArrow)
        ]
        if breakers.contains(keyCode) {
            engine.reset()
            return Unmanaged.passUnretained(event)
        }

        // Extract typed Unicode character
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        event.keyboardGetUnicodeString(maxStringLength: 4, actualStringLength: &length, unicodeString: &chars)
        guard length == 1, let scalar = UnicodeScalar(chars[0]) else {
            engine.reset()
            return Unmanaged.passUnretained(event)
        }

        let ch = Character(scalar)
        guard let result = engine.processLetter(ch) else {
            return Unmanaged.passUnretained(event)
        }

        // Send synthetic backspaces + replacement Unicode string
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
