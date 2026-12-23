import Foundation
import IOKit.pwr_mgt

@MainActor
final class KeepAwakeManager {
    static let shared = KeepAwakeManager()

    private var assertionID: IOPMAssertionID = 0
    private(set) var isAwake: Bool = false

    func toggle() -> Bool {
        if isAwake {
            disable()
        } else {
            enable()
        }
        return isAwake
    }

    func enable() {
        guard !isAwake else { return }
        var id: IOPMAssertionID = 0
        let reason = "GODA.KiT Keep Awake" as CFString
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &id
        )
        if result == kIOReturnSuccess {
            assertionID = id
            isAwake = true
        }
    }

    func disable() {
        guard isAwake else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        isAwake = false
    }
}
