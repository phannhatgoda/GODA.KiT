import AppKit
import Foundation

enum AnnotationTool: Int, CaseIterable {
    case select = 0
    case pen
    case line
    case arrow
    case oval
    case rect
    case highlighter
    case text
}

struct AnnotationItem {
    let tool: AnnotationTool
    var points: [NSPoint] // view coordinates
    var color: NSColor
    var lineWidth: CGFloat
    var text: String?
}

@MainActor
final class ScreenshotManager {
    static let shared = ScreenshotManager()

    private var overlayWindow: OverlayWindow?
    private var isCapturing = false

    func startCapture() {
        guard !isCapturing else { return }
        isCapturing = true

        // Pick the screen where the mouse cursor currently is
        let mouseLoc = NSEvent.mouseLocation
        let targetScreen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main
        guard let screen = targetScreen else {
            isCapturing = false
            return
        }

        let displayIndex = (NSScreen.screens.firstIndex(of: screen) ?? 0) + 1
        let tempPath = NSTemporaryDirectory() + "goda_stats_capture_\(UUID().uuidString).png"

        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-x", "-t", "png", "-D", "\(displayIndex)", tempPath]
            do {
                try proc.run()
                proc.waitUntilExit()
            } catch {
                Task { @MainActor in
                    self.isCapturing = false
                }
                return
            }

            let image = NSImage(contentsOfFile: tempPath)
            try? FileManager.default.removeItem(atPath: tempPath)

            Task { @MainActor in
                let screens = NSScreen.screens
                let target = (displayIndex - 1 < screens.count) ? screens[displayIndex - 1] : NSScreen.main
                guard let capturedImage = image, let resolvedScreen = target else {
                    self.isCapturing = false
                    return
                }
                self.presentOverlay(image: capturedImage, on: resolvedScreen)
            }
        }
    }

    private func presentOverlay(image: NSImage, on screen: NSScreen) {
        let win = OverlayWindow(screen: screen, image: image) { [weak self] in
            self?.overlayWindow?.orderOut(nil)
            self?.overlayWindow = nil
            self?.isCapturing = false
        }
        overlayWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.makeFirstResponder(win.canvasView)
    }
}

final class OverlayWindow: NSWindow {
    let canvasView: AnnotationCanvasView

    init(screen: NSScreen, image: NSImage, onClose: @escaping () -> Void) {
        canvasView = AnnotationCanvasView(frame: NSRect(origin: .zero, size: screen.frame.size), image: image, onClose: onClose)
        super.init(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        setFrame(screen.frame, display: true)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = canvasView
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AnnotationCanvasView: NSView, NSTextFieldDelegate {
    private let screenshotImage: NSImage
    private let onClose: () -> Void

    private var selectionRect: NSRect = .zero
    private var hasSelection = false
    private var dragStart: NSPoint = .zero
    private var isSelecting = false
    private var activeHandle: ResizeHandle?
    private var initialRectOnResize: NSRect = .zero
    private var isMovingSelection = false
    private var moveOffset: NSPoint = .zero

    private var currentTool: AnnotationTool = .pen
    private var currentColor: NSColor = .systemRed
    private var colorIndex = 0
    private let palette: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemBlue, .white, .black]

    private var annotations: [AnnotationItem] = []
    private var activeAnnotation: AnnotationItem?

    private var activeTextField: NSTextField?
    private var textOrigin: NSPoint = .zero

    private let rightToolbar = NSVisualEffectView()
    private let bottomToolbar = NSVisualEffectView()
    private var toolButtons: [AnnotationTool: NSButton] = [:]
    private var colorButton: NSButton!

    private enum ResizeHandle: Int, CaseIterable {
        case topLeft, topCenter, topRight
        case middleLeft, middleRight
        case bottomLeft, bottomCenter, bottomRight
    }

    init(frame: NSRect, image: NSImage, onClose: @escaping () -> Void) {
        self.screenshotImage = image
        self.onClose = onClose
        super.init(frame: frame)
        setupToolbars()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    private func setupToolbars() {
        // Right vertical toolbar (annotation tools)
        rightToolbar.material = .hudWindow
        rightToolbar.blendingMode = .withinWindow
        rightToolbar.state = .active
        rightToolbar.wantsLayer = true
        rightToolbar.layer?.cornerRadius = 8
        rightToolbar.layer?.borderWidth = 0.5
        rightToolbar.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        rightToolbar.isHidden = true

        let tools: [(AnnotationTool, String, String)] = [
            (.pen, "pencil", "Bút vẽ (1)"),
            (.line, "line.diagonal", "Đường thẳng (2)"),
            (.arrow, "arrow.up.right", "Mũi tên (3)"),
            (.oval, "circle", "Hình tròn (4)"),
            (.rect, "rectangle", "Hình chữ nhật (5)"),
            (.highlighter, "highlighter", "Dạ quang (6)"),
            (.text, "textformat", "Ghi chú chữ (7)")
        ]

        let btnSize: CGFloat = 28
        let pad: CGFloat = 4
        let totalTools = tools.count + 2 // + color + undo
        let barW: CGFloat = btnSize + pad * 2
        let barH: CGFloat = CGFloat(totalTools) * (btnSize + 2) + pad * 2
        rightToolbar.frame = NSRect(x: 0, y: 0, width: barW, height: barH)

        var y = barH - pad - btnSize
        for (tool, symbol, tip) in tools {
            let btn = makeIconButton(symbol: symbol, tooltip: tip, tag: tool.rawValue, action: #selector(selectTool(_:)))
            btn.frame = NSRect(x: pad, y: y, width: btnSize, height: btnSize)
            rightToolbar.addSubview(btn)
            toolButtons[tool] = btn
            y -= (btnSize + 2)
        }

        // Color swatch button
        colorButton = NSButton(frame: NSRect(x: pad + 4, y: y + 4, width: btnSize - 8, height: btnSize - 8))
        colorButton.title = ""
        colorButton.isBordered = false
        colorButton.wantsLayer = true
        colorButton.layer?.cornerRadius = 4
        colorButton.layer?.borderWidth = 1.5
        colorButton.layer?.borderColor = NSColor.white.cgColor
        colorButton.layer?.backgroundColor = currentColor.cgColor
        colorButton.toolTip = "Đổi màu (C)"
        colorButton.target = self
        colorButton.action = #selector(cycleColor)
        rightToolbar.addSubview(colorButton)
        y -= (btnSize + 2)

        // Undo button
        let undoBtn = makeIconButton(symbol: "arrow.uturn.backward", tooltip: "Hoàn tác (⌘Z)", tag: 0, action: #selector(undoLast))
        undoBtn.frame = NSRect(x: pad, y: y, width: btnSize, height: btnSize)
        rightToolbar.addSubview(undoBtn)

        addSubview(rightToolbar)

        // Bottom horizontal toolbar (Copy, Save, Cancel)
        bottomToolbar.material = .hudWindow
        bottomToolbar.blendingMode = .withinWindow
        bottomToolbar.state = .active
        bottomToolbar.wantsLayer = true
        bottomToolbar.layer?.cornerRadius = 8
        bottomToolbar.layer?.borderWidth = 0.5
        bottomToolbar.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        bottomToolbar.isHidden = true

        let actions: [(String, String, Selector)] = [
            ("doc.on.doc", "Sao chép (⌘C / Enter)", #selector(copySelection)),
            ("square.and.arrow.down", "Lưu ảnh (⌘S)", #selector(saveSelection)),
            ("xmark", "Đóng (Esc)", #selector(cancelCapture))
        ]
        let bW = CGFloat(actions.count) * (btnSize + 4) + pad * 2
        let bH = btnSize + pad * 2
        bottomToolbar.frame = NSRect(x: 0, y: 0, width: bW, height: bH)

        var x = pad
        for (symbol, tip, sel) in actions {
            let btn = makeIconButton(symbol: symbol, tooltip: tip, tag: 0, action: sel)
            btn.frame = NSRect(x: x, y: pad, width: btnSize, height: btnSize)
            bottomToolbar.addSubview(btn)
            x += (btnSize + 4)
        }

        addSubview(bottomToolbar)
        updateToolHighlight()
    }

    private func makeIconButton(symbol: String, tooltip: String, tag: Int, action: Selector) -> NSButton {
        let btn = NSButton()
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 5
        btn.tag = tag
        btn.toolTip = tooltip
        btn.target = self
        btn.action = action
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            btn.image = img.withSymbolConfiguration(cfg)
            btn.contentTintColor = .white
        }
        return btn
    }

    private func updateToolHighlight() {
        for (tool, btn) in toolButtons {
            if tool == currentTool {
                btn.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.85).cgColor
            } else {
                btn.layer?.backgroundColor = NSColor.clear.cgColor
            }
        }
    }

    private func layoutToolbars() {
        guard hasSelection, selectionRect.width >= 8, selectionRect.height >= 8 else {
            rightToolbar.isHidden = true
            bottomToolbar.isHidden = true
            return
        }
        rightToolbar.isHidden = false
        bottomToolbar.isHidden = false

        let margin: CGFloat = 8
        // Right toolbar: try right of selection, fallback to left, then inside
        var rx = selectionRect.maxX + margin
        if rx + rightToolbar.frame.width > bounds.maxX - 6 {
            rx = selectionRect.minX - rightToolbar.frame.width - margin
        }
        if rx < 6 { rx = bounds.maxX - rightToolbar.frame.width - 8 }
        var ry = selectionRect.maxY - rightToolbar.frame.height
        ry = max(8, min(ry, bounds.maxY - rightToolbar.frame.height - 8))
        rightToolbar.frame.origin = NSPoint(x: rx, y: ry)

        // Bottom toolbar: try below selection, fallback to above
        var bx = selectionRect.maxX - bottomToolbar.frame.width
        bx = max(8, min(bx, bounds.maxX - bottomToolbar.frame.width - 8))
        var by = selectionRect.minY - bottomToolbar.frame.height - margin
        if by < 8 {
            by = selectionRect.maxY + margin
        }
        if by + bottomToolbar.frame.height > bounds.maxY - 8 {
            by = 12
        }
        bottomToolbar.frame.origin = NSPoint(x: bx, y: by)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        // 1. Draw frozen screenshot
        screenshotImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0)

        // 2. Dim outside selection
        NSColor.black.withAlphaComponent(0.42).setFill()
        if hasSelection && selectionRect.width > 1 && selectionRect.height > 1 {
            let path = NSBezierPath(rect: bounds)
            path.append(NSBezierPath(rect: selectionRect))
            path.windingRule = .evenOdd
            path.fill()
        } else {
            bounds.fill()
            drawHintBanner()
            return
        }

        // 3. Draw annotations clipped to selection
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selectionRect).addClip()
        for item in annotations {
            drawAnnotation(item)
        }
        if let active = activeAnnotation {
            drawAnnotation(active)
        }
        NSGraphicsContext.restoreGraphicsState()

        // 4. Selection dashed border
        let border = NSBezierPath(rect: selectionRect)
        border.lineWidth = 1.2
        NSColor.white.setStroke()
        let pattern: [CGFloat] = [4, 3]
        border.setLineDash(pattern, count: 2, phase: 0)
        border.stroke()

        // 5. Resize handles
        for handle in ResizeHandle.allCases {
            let r = handleRect(for: handle)
            NSColor.white.setFill()
            NSBezierPath(rect: r).fill()
            NSColor.black.withAlphaComponent(0.8).setStroke()
            let hb = NSBezierPath(rect: r)
            hb.lineWidth = 1
            hb.stroke()
        }

        // 6. Dimension badge (WxH)
        drawDimensionBadge()
    }

    private func drawHintBanner() {
        let text = "Kéo chuột chọn vùng chụp • Esc để hủy"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = NSString(string: text).size(withAttributes: attrs)
        let box = NSRect(
            x: (bounds.width - size.width - 28) / 2,
            y: bounds.height - 80,
            width: size.width + 28,
            height: size.height + 16
        )
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8).fill()
        NSString(string: text).draw(
            at: NSPoint(x: box.minX + 14, y: box.minY + 8),
            withAttributes: attrs
        )
    }

    private func drawDimensionBadge() {
        let w = Int(round(selectionRect.width))
        let h = Int(round(selectionRect.height))
        let label = "\(w) × \(h)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = NSString(string: label).size(withAttributes: attrs)
        var by = selectionRect.maxY + 6
        if by + size.height + 8 > bounds.maxY - 4 {
            by = selectionRect.maxY - size.height - 10
        }
        let box = NSRect(x: selectionRect.minX, y: by, width: size.width + 14, height: size.height + 6)
        NSColor.black.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        NSString(string: label).draw(at: NSPoint(x: box.minX + 7, y: box.minY + 3), withAttributes: attrs)
    }

    private func drawAnnotation(_ item: AnnotationItem) {
        switch item.tool {
        case .pen, .highlighter:
            guard item.points.count >= 2 else { return }
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = item.lineWidth
            path.move(to: item.points[0])
            for pt in item.points.dropFirst() {
                path.line(to: pt)
            }
            if item.tool == .highlighter {
                item.color.withAlphaComponent(0.35).setStroke()
            } else {
                item.color.setStroke()
            }
            path.stroke()

        case .line:
            guard let p1 = item.points.first, let p2 = item.points.last else { return }
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineWidth = item.lineWidth
            path.move(to: p1)
            path.line(to: p2)
            item.color.setStroke()
            path.stroke()

        case .arrow:
            guard let p1 = item.points.first, let p2 = item.points.last else { return }
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.lineWidth = item.lineWidth
            path.move(to: p1)
            path.line(to: p2)
            item.color.setStroke()
            path.stroke()

            let angle = atan2(p2.y - p1.y, p2.x - p1.x)
            let headLen: CGFloat = max(12, item.lineWidth * 4)
            let spread: CGFloat = .pi / 6
            let a1 = NSPoint(x: p2.x - headLen * cos(angle - spread), y: p2.y - headLen * sin(angle - spread))
            let a2 = NSPoint(x: p2.x - headLen * cos(angle + spread), y: p2.y - headLen * sin(angle + spread))
            let head = NSBezierPath()
            head.move(to: p2)
            head.line(to: a1)
            head.line(to: a2)
            head.close()
            item.color.setFill()
            head.fill()

        case .rect:
            guard let p1 = item.points.first, let p2 = item.points.last else { return }
            let r = rectFrom(p1, p2)
            let path = NSBezierPath(rect: r)
            path.lineWidth = item.lineWidth
            item.color.setStroke()
            path.stroke()

        case .oval:
            guard let p1 = item.points.first, let p2 = item.points.last else { return }
            let r = rectFrom(p1, p2)
            let path = NSBezierPath(ovalIn: r)
            path.lineWidth = item.lineWidth
            item.color.setStroke()
            path.stroke()

        case .text:
            guard let pt = item.points.first, let text = item.text, !text.isEmpty else { return }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: item.color
            ]
            NSString(string: text).draw(at: pt, withAttributes: attrs)

        case .select:
            break
        }
    }

    private func rectFrom(_ p1: NSPoint, _ p2: NSPoint) -> NSRect {
        NSRect(
            x: min(p1.x, p2.x),
            y: min(p1.y, p2.y),
            width: abs(p2.x - p1.x),
            height: abs(p2.y - p1.y)
        )
    }

    private func handleRect(for handle: ResizeHandle) -> NSRect {
        let s: CGFloat = 7
        let h = s / 2
        let r = selectionRect
        let pt: NSPoint
        switch handle {
        case .topLeft: pt = NSPoint(x: r.minX, y: r.maxY)
        case .topCenter: pt = NSPoint(x: r.midX, y: r.maxY)
        case .topRight: pt = NSPoint(x: r.maxX, y: r.maxY)
        case .middleLeft: pt = NSPoint(x: r.minX, y: r.midY)
        case .middleRight: pt = NSPoint(x: r.maxX, y: r.midY)
        case .bottomLeft: pt = NSPoint(x: r.minX, y: r.minY)
        case .bottomCenter: pt = NSPoint(x: r.midX, y: r.minY)
        case .bottomRight: pt = NSPoint(x: r.maxX, y: r.minY)
        }
        return NSRect(x: pt.x - h, y: pt.y - h, width: s, height: s)
    }

    private func hitTestHandle(_ pt: NSPoint) -> ResizeHandle? {
        for h in ResizeHandle.allCases {
            if handleRect(for: h).insetBy(dx: -4, dy: -4).contains(pt) {
                return h
            }
        }
        return nil
    }

    // MARK: - Mouse Events

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)

        // Commit any active text input first
        if activeTextField != nil {
            commitTextField()
        }

        if !hasSelection {
            isSelecting = true
            dragStart = pt
            selectionRect = NSRect(origin: pt, size: .zero)
            hasSelection = true
            needsDisplay = true
            return
        }

        // Check resize handles first
        if let handle = hitTestHandle(pt) {
            activeHandle = handle
            initialRectOnResize = selectionRect
            dragStart = pt
            return
        }

        // If outside selection, start a new selection
        if !selectionRect.contains(pt) {
            annotations.removeAll()
            isSelecting = true
            dragStart = pt
            selectionRect = NSRect(origin: pt, size: .zero)
            layoutToolbars()
            needsDisplay = true
            return
        }

        // Inside selection: handle Text tool or drawing tools
        if currentTool == .text {
            beginTextInput(at: pt)
            return
        }

        let width: CGFloat = (currentTool == .highlighter) ? 16.0 : 3.0
        activeAnnotation = AnnotationItem(
            tool: currentTool,
            points: [pt, pt],
            color: currentColor,
            lineWidth: width,
            text: nil
        )
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)

        if isSelecting {
            selectionRect = rectFrom(dragStart, pt).intersection(bounds)
            layoutToolbars()
            needsDisplay = true
            return
        }

        if let handle = activeHandle {
            var r = initialRectOnResize
            let dx = pt.x - dragStart.x
            let dy = pt.y - dragStart.y
            switch handle {
            case .topLeft:
                r = rectFrom(NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX + dx, y: r.maxY + dy))
            case .topCenter:
                r = rectFrom(NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX, y: r.maxY + dy))
            case .topRight:
                r = rectFrom(NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX + dx, y: r.maxY + dy))
            case .middleLeft:
                r = rectFrom(NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX + dx, y: r.maxY))
            case .middleRight:
                r = rectFrom(NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.maxX + dx, y: r.maxY))
            case .bottomLeft:
                r = rectFrom(NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.minX + dx, y: r.minY + dy))
            case .bottomCenter:
                r = rectFrom(NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.minY + dy))
            case .bottomRight:
                r = rectFrom(NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX + dx, y: r.minY + dy))
            }
            selectionRect = r.intersection(bounds)
            layoutToolbars()
            needsDisplay = true
            return
        }

        if var active = activeAnnotation {
            if active.tool == .pen || active.tool == .highlighter {
                active.points.append(pt)
            } else {
                active.points[active.points.count - 1] = pt
            }
            activeAnnotation = active
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if isSelecting {
            isSelecting = false
            if selectionRect.width < 8 || selectionRect.height < 8 {
                hasSelection = false
                selectionRect = .zero
            }
            layoutToolbars()
            needsDisplay = true
            return
        }

        if activeHandle != nil {
            activeHandle = nil
            layoutToolbars()
            needsDisplay = true
            return
        }

        if let active = activeAnnotation {
            annotations.append(active)
            activeAnnotation = nil
            needsDisplay = true
        }
    }

    // MARK: - Inline Text Tool

    private func beginTextInput(at pt: NSPoint) {
        textOrigin = NSPoint(x: pt.x, y: pt.y - 10)
        let tf = NSTextField(frame: NSRect(x: textOrigin.x, y: textOrigin.y, width: 220, height: 26))
        tf.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        tf.textColor = currentColor
        tf.backgroundColor = NSColor.black.withAlphaComponent(0.35)
        tf.isBordered = true
        tf.focusRingType = .none
        tf.placeholderString = "Nhập ghi chú..."
        tf.delegate = self
        addSubview(tf)
        window?.makeFirstResponder(tf)
        activeTextField = tf
    }

    private func commitTextField() {
        guard let tf = activeTextField else { return }
        let str = tf.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !str.isEmpty {
            annotations.append(AnnotationItem(
                tool: .text,
                points: [NSPoint(x: tf.frame.minX + 2, y: tf.frame.minY + 3)],
                color: currentColor,
                lineWidth: 2,
                text: str
            ))
        }
        tf.removeFromSuperview()
        activeTextField = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitTextField()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            activeTextField?.removeFromSuperview()
            activeTextField = nil
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    // MARK: - Keyboard Shortcuts

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if event.keyCode == 53 { // Esc
            cancelCapture()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter -> Copy
            if hasSelection { copySelection() }
            return
        }

        if mods == .command, let chars = event.charactersIgnoringModifiers?.lowercased() {
            switch chars {
            case "c":
                if hasSelection { copySelection() }
                return
            case "s":
                if hasSelection { saveSelection() }
                return
            case "z":
                undoLast()
                return
            default:
                break
            }
        }

        if mods.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased() {
            switch ch {
            case "1": currentTool = .pen; updateToolHighlight()
            case "2": currentTool = .line; updateToolHighlight()
            case "3": currentTool = .arrow; updateToolHighlight()
            case "4": currentTool = .oval; updateToolHighlight()
            case "5": currentTool = .rect; updateToolHighlight()
            case "6": currentTool = .highlighter; updateToolHighlight()
            case "7": currentTool = .text; updateToolHighlight()
            case "c": cycleColor()
            default: break
            }
        }
    }

    // MARK: - Actions

    @objc private func selectTool(_ sender: NSButton) {
        if let tool = AnnotationTool(rawValue: sender.tag) {
            currentTool = tool
            updateToolHighlight()
        }
    }

    @objc private func cycleColor() {
        colorIndex = (colorIndex + 1) % palette.count
        currentColor = palette[colorIndex]
        colorButton.layer?.backgroundColor = currentColor.cgColor
    }

    @objc private func undoLast() {
        guard !annotations.isEmpty else { return }
        annotations.removeLast()
        needsDisplay = true
    }

    private func renderCroppedImage() -> NSImage? {
        commitTextField()
        guard hasSelection, selectionRect.width >= 2, selectionRect.height >= 2 else { return nil }

        let scale = window?.backingScaleFactor ?? 2.0
        let pixelW = Int(round(selectionRect.width * scale))
        let pixelH = Int(round(selectionRect.height * scale))
        guard pixelW > 0, pixelH > 0 else { return nil }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelW,
            pixelsHigh: pixelH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = selectionRect.size

        NSGraphicsContext.saveGraphicsState()
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        // Draw cropped portion of screenshot
        let imgSize = screenshotImage.size
        let sx = imgSize.width / bounds.width
        let sy = imgSize.height / bounds.height
        let srcRect = NSRect(
            x: selectionRect.minX * sx,
            y: selectionRect.minY * sy,
            width: selectionRect.width * sx,
            height: selectionRect.height * sy
        )
        screenshotImage.draw(
            in: NSRect(origin: .zero, size: selectionRect.size),
            from: srcRect,
            operation: .copy,
            fraction: 1.0
        )

        // Translate and draw annotations
        let transform = NSAffineTransform()
        transform.translateX(by: -selectionRect.minX, yBy: -selectionRect.minY)
        transform.concat()
        for item in annotations {
            drawAnnotation(item)
        }

        NSGraphicsContext.restoreGraphicsState()

        let finalImage = NSImage(size: selectionRect.size)
        finalImage.addRepresentation(rep)
        return finalImage
    }

    @objc private func copySelection() {
        guard let img = renderCroppedImage() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
        NSSound(named: "Pop")?.play()
        onClose()
    }

    @objc private func saveSelection() {
        guard let img = renderCroppedImage(),
              let tiff = img.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let pngData = bitmap.representation(using: .png, properties: [:]) else { return }

        // Hide overlay before showing Save dialog
        window?.orderOut(nil)

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        panel.nameFieldStringValue = "GODA-shot_\(formatter.string(from: Date())).png"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            try? pngData.write(to: url)
        }
        onClose()
    }

    @objc private func cancelCapture() {
        onClose()
    }
}
