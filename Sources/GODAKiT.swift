import AppKit
import Carbon.HIToolbox
import Darwin
import Foundation

enum HotkeyPreset: Int, CaseIterable {
    case shiftCmd9 = 1
    case shiftCmd2 = 2
    case optCmdS = 3
    case ctrlShift4 = 4
    case disabled = 0

    var title: String {
        switch self {
        case .shiftCmd9: return "⇧⌘9 (Mặc định)"
        case .shiftCmd2: return "⇧⌘2"
        case .optCmdS: return "⌥⌘S"
        case .ctrlShift4: return "⌃⇧4"
        case .disabled: return "Tắt phím tắt"
        }
    }

    var shortLabel: String {
        switch self {
        case .shiftCmd9: return "⇧⌘9"
        case .shiftCmd2: return "⇧⌘2"
        case .optCmdS: return "⌥⌘S"
        case .ctrlShift4: return "⌃⇧4"
        case .disabled: return ""
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .shiftCmd9: return UInt32(kVK_ANSI_9)
        case .shiftCmd2: return UInt32(kVK_ANSI_2)
        case .optCmdS: return UInt32(kVK_ANSI_S)
        case .ctrlShift4: return UInt32(kVK_ANSI_4)
        case .disabled: return 0
        }
    }

    var carbonModifiers: UInt32 {
        switch self {
        case .shiftCmd9: return UInt32(cmdKey | shiftKey)
        case .shiftCmd2: return UInt32(cmdKey | shiftKey)
        case .optCmdS: return UInt32(cmdKey | optionKey)
        case .ctrlShift4: return UInt32(controlKey | shiftKey)
        case .disabled: return 0
        }
    }
}

@MainActor
final class GlobalHotkeyManager {
    static let shared = GlobalHotkeyManager()
    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var handler: (() -> Void)?

    func register(preset: HotkeyPreset, action: @escaping () -> Void) {
        unregister()
        guard preset != .disabled else { return }
        handler = action

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ -> OSStatus in
                Task { @MainActor in
                    GlobalHotkeyManager.shared.handler?()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        let hotKeyID = EventHotKeyID(signature: OSType(0x474F4441), id: 1) // 'GODA'
        RegisterEventHotKey(
            preset.keyCode,
            preset.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    func unregister() {
        if let hk = hotKeyRef {
            UnregisterEventHotKey(hk)
            hotKeyRef = nil
        }
        if let eh = eventHandlerRef {
            RemoveEventHandler(eh)
            eventHandlerRef = nil
        }
    }
}

struct SystemMetrics {
    let cpuTotal: Int
    let cpuUser: Int
    let cpuSystem: Int

    let ramUsedPct: Int
    let ramUsedBytes: UInt64
    let ramTotalBytes: UInt64
    let ramAppBytes: UInt64
    let ramWiredBytes: UInt64
    let ramCompressedBytes: UInt64
    let swapUsedBytes: UInt64
    let pressureLevel: Int

    let ssdUsedPct: Int
    let ssdFreeBytes: UInt64
    let ssdTotalBytes: UInt64
}

final class MetricsCollector {
    private var prevUser: UInt64 = 0
    private var prevSystem: UInt64 = 0
    private var prevIdle: UInt64 = 0
    private var prevNice: UInt64 = 0
    private var hasPrevCPU = false

    private var cachedSSD: (pct: Int, free: UInt64, total: UInt64) = (0, 0, 0)
    private var lastSSDCheck: Date = .distantPast

    func collect() -> SystemMetrics {
        let cpu = readCPU()
        let ram = readRAM()
        let ssd = readSSD()

        return SystemMetrics(
            cpuTotal: cpu.total,
            cpuUser: cpu.user,
            cpuSystem: cpu.system,
            ramUsedPct: ram.pct,
            ramUsedBytes: ram.used,
            ramTotalBytes: ram.total,
            ramAppBytes: ram.app,
            ramWiredBytes: ram.wired,
            ramCompressedBytes: ram.compressed,
            swapUsedBytes: ram.swapUsed,
            pressureLevel: ram.pressure,
            ssdUsedPct: ssd.pct,
            ssdFreeBytes: ssd.free,
            ssdTotalBytes: ssd.total
        )
    }

    private func readCPU() -> (total: Int, user: Int, system: Int) {
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var info = host_cpu_load_info_data_t()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, 0, 0) }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)

        defer {
            prevUser = user
            prevSystem = system
            prevIdle = idle
            prevNice = nice
            hasPrevCPU = true
        }

        guard hasPrevCPU else { return (0, 0, 0) }

        let dUser = user >= prevUser ? user - prevUser : 0
        let dSys = system >= prevSystem ? system - prevSystem : 0
        let dIdle = idle >= prevIdle ? idle - prevIdle : 0
        let dNice = nice >= prevNice ? nice - prevNice : 0
        let total = dUser + dSys + dIdle + dNice
        guard total > 0 else { return (0, 0, 0) }

        let userPct = Int(round(Double(dUser + dNice) * 100.0 / Double(total)))
        let sysPct = Int(round(Double(dSys) * 100.0 / Double(total)))
        let totalPct = min(100, userPct + sysPct)
        return (totalPct, userPct, sysPct)
    }

    private func readRAM() -> (
        pct: Int, used: UInt64, total: UInt64,
        app: UInt64, wired: UInt64, compressed: UInt64,
        swapUsed: UInt64, pressure: Int
    ) {
        let totalBytes = ProcessInfo.processInfo.physicalMemory
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let ps = UInt64(pageSize)

        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )
        var vmStats = vm_statistics64_data_t()
        let kr = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard kr == KERN_SUCCESS, totalBytes > 0 else {
            return (0, 0, totalBytes, 0, 0, 0, 0, 1)
        }

        let internalPages = UInt64(vmStats.internal_page_count)
        let purgeablePages = UInt64(vmStats.purgeable_count)
        let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0

        let appBytes = appPages * ps
        let wiredBytes = UInt64(vmStats.wire_count) * ps
        let compressedBytes = UInt64(vmStats.compressor_page_count) * ps
        let usedBytes = min(totalBytes, appBytes + wiredBytes + compressedBytes)
        let pct = Int(round(Double(usedBytes) * 100.0 / Double(totalBytes)))

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.stride
        let swapUsed: UInt64 = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 ? swap.xsu_used : 0

        var pressure: Int32 = 1
        var pressureSize = MemoryLayout<Int32>.stride
        _ = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &pressureSize, nil, 0)

        return (pct, usedBytes, totalBytes, appBytes, wiredBytes, compressedBytes, swapUsed, Int(pressure))
    }

    private func readSSD() -> (pct: Int, free: UInt64, total: UInt64) {
        let now = Date()
        if now.timeIntervalSince(lastSSDCheck) < 15, cachedSSD.total > 0 {
            return cachedSSD
        }
        lastSSDCheck = now

        let url = URL(fileURLWithPath: "/")
        if let vals = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
           let total = vals.volumeTotalCapacity, total > 0 {
            let totalU64 = UInt64(total)
            let availU64 = UInt64(max(0, vals.volumeAvailableCapacityForImportantUsage ?? 0))
            let usedU64 = totalU64 >= availU64 ? (totalU64 - availU64) : 0
            let pct = Int(round(Double(usedU64) * 100.0 / Double(totalU64)))
            cachedSSD = (pct, availU64, totalU64)
        }
        return cachedSSD
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var dropdownMenu: NSMenu!
    private let collector = MetricsCollector()
    private var timer: Timer?
    private var lastMetrics: SystemMetrics?

    private let appName = "GODA.KiT"
    private let appVersion = "1.8.16"
    private let repoURLString = "https://github.com/phannhatgoda/GODA.KiT"
    private let launchAgentLabel = "com.goda.kit"

    private let intervalKey = "RefreshIntervalSeconds"
    private let showScreenshotKey = "ShowScreenshotIcon"
    private let showAwakeKey = "ShowAwakeIcon"
    private let showSSDKey = "ShowSSD"
    private let showRAMKey = "ShowRAM"
    private let showCPUKey = "ShowCPU"
    private let hotkeyKey = "ScreenshotHotkeyPreset"
    private let imeEnabledKey = "VietnameseIMEEnabled"
    private let imeMethodKey = "VietnameseIMEMethod"
    private let imeToneKey = "VietnameseIMEToneStyle"
    private let imeAutoFixKey = "VietnameseIMEAutoFix"
    private let imeMacrosKey = "VietnameseIMEMacrosEnabled"
    private let imeAdaptiveKey = "VietnameseIMEAdaptiveLearningEnabled"
    private let imeExcludedAppsKey = "VietnameseIMEExcludedApps"

    private var screenshotXRange: ClosedRange<CGFloat>?
    private var imeBadgeXRange: ClosedRange<CGFloat>?
    private var awakeXRange: ClosedRange<CGFloat>?
    private var lastImageWidth: CGFloat = 0

    private var imeParentItem: NSMenuItem!
    private var imeEnableItem: NSMenuItem!
    private var imeGrantPermissionItem: NSMenuItem!
    private var imeSwitchModeItem: NSMenuItem!
    private var imePermissionTimer: Timer?
    private var imePermissionPollsLeft = 0
    private var imeExcludeFrontAppItem: NSMenuItem!
    private var imeMethodItems: [InputMethodType: NSMenuItem] = [:]
    private var imeToneItems: [TonePlacementStyle: NSMenuItem] = [:]
    private var imeAutoFixItem: NSMenuItem!
    private var imeMacrosToggleItem: NSMenuItem!
    private var imeAdaptiveToggleItem: NSMenuItem!
    private var imeAdaptiveStatsItem: NSMenuItem!
    private var clipboardMenu: NSMenu!
    private var keepAwakeMenuItem: NSMenuItem!
    private var captureMenuItem: NSMenuItem!
    private var hotkeyItems: [HotkeyPreset: NSMenuItem] = [:]

    private let ssdItem = NSMenuItem(title: "SSD: ...", action: nil, keyEquivalent: "")
    private let ramItem = NSMenuItem(title: "RAM: ...", action: nil, keyEquivalent: "")
    private let ramDetailItem = NSMenuItem(title: "   ...", action: nil, keyEquivalent: "")
    private let swapItem = NSMenuItem(title: "   Swap: ...", action: nil, keyEquivalent: "")
    private let cpuItem = NSMenuItem(title: "CPU: ...", action: nil, keyEquivalent: "")

    private var toggleScreenshotIconItem: NSMenuItem!
    private var toggleAwakeIconItem: NSMenuItem!
    private var toggleSSDItem: NSMenuItem!
    private var toggleRAMItem: NSMenuItem!
    private var toggleCPUItem: NSMenuItem!
    private var intervalItems: [Int: NSMenuItem] = [:]
    private var launchAtLoginItem: NSMenuItem!

    private var refreshInterval: Int {
        get {
            let saved = UserDefaults.standard.integer(forKey: intervalKey)
            return [2, 3, 5].contains(saved) ? saved : 3
        }
        set {
            UserDefaults.standard.set(newValue, forKey: intervalKey)
            updateIntervalCheckmarks()
            scheduleTimer()
        }
    }

    private var showScreenshotIcon: Bool {
        get { UserDefaults.standard.object(forKey: showScreenshotKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showScreenshotKey) }
    }

    private var showAwakeIcon: Bool {
        get { UserDefaults.standard.object(forKey: showAwakeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showAwakeKey) }
    }

    private var showSSD: Bool {
        get { UserDefaults.standard.object(forKey: showSSDKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showSSDKey) }
    }

    private var showRAM: Bool {
        get { UserDefaults.standard.object(forKey: showRAMKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showRAMKey) }
    }

    private var showCPU: Bool {
        get { UserDefaults.standard.object(forKey: showCPUKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: showCPUKey) }
    }

    private var hotkeyPreset: HotkeyPreset {
        get {
            if UserDefaults.standard.object(forKey: hotkeyKey) == nil {
                return .shiftCmd9
            }
            return HotkeyPreset(rawValue: UserDefaults.standard.integer(forKey: hotkeyKey)) ?? .shiftCmd9
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: hotkeyKey)
            applyHotkey()
            updateHotkeyCheckmarks()
        }
    }

    private var imeEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: imeEnabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: imeEnabledKey) }
    }

    private func loadIMESettings() {
        let defaults = UserDefaults.standard
        let method = InputMethodType(rawValue: defaults.integer(forKey: imeMethodKey)) ?? .telex
        let tone = TonePlacementStyle(rawValue: defaults.integer(forKey: imeToneKey)) ?? .modern
        let autoFix = defaults.object(forKey: imeAutoFixKey) as? Bool ?? true
        let macrosOn = defaults.object(forKey: imeMacrosKey) as? Bool ?? true
        let adaptiveOn = defaults.object(forKey: imeAdaptiveKey) as? Bool ?? true
        let excluded = Set(defaults.stringArray(forKey: imeExcludedAppsKey) ?? [])

        let ime = VietnameseIMEManager.shared
        ime.inputMethod = method
        ime.toneStyle = tone
        ime.smartAutoFix = autoFix
        ime.macrosEnabled = macrosOn
        ime.adaptiveLearningEnabled = adaptiveOn
        ime.excludedBundleIDs = excluded
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleStatusBarClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        loadIMESettings()
        setupMenu()
        applyHotkey()

        VietnameseIMEManager.shared.onModeChanged = { [weak self] _ in
            Task { @MainActor in
                self?.updateIMEMenuItems()
                if let m = self?.lastMetrics {
                    self?.refreshStatusBarImage(with: m)
                }
            }
        }
        if imeEnabled {
            if !VietnameseIMEManager.shared.start() {
                // Keep imeEnabled = true so every reinstall/update automatically re-requests permission
                // and auto-starts the Vietnamese IME the instant permission is granted!
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.requestAccessibilityPermissionAndAutoStart()
                }
            }
            updateIMEMenuItems()
        }

        _ = collector.collect() // prime CPU delta
        updateUI()
        scheduleTimer()

        // Silent 24h check for newer GitHub releases
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
            UpdateManager.shared.checkSilentlyIfDue()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        KeepAwakeManager.shared.disable()
        GlobalHotkeyManager.shared.unregister()
        VietnameseIMEManager.shared.stop()
        AdaptiveLearner.shared.flushNow()
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            // Convert global mouse screen coordinates -> button local coordinates accurately
            let localX: CGFloat
            if let win = sender.window {
                let winPt = win.convertPoint(fromScreen: NSEvent.mouseLocation)
                localX = sender.convert(winPt, from: nil).x
            } else {
                localX = sender.convert(event.locationInWindow, from: nil).x
            }
            // Account for centered image inset inside NSStatusBarButton
            let imgOriginX = max(0, (sender.bounds.width - lastImageWidth) / 2.0)
            let imgX = localX - imgOriginX

            if let r = screenshotXRange, r.contains(imgX) {
                ScreenshotManager.shared.startCapture()
            } else if let r = imeBadgeXRange, r.contains(imgX) {
                _ = VietnameseIMEManager.shared.toggleVietnameseMode()
            } else {
                toggleKeepAwake()
            }
        } else {
            updateIMEMenuItems()
            rebuildClipboardMenu()
            statusItem.menu = dropdownMenu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        }
    }

    private func setupMenu() {
        let menu = NSMenu()

        // Screenshot quick action at very top
        captureMenuItem = NSMenuItem(title: "Chụp màn hình", action: #selector(triggerScreenshotFromMenu), keyEquivalent: "")
        captureMenuItem.target = self
        menu.addItem(captureMenuItem)

        // Keep Awake quick action
        keepAwakeMenuItem = NSMenuItem(title: "Giữ máy luôn thức: TẮT (Chạm 2 ngón)", action: #selector(toggleKeepAwake), keyEquivalent: "")
        keepAwakeMenuItem.target = self
        menu.addItem(keepAwakeMenuItem)

        // Vietnamese IME rich submenu
        let imeMenu = NSMenu()

        imeEnableItem = NSMenuItem(title: "Bật bộ gõ Tiếng Việt", action: #selector(toggleIMEEnabled), keyEquivalent: "")
        imeEnableItem.target = self
        imeMenu.addItem(imeEnableItem)

        imeGrantPermissionItem = NSMenuItem(title: "Cấp quyền gõ Tiếng Việt (Mở Cài đặt)...", action: #selector(openAccessibilitySettings), keyEquivalent: "")
        imeGrantPermissionItem.target = self
        imeGrantPermissionItem.isHidden = true
        imeMenu.addItem(imeGrantPermissionItem)

        imeSwitchModeItem = NSMenuItem(title: "Tiếng Việt  (⌥Z)", action: #selector(switchIMEMode), keyEquivalent: "")
        imeSwitchModeItem.target = self
        imeMenu.addItem(imeSwitchModeItem)

        imeExcludeFrontAppItem = NSMenuItem(title: "Tắt bộ gõ cho ứng dụng hiện tại", action: #selector(toggleExcludeFrontmostApp), keyEquivalent: "")
        imeExcludeFrontAppItem.target = self
        imeMenu.addItem(imeExcludeFrontAppItem)

        imeMenu.addItem(NSMenuItem.separator())

        // Kiểu gõ: Telex / VNI
        let methodMenu = NSMenu()
        for m in InputMethodType.allCases {
            let item = NSMenuItem(title: m.title, action: #selector(selectIMEMethod(_:)), keyEquivalent: "")
            item.target = self
            item.tag = m.rawValue
            methodMenu.addItem(item)
            imeMethodItems[m] = item
        }
        let methodParent = NSMenuItem(title: "Kiểu gõ", action: nil, keyEquivalent: "")
        methodParent.submenu = methodMenu
        imeMenu.addItem(methodParent)

        // Kiểu bỏ dấu: Mới / Cũ
        let toneMenu = NSMenu()
        for t in TonePlacementStyle.allCases {
            let item = NSMenuItem(title: t.title, action: #selector(selectIMEToneStyle(_:)), keyEquivalent: "")
            item.target = self
            item.tag = t.rawValue
            toneMenu.addItem(item)
            imeToneItems[t] = item
        }
        let toneParent = NSMenuItem(title: "Kiểu bỏ dấu", action: nil, keyEquivalent: "")
        toneParent.submenu = toneMenu
        imeMenu.addItem(toneParent)

        // Tự động sửa lỗi thông minh (kiểu Laban)
        imeAutoFixItem = NSMenuItem(title: "Tự sửa lỗi thông minh (kiểu Laban)", action: #selector(toggleIMEAutoFix), keyEquivalent: "")
        imeAutoFixItem.target = self
        imeMenu.addItem(imeAutoFixItem)

        // Gõ tắt (Macros)
        let macrosMenu = NSMenu()
        imeMacrosToggleItem = NSMenuItem(title: "Bật gõ tắt (ko → không, dc → được...)", action: #selector(toggleIMEMacros), keyEquivalent: "")
        imeMacrosToggleItem.target = self
        macrosMenu.addItem(imeMacrosToggleItem)

        let editMacrosItem = NSMenuItem(title: "Mở file cấu hình gõ tắt...", action: #selector(openMacrosFile), keyEquivalent: "")
        editMacrosItem.target = self
        macrosMenu.addItem(editMacrosItem)

        let reloadMacrosItem = NSMenuItem(title: "Tải lại danh sách gõ tắt", action: #selector(reloadMacrosFile), keyEquivalent: "")
        reloadMacrosItem.target = self
        macrosMenu.addItem(reloadMacrosItem)

        let macrosParent = NSMenuItem(title: "Gõ tắt", action: nil, keyEquivalent: "")
        macrosParent.submenu = macrosMenu
        imeMenu.addItem(macrosParent)

        // Học thói quen gõ (Adaptive on-device learning)
        let adaptiveMenu = NSMenu()
        imeAdaptiveToggleItem = NSMenuItem(title: "Tự học từ cách gõ & sửa sai của bạn", action: #selector(toggleIMEAdaptiveLearning), keyEquivalent: "")
        imeAdaptiveToggleItem.target = self
        adaptiveMenu.addItem(imeAdaptiveToggleItem)

        imeAdaptiveStatsItem = NSMenuItem(title: "Đã học: 0 quy tắc • Đã bỏ qua: 0 từ", action: nil, keyEquivalent: "")
        imeAdaptiveStatsItem.isEnabled = false
        adaptiveMenu.addItem(imeAdaptiveStatsItem)

        adaptiveMenu.addItem(NSMenuItem.separator())

        let openLearnedItem = NSMenuItem(title: "Mở file dữ liệu học (learned.json)...", action: #selector(openAdaptiveDataFile), keyEquivalent: "")
        openLearnedItem.target = self
        adaptiveMenu.addItem(openLearnedItem)

        let reloadLearnedItem = NSMenuItem(title: "Tải lại dữ liệu học", action: #selector(reloadAdaptiveDataFile), keyEquivalent: "")
        reloadLearnedItem.target = self
        adaptiveMenu.addItem(reloadLearnedItem)

        let clearLearnedItem = NSMenuItem(title: "Xóa toàn bộ dữ liệu đã học...", action: #selector(clearAdaptiveData), keyEquivalent: "")
        clearLearnedItem.target = self
        adaptiveMenu.addItem(clearLearnedItem)

        let adaptiveParent = NSMenuItem(title: "Học thói quen gõ", action: nil, keyEquivalent: "")
        adaptiveParent.submenu = adaptiveMenu
        imeMenu.addItem(adaptiveParent)

        imeParentItem = NSMenuItem(title: "Bộ gõ Tiếng Việt", action: nil, keyEquivalent: "")
        imeParentItem.submenu = imeMenu
        menu.addItem(imeParentItem)

        // Clipboard History submenu
        clipboardMenu = NSMenu()
        let clipboardParent = NSMenuItem(title: "Lịch sử Clipboard", action: nil, keyEquivalent: "")
        clipboardParent.submenu = clipboardMenu
        menu.addItem(clipboardParent)

        menu.addItem(NSMenuItem.separator())

        for item in [ssdItem, ramItem, ramDetailItem, swapItem, cpuItem] {
            item.isEnabled = false
            menu.addItem(item)
        }

        menu.addItem(NSMenuItem.separator())

        // Metric & icon visibility toggles
        let displayMenu = NSMenu()
        toggleScreenshotIconItem = NSMenuItem(title: "Icon Chụp màn hình", action: #selector(toggleDisplayItem(_:)), keyEquivalent: "")
        toggleScreenshotIconItem.target = self
        toggleScreenshotIconItem.tag = 4

        toggleAwakeIconItem = NSMenuItem(title: "Icon Giữ máy thức", action: #selector(toggleDisplayItem(_:)), keyEquivalent: "")
        toggleAwakeIconItem.target = self
        toggleAwakeIconItem.tag = 0

        toggleSSDItem = NSMenuItem(title: "SSD", action: #selector(toggleDisplayItem(_:)), keyEquivalent: "")
        toggleSSDItem.target = self
        toggleSSDItem.tag = 1

        toggleRAMItem = NSMenuItem(title: "RAM", action: #selector(toggleDisplayItem(_:)), keyEquivalent: "")
        toggleRAMItem.target = self
        toggleRAMItem.tag = 2

        toggleCPUItem = NSMenuItem(title: "CPU", action: #selector(toggleDisplayItem(_:)), keyEquivalent: "")
        toggleCPUItem.target = self
        toggleCPUItem.tag = 3

        displayMenu.addItem(toggleScreenshotIconItem)
        displayMenu.addItem(toggleAwakeIconItem)
        displayMenu.addItem(NSMenuItem.separator())
        displayMenu.addItem(toggleSSDItem)
        displayMenu.addItem(toggleRAMItem)
        displayMenu.addItem(toggleCPUItem)

        let displayParent = NSMenuItem(title: "Hiển thị trên thanh Menu", action: nil, keyEquivalent: "")
        displayParent.submenu = displayMenu
        menu.addItem(displayParent)
        updateDisplayCheckmarks()

        // Screenshot hotkey submenu
        let hotkeyMenu = NSMenu()
        for preset in HotkeyPreset.allCases {
            let item = NSMenuItem(title: preset.title, action: #selector(selectHotkey(_:)), keyEquivalent: "")
            item.target = self
            item.tag = preset.rawValue
            hotkeyMenu.addItem(item)
            hotkeyItems[preset] = item
        }
        let hotkeyParent = NSMenuItem(title: "Phím tắt chụp màn hình", action: nil, keyEquivalent: "")
        hotkeyParent.submenu = hotkeyMenu
        menu.addItem(hotkeyParent)
        updateHotkeyCheckmarks()

        // Refresh interval submenu
        let intervalMenu = NSMenu()
        for sec in [2, 3, 5] {
            let item = NSMenuItem(title: "\(sec) giây", action: #selector(selectInterval(_:)), keyEquivalent: "")
            item.target = self
            item.tag = sec
            intervalMenu.addItem(item)
            intervalItems[sec] = item
        }
        let intervalParent = NSMenuItem(title: "Tốc độ cập nhật", action: nil, keyEquivalent: "")
        intervalParent.submenu = intervalMenu
        menu.addItem(intervalParent)
        updateIntervalCheckmarks()

        // Launch at login toggle
        launchAtLoginItem = NSMenuItem(
            title: "Khởi động cùng macOS",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchAtLoginItem.target = self
        launchAtLoginItem.state = isLaunchAtLoginEnabled() ? .on : .off
        menu.addItem(launchAtLoginItem)

        menu.addItem(NSMenuItem.separator())

        let amItem = NSMenuItem(title: "Mở Activity Monitor", action: #selector(openActivityMonitor), keyEquivalent: "")
        amItem.target = self
        menu.addItem(amItem)

        let updateItem = NSMenuItem(title: "Kiểm tra cập nhật...", action: #selector(checkForUpdatesManually), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let aboutItem = NSMenuItem(title: "Giới thiệu \(appName)", action: #selector(showAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        let quitItem = NSMenuItem(title: "Thoát \(appName)", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        dropdownMenu = menu
        updateKeepAwakeMenuItem()
        updateIMEMenuItems()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let interval = TimeInterval(refreshInterval)
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateUI()
            }
        }
        t.tolerance = min(0.5, interval * 0.25)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func updateUI() {
        ClipboardHistoryManager.shared.poll()
        let m = collector.collect()
        lastMetrics = m
        refreshStatusBarImage(with: m)

        ssdItem.title = String(
            format: "SSD: %d%% đã dùng (còn %@ / %@)",
            m.ssdUsedPct, formatDecimalGB(m.ssdFreeBytes), formatDecimalGB(m.ssdTotalBytes)
        )

        let pressureText: String
        switch m.pressureLevel {
        case 2: pressureText = "Vàng (Cảnh báo)"
        case 4: pressureText = "Đỏ (Thiếu RAM)"
        default: pressureText = "Xanh (Ổn định)"
        }

        ramItem.title = String(
            format: "RAM: %d%% (%@ / %@) • %@",
            m.ramUsedPct, formatBinaryGB(m.ramUsedBytes), formatBinaryGB(m.ramTotalBytes), pressureText
        )
        ramDetailItem.title = String(
            format: "   App: %@ | Wired: %@ | Nén: %@",
            formatBinaryGB(m.ramAppBytes), formatBinaryGB(m.ramWiredBytes), formatBinaryGB(m.ramCompressedBytes)
        )
        swapItem.title = "   Swap: \(formatBinaryMBorGB(m.swapUsedBytes))"

        cpuItem.title = String(
            format: "CPU: %d%% (User %d%% • System %d%%)",
            m.cpuTotal, m.cpuUser, m.cpuSystem
        )
    }

    private func refreshStatusBarImage(with m: SystemMetrics) {
        var cols: [(String, String)] = []
        if showSSD { cols.append(("\(m.ssdUsedPct)%", "SSD")) }
        if showRAM { cols.append(("\(m.ramUsedPct)%", "RAM")) }
        if showCPU { cols.append(("\(m.cpuTotal)%", "CPU")) }

        let drawShot = showScreenshotIcon
        let drawIME = VietnameseIMEManager.shared.isRunning
        let drawPill = showAwakeIcon || (!drawShot && !drawIME && cols.isEmpty)
        let isAwake = KeepAwakeManager.shared.isAwake
        let isVN = VietnameseIMEManager.shared.isVietnameseMode

        if let button = statusItem.button {
            button.image = renderStatusImage(
                cols: cols,
                showShot: drawShot,
                showIME: drawIME,
                isVN: isVN,
                showPill: drawPill,
                isAwake: isAwake
            )
            button.imagePosition = .imageOnly
        }
    }

    /// Layout: [Screenshot Icon]  [SSD | RAM | CPU]  [V/E Badge]  [Keep Awake Pill]
    /// Separating Screenshot (far left) and Keep Awake (far right) eliminates accidental clicks!
    private func renderStatusImage(
        cols: [(String, String)],
        showShot: Bool,
        showIME: Bool,
        isVN: Bool,
        showPill: Bool,
        isAwake: Bool
    ) -> NSImage {
        let colWidth: CGFloat = 31
        let colSpacing: CGFloat = 3
        let gap: CGFloat = 6

        let shotWidth: CGFloat = showShot ? 20 : 0
        let colsWidth: CGFloat = cols.isEmpty ? 0 : (colWidth * CGFloat(cols.count) + colSpacing * CGFloat(max(0, cols.count - 1)))
        let imeWidth: CGFloat = showIME ? 18 : 0
        let pillWidth: CGFloat = showPill ? 18 : 0

        var segments: [CGFloat] = []
        if shotWidth > 0 { segments.append(shotWidth) }
        if colsWidth > 0 { segments.append(colsWidth) }
        if imeWidth > 0 { segments.append(imeWidth) }
        if pillWidth > 0 { segments.append(pillWidth) }

        let totalWidth = max(20, segments.reduce(0, +) + gap * CGFloat(max(0, segments.count - 1)))
        let height: CGFloat = 22
        lastImageWidth = totalWidth

        // Reset hit-test ranges
        screenshotXRange = nil
        imeBadgeXRange = nil
        awakeXRange = nil

        var curX: CGFloat = 0
        let shotX: CGFloat = curX
        if showShot {
            screenshotXRange = (-6)...(curX + shotWidth + gap / 2)
            curX += shotWidth + (colsWidth > 0 || imeWidth > 0 || pillWidth > 0 ? gap : 0)
        }
        let colsX: CGFloat = curX
        if colsWidth > 0 {
            curX += colsWidth + (imeWidth > 0 || pillWidth > 0 ? gap : 0)
        }
        let imeX: CGFloat = curX
        if showIME {
            imeBadgeXRange = (curX - gap / 2)...(curX + imeWidth + gap / 2)
            curX += imeWidth + (pillWidth > 0 ? gap : 0)
        }
        let pillX: CGFloat = curX
        if showPill {
            awakeXRange = (curX - gap / 2)...(totalWidth + 6)
        }

        let image = NSImage(size: NSSize(width: totalWidth, height: height), flipped: false) { _ in
            // 1. Far Left: Screenshot viewfinder icon
            if showShot {
                if let sym = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "Chụp màn hình") {
                    let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .semibold)
                    if let styled = sym.withSymbolConfiguration(cfg) {
                        let s = styled.size
                        let ix = shotX + (shotWidth - s.width) / 2
                        let iy = (height - s.height) / 2
                        styled.draw(in: NSRect(x: ix, y: iy, width: s.width, height: s.height))
                    }
                }
            }

            // 2. Middle: SSD / RAM / CPU columns
            if !cols.isEmpty {
                let para = NSMutableParagraphStyle()
                para.alignment = .center

                let valAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
                    .foregroundColor: NSColor.black,
                    .paragraphStyle: para
                ]
                let lblAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 7.5, weight: .medium),
                    .foregroundColor: NSColor.black,
                    .paragraphStyle: para
                ]

                for (idx, col) in cols.enumerated() {
                    let x = colsX + CGFloat(idx) * (colWidth + colSpacing)
                    NSString(string: col.0).draw(
                        in: NSRect(x: x, y: 9.5, width: colWidth, height: 11.5),
                        withAttributes: valAttrs
                    )
                    NSString(string: col.1).draw(
                        in: NSRect(x: x, y: 1.0, width: colWidth, height: 9.5),
                        withAttributes: lblAttrs
                    )
                }
            }

            // 3. Optional Vietnamese IME badge (V / E)
            if showIME {
                let badgeRect = NSRect(x: imeX + 1, y: 3.5, width: imeWidth - 2, height: 15)
                let bg = NSBezierPath(roundedRect: badgeRect, xRadius: 3.5, yRadius: 3.5)
                if isVN {
                    NSColor.black.setFill()
                    bg.fill()
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current?.compositingOperation = .clear
                    let para = NSMutableParagraphStyle()
                    para.alignment = .center
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
                        .foregroundColor: NSColor.black,
                        .paragraphStyle: para
                    ]
                    NSString(string: "V").draw(in: NSRect(x: imeX + 1, y: 4.5, width: imeWidth - 2, height: 13), withAttributes: attrs)
                    NSGraphicsContext.restoreGraphicsState()
                } else {
                    bg.lineWidth = 1.2
                    NSColor.black.setStroke()
                    bg.stroke()
                    let para = NSMutableParagraphStyle()
                    para.alignment = .center
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: NSFont.systemFont(ofSize: 10.5, weight: .bold),
                        .foregroundColor: NSColor.black,
                        .paragraphStyle: para
                    ]
                    NSString(string: "E").draw(in: NSRect(x: imeX + 1, y: 4.5, width: imeWidth - 2, height: 13), withAttributes: attrs)
                }
            }

            // 4. Far Right: Amphetamine-style pill icon (horizontal = OFF, vertical = ON)
            if showPill {
                let d: CGFloat = 14.5
                let cx = pillX + pillWidth / 2
                let cy = height / 2
                let r = d / 2
                let circleRect = NSRect(x: cx - r, y: cy - r, width: d, height: d)

                NSGraphicsContext.saveGraphicsState()
                let circlePath = NSBezierPath(ovalIn: circleRect)
                NSColor.black.setFill()
                circlePath.fill()

                NSGraphicsContext.current?.compositingOperation = .clear
                let gapThickness: CGFloat = 2.2
                let gapRect: NSRect
                if isAwake {
                    gapRect = NSRect(x: cx - gapThickness / 2, y: cy - r - 1, width: gapThickness, height: d + 2)
                } else {
                    gapRect = NSRect(x: cx - r - 1, y: cy - gapThickness / 2, width: d + 2, height: gapThickness)
                }
                NSBezierPath(rect: gapRect).fill()
                NSGraphicsContext.restoreGraphicsState()
            }

            return true
        }
        image.isTemplate = true
        return image
    }

    private func updateIMEMenuItems() {
        let ime = VietnameseIMEManager.shared
        let running = ime.isRunning
        let isVN = ime.isVietnameseMode
        let waitingPerm = !running && imeEnabled && !ime.hasAccessibilityPermission()

        if running {
            imeParentItem.title = "Bộ gõ Tiếng Việt (\(ime.inputMethod.title) • \(isVN ? "V" : "E"))"
            imeEnableItem.title = "Đang BẬT bộ gõ (Bấm để tắt)"
            imeEnableItem.state = .on
            imeGrantPermissionItem.isHidden = true
        } else if waitingPerm {
            imeParentItem.title = "Bộ gõ Tiếng Việt (Chờ cấp quyền)"
            imeEnableItem.title = "Tắt chờ cấp quyền bộ gõ"
            imeEnableItem.state = .mixed
            imeGrantPermissionItem.isHidden = false
        } else {
            imeParentItem.title = "Bộ gõ Tiếng Việt (Đang TẮT)"
            imeEnableItem.title = "Bật bộ gõ Tiếng Việt"
            imeEnableItem.state = .off
            imeGrantPermissionItem.isHidden = true
        }

        imeSwitchModeItem.isEnabled = running
        imeSwitchModeItem.state = (running && isVN) ? .on : .off
        imeSwitchModeItem.title = isVN ? "Tiếng Việt  (⌥Z)" : "Tiếng Anh  (⌥Z)"

        // Dynamic per-app exclusion item
        if let app = NSWorkspace.shared.frontmostApplication,
           let bid = app.bundleIdentifier,
           bid != Bundle.main.bundleIdentifier {
            let name = app.localizedName ?? bid
            let isExcluded = ime.excludedBundleIDs.contains(bid)
            imeExcludeFrontAppItem.isEnabled = running
            imeExcludeFrontAppItem.title = isExcluded ? "Bật lại bộ gõ cho \(name)" : "Tắt bộ gõ cho \(name)"
            imeExcludeFrontAppItem.state = isExcluded ? .on : .off
        } else {
            imeExcludeFrontAppItem.isEnabled = false
            imeExcludeFrontAppItem.title = "Tắt bộ gõ cho ứng dụng hiện tại"
            imeExcludeFrontAppItem.state = .off
        }

        for (m, item) in imeMethodItems {
            item.state = (m == ime.inputMethod) ? .on : .off
        }
        for (t, item) in imeToneItems {
            item.state = (t == ime.toneStyle) ? .on : .off
        }
        imeAutoFixItem.state = ime.smartAutoFix ? .on : .off
        imeMacrosToggleItem.state = ime.macrosEnabled ? .on : .off
        imeAdaptiveToggleItem.state = ime.adaptiveLearningEnabled ? .on : .off
        let stats = AdaptiveLearner.shared.statsSummary()
        imeAdaptiveStatsItem.title = "Đã học: \(stats.learned) quy tắc • Bỏ qua: \(stats.ignored) • Từ quen: \(stats.vocab)"
    }

    private func requestAccessibilityPermissionAndAutoStart() {
        // Safe: no CGEventTap is running yet, so activating and showing macOS's native prompt cannot deadlock.
        NSApp.activate(ignoringOtherApps: true)
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let opts = [key: true] as CFDictionary
        let trustedNow = AXIsProcessTrustedWithOptions(opts)

        if trustedNow {
            imePermissionTimer?.invalidate()
            imePermissionTimer = nil
            if imeEnabled {
                _ = VietnameseIMEManager.shared.start()
            }
            updateIMEMenuItems()
            if let m = lastMetrics { refreshStatusBarImage(with: m) }
            return
        }

        // Poll lightly every 2s (for up to 2 minutes) so the IME starts AUTOMATICALLY
        // the moment the user toggles GODA.KiT ON in System Settings!
        imePermissionTimer?.invalidate()
        imePermissionPollsLeft = 60
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] timer in
            Task { @MainActor in
                guard let self = self else {
                    timer.invalidate()
                    return
                }
                self.imePermissionPollsLeft -= 1
                if VietnameseIMEManager.shared.hasAccessibilityPermission() {
                    timer.invalidate()
                    self.imePermissionTimer = nil
                    if self.imeEnabled {
                        _ = VietnameseIMEManager.shared.start()
                    }
                    self.updateIMEMenuItems()
                    if let m = self.lastMetrics {
                        self.refreshStatusBarImage(with: m)
                    }
                } else if self.imePermissionPollsLeft <= 0 || !self.imeEnabled {
                    timer.invalidate()
                    self.imePermissionTimer = nil
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        imePermissionTimer = t
    }

    @objc private func openAccessibilitySettings() {
        requestAccessibilityPermissionAndAutoStart()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleIMEEnabled() {
        if VietnameseIMEManager.shared.isRunning {
            imePermissionTimer?.invalidate()
            imePermissionTimer = nil
            VietnameseIMEManager.shared.stop()
            imeEnabled = false
        } else if imeEnabled && !VietnameseIMEManager.shared.hasAccessibilityPermission() {
            // Cancel waiting state cleanly when user clicks toggle while waiting
            imePermissionTimer?.invalidate()
            imePermissionTimer = nil
            imeEnabled = false
        } else {
            imeEnabled = true
            if !VietnameseIMEManager.shared.start() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    self?.requestAccessibilityPermissionAndAutoStart()
                }
            }
        }
        updateIMEMenuItems()
        if let m = lastMetrics {
            refreshStatusBarImage(with: m)
        }
    }

    @objc private func switchIMEMode() {
        _ = VietnameseIMEManager.shared.toggleVietnameseMode()
    }

    @objc private func toggleExcludeFrontmostApp() {
        guard let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
              bid != Bundle.main.bundleIdentifier else { return }
        let ime = VietnameseIMEManager.shared
        if ime.excludedBundleIDs.contains(bid) {
            ime.excludedBundleIDs.remove(bid)
        } else {
            ime.excludedBundleIDs.insert(bid)
        }
        UserDefaults.standard.set(Array(ime.excludedBundleIDs), forKey: imeExcludedAppsKey)
        updateIMEMenuItems()
    }

    @objc private func selectIMEMethod(_ sender: NSMenuItem) {
        if let m = InputMethodType(rawValue: sender.tag) {
            VietnameseIMEManager.shared.inputMethod = m
            UserDefaults.standard.set(m.rawValue, forKey: imeMethodKey)
            updateIMEMenuItems()
        }
    }

    @objc private func selectIMEToneStyle(_ sender: NSMenuItem) {
        if let t = TonePlacementStyle(rawValue: sender.tag) {
            VietnameseIMEManager.shared.toneStyle = t
            UserDefaults.standard.set(t.rawValue, forKey: imeToneKey)
            updateIMEMenuItems()
        }
    }

    @objc private func toggleIMEAutoFix() {
        let next = !VietnameseIMEManager.shared.smartAutoFix
        VietnameseIMEManager.shared.smartAutoFix = next
        UserDefaults.standard.set(next, forKey: imeAutoFixKey)
        updateIMEMenuItems()
    }

    @objc private func toggleIMEMacros() {
        let next = !VietnameseIMEManager.shared.macrosEnabled
        VietnameseIMEManager.shared.macrosEnabled = next
        UserDefaults.standard.set(next, forKey: imeMacrosKey)
        updateIMEMenuItems()
    }

    @objc private func openMacrosFile() {
        let ime = VietnameseIMEManager.shared
        ime.loadMacrosFromDisk()
        NSWorkspace.shared.open(ime.macrosFileURL)
    }

    @objc private func reloadMacrosFile() {
        VietnameseIMEManager.shared.loadMacrosFromDisk()
        NSSound(named: "Pop")?.play()
    }

    @objc private func toggleIMEAdaptiveLearning() {
        let next = !VietnameseIMEManager.shared.adaptiveLearningEnabled
        VietnameseIMEManager.shared.adaptiveLearningEnabled = next
        UserDefaults.standard.set(next, forKey: imeAdaptiveKey)
        updateIMEMenuItems()
    }

    @objc private func openAdaptiveDataFile() {
        AdaptiveLearner.shared.flushNow()
        NSWorkspace.shared.open(AdaptiveLearner.shared.dataFileURL)
    }

    @objc private func reloadAdaptiveDataFile() {
        AdaptiveLearner.shared.reload()
        updateIMEMenuItems()
        NSSound(named: "Pop")?.play()
    }

    @objc private func clearAdaptiveData() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Xóa toàn bộ dữ liệu đã học?"
        alert.informativeText = "Các quy tắc tự sửa, danh sách từ bỏ qua và từ quen đã học từ thói quen gõ của bạn sẽ được đặt lại từ đầu."
        alert.addButton(withTitle: "Xóa dữ liệu")
        alert.addButton(withTitle: "Hủy")
        if alert.runModal() == .alertFirstButtonReturn {
            AdaptiveLearner.shared.clearAll()
            updateIMEMenuItems()
        }
    }

    private func rebuildClipboardMenu() {
        ClipboardHistoryManager.shared.poll()
        clipboardMenu.removeAllItems()
        let items = ClipboardHistoryManager.shared.items
        if items.isEmpty {
            let empty = NSMenuItem(title: "(Chưa có lịch sử copy)", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            clipboardMenu.addItem(empty)
            return
        }
        for (idx, text) in items.enumerated() {
            let singleLine = text
                .replacingOccurrences(of: "\n", with: " ↵ ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let preview = singleLine.count > 48 ? String(singleLine.prefix(48)) + "…" : singleLine
            let item = NSMenuItem(title: "\(idx + 1). \(preview)", action: #selector(selectClipboardItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = idx
            clipboardMenu.addItem(item)
        }
        clipboardMenu.addItem(NSMenuItem.separator())
        let clearItem = NSMenuItem(title: "Xóa lịch sử Clipboard", action: #selector(clearClipboardHistory), keyEquivalent: "")
        clearItem.target = self
        clipboardMenu.addItem(clearItem)
    }

    @objc private func selectClipboardItem(_ sender: NSMenuItem) {
        ClipboardHistoryManager.shared.copyBack(index: sender.tag)
    }

    @objc private func clearClipboardHistory() {
        ClipboardHistoryManager.shared.clear()
    }

    private func updateKeepAwakeMenuItem() {
        let on = KeepAwakeManager.shared.isAwake
        keepAwakeMenuItem.title = on
            ? "Giữ máy luôn thức: Đang BẬT  (Chạm 2 ngón để tắt)"
            : "Giữ máy luôn thức: Đang TẮT  (Chạm 2 ngón để bật)"
        keepAwakeMenuItem.state = on ? .on : .off
    }

    @objc private func toggleKeepAwake() {
        _ = KeepAwakeManager.shared.toggle()
        updateKeepAwakeMenuItem()
        if let m = lastMetrics {
            refreshStatusBarImage(with: m)
        }
    }

    private func updateDisplayCheckmarks() {
        let enabledCount = [showScreenshotIcon, showAwakeIcon, showSSD, showRAM, showCPU].filter { $0 }.count
        toggleScreenshotIconItem.state = showScreenshotIcon ? .on : .off
        toggleAwakeIconItem.state = showAwakeIcon ? .on : .off
        toggleSSDItem.state = showSSD ? .on : .off
        toggleRAMItem.state = showRAM ? .on : .off
        toggleCPUItem.state = showCPU ? .on : .off

        toggleScreenshotIconItem.isEnabled = !(showScreenshotIcon && enabledCount == 1)
        toggleAwakeIconItem.isEnabled = !(showAwakeIcon && enabledCount == 1)
        toggleSSDItem.isEnabled = !(showSSD && enabledCount == 1)
        toggleRAMItem.isEnabled = !(showRAM && enabledCount == 1)
        toggleCPUItem.isEnabled = !(showCPU && enabledCount == 1)
    }

    @objc private func toggleDisplayItem(_ sender: NSMenuItem) {
        let enabledCount = [showScreenshotIcon, showAwakeIcon, showSSD, showRAM, showCPU].filter { $0 }.count
        switch sender.tag {
        case 4:
            if showScreenshotIcon && enabledCount == 1 { return }
            showScreenshotIcon.toggle()
        case 0:
            if showAwakeIcon && enabledCount == 1 { return }
            showAwakeIcon.toggle()
        case 1:
            if showSSD && enabledCount == 1 { return }
            showSSD.toggle()
        case 2:
            if showRAM && enabledCount == 1 { return }
            showRAM.toggle()
        case 3:
            if showCPU && enabledCount == 1 { return }
            showCPU.toggle()
        default:
            return
        }
        updateDisplayCheckmarks()
        if let m = lastMetrics {
            refreshStatusBarImage(with: m)
        }
    }

    private func formatDecimalGB(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_000_000_000.0)
    }

    private func formatBinaryGB(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824.0)
    }

    private func formatBinaryMBorGB(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576.0
        if mb >= 1024 {
            return String(format: "%.2f GB", mb / 1024.0)
        }
        return String(format: "%.0f MB", mb)
    }

    private func updateIntervalCheckmarks() {
        let current = refreshInterval
        for (sec, item) in intervalItems {
            item.state = (sec == current) ? .on : .off
        }
    }

    @objc private func selectInterval(_ sender: NSMenuItem) {
        refreshInterval = sender.tag
    }

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    private func isLaunchAtLoginEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    @objc private func toggleLaunchAtLogin() {
        let fm = FileManager.default
        if isLaunchAtLoginEnabled() {
            try? fm.removeItem(at: launchAgentURL)
            launchAtLoginItem.state = .off
        } else {
            let execPath = Bundle.main.executablePath ?? "/Applications/GODA.KiT.app/Contents/MacOS/GODA.KiT"
            let plist: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": [execPath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]
            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? fm.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: launchAgentURL)
                launchAtLoginItem.state = .on
            }
        }
    }

    @objc private func openActivityMonitor() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
    }

    @objc private func checkForUpdatesManually() {
        UpdateManager.shared.checkForUpdates(userInitiated: true)
    }

    private func applyHotkey() {
        let preset = hotkeyPreset
        let suffix = preset.shortLabel.isEmpty ? "" : "  (\(preset.shortLabel))"
        captureMenuItem?.title = "Chụp màn hình\(suffix)"
        GlobalHotkeyManager.shared.register(preset: preset) {
            ScreenshotManager.shared.startCapture()
        }
    }

    private func updateHotkeyCheckmarks() {
        let current = hotkeyPreset
        for (preset, item) in hotkeyItems {
            item.state = (preset == current) ? .on : .off
        }
    }

    @objc private func selectHotkey(_ sender: NSMenuItem) {
        if let preset = HotkeyPreset(rawValue: sender.tag) {
            hotkeyPreset = preset
        }
    }

    @objc private func triggerScreenshotFromMenu() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            ScreenshotManager.shared.startCapture()
        }
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "\(appName) v\(appVersion)"
        alert.informativeText = """
        Bộ tiện ích macOS native siêu nhẹ 5-trong-1 trên thanh Menu Bar:
        1. Theo dõi SSD / RAM / CPU (chuẩn Activity Monitor, tùy chọn hiện 1–3 chỉ số).
        2. Chụp màn hình & vẽ ghi chú nhanh bằng cách chạm 2 ngón tay hoặc phím tắt.
        3. Giữ máy luôn thức khi cần.
        4. Bộ gõ Tiếng Việt tích hợp (tự động khôi phục khi macOS timeout, hỗ trợ tự sửa dấu, chuyển đổi nhanh bằng phím).

        Tác giả: Phan Nhat (GODA.MEDIA)
        www.goda.media | 088 8386 629
        Giấy phép: MIT License
        """
        alert.addButton(withTitle: "Đóng")
        alert.addButton(withTitle: "Mở www.goda.media")

        let response = alert.runModal()
        if response == .alertSecondButtonReturn, let url = URL(string: "https://www.goda.media") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

@main
@MainActor
struct GODAKiTApp {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
