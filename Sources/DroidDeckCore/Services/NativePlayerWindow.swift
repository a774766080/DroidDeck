import AppKit

@MainActor
final class NativePlayerCanvas: NSView, @preconcurrency NSTextInputClient {
    var mapping: MappingRouter?
    var input: PlayerInputQueue?
    var syncBegin: ((SyncPoint) -> Bool)?
    var syncMove: ((SyncPoint) -> Void)?
    var syncEnd: ((SyncPoint?) -> Void)?
    var syncCancel: (() -> Void)?
    private var syncingTouch = false
    private(set) var geometry: PlayerGeometry?
    private(set) var image: CGImage?
    private var marked = NSAttributedString()
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func cancelSynchronizedGesture() {
        guard syncingTouch else { return }
        syncingTouch = false
        syncCancel?()
    }

    func clear() {
        cancelSynchronizedGesture()
        mapping?.stop()
        mapping = nil
        input = nil
        image = nil
        geometry = nil
        needsDisplay = true
    }

    func present(_ frame: EmulatorFrame) throws {
        guard let provider = CGDataProvider(data: frame.pixels as CFData),
              let next = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: frame.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue |
                                         CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw TransportError.malformed }
        let layout = PlayerGeometry(width: frame.width, height: frame.height, rotation: frame.rotation)
        if geometry != layout {
            cancelSynchronizedGesture()
            input?.release()
        }
        geometry = layout
        image = next
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedRed: 0.055, green: 0.065, blue: 0.082, alpha: 1.0).setFill()
        dirtyRect.fill()
        guard let image, let geometry, let context = NSGraphicsContext.current?.cgContext else { return }
        let rect = geometry.rect(in: bounds)
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    private func pixel(_ event: NSEvent) -> TouchPixel? {
        geometry?.pixel(convert(event.locationInWindow, from: nil), in: bounds)
    }

    private func syncPoint(_ event: NSEvent) -> SyncPoint? {
        guard let geometry else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        let area = geometry.rect(in: bounds)
        guard area.contains(point), area.width > 0, area.height > 0 else { return nil }
        return SyncPoint(x: (point.x - area.minX) / area.width,
                         y: (point.y - area.minY) / area.height)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.buttonNumber == 0, let point = syncPoint(event), syncBegin?(point) == true {
            syncingTouch = true
            return
        }
        let key = event.buttonNumber == 1 ? KeyMapping.rightMouse : event.buttonNumber == 2 ? KeyMapping.middleMouse : KeyMapping.leftMouse
        if mapping?.down(key) != true { input?.down(pixel(event)) }
    }
    override func mouseDragged(with event: NSEvent) {
        if syncingTouch {
            if let point = syncPoint(event) { syncMove?(point) }
            return
        }
        if mapping?.held.contains(where: { $0 >= KeyMapping.leftMouse }) != true { input?.drag(pixel(event)) }
    }
    override func mouseUp(with event: NSEvent) {
        if syncingTouch {
            syncEnd?(syncPoint(event))
            syncingTouch = false
            return
        }
        let key = event.buttonNumber == 1 ? KeyMapping.rightMouse : event.buttonNumber == 2 ? KeyMapping.middleMouse : KeyMapping.leftMouse
        if mapping?.up(key) != true { input?.release(at: pixel(event)) }
    }
    override func scrollWheel(with event: NSEvent) {
        guard let start = pixel(event) else { return }
        let width = geometry?.width ?? 1
        let height = geometry?.height ?? 1
        let dx = Int(event.scrollingDeltaX.rounded()) * max(1, width) / 120
        let dy = Int(event.scrollingDeltaY.rounded()) * max(1, height) / 120
        let end = TouchPixel(Int(start.x) - dx, Int(start.y) - dy)
        input?.scroll(from: start, to: end)
    }
    override func magnify(with event: NSEvent) {
        guard let center = pixel(event) else { return }
        if event.phase == .began {
            input?.pinchBegin(center: center, width: geometry?.width, height: geometry?.height)
        }
        input?.pinchMove(magnification: event.magnification)
        if event.phase == .ended || event.phase == .cancelled { input?.pinchEnd() }
    }
    override func resignFirstResponder() -> Bool {
        cancelSynchronizedGesture()
        mapping?.stop()
        input?.releaseAll()
        return super.resignFirstResponder()
    }
    override func keyDown(with event: NSEvent) {
        if mapping?.down(Int(event.keyCode)) == true { return }
        switch event.keyCode {
        case 53: input?.key("GoBack")
        case 115: input?.key("GoHome")
        case 48 where event.modifierFlags.contains(.option): input?.key("AppSwitch")
        case 36: input?.key("Enter")
        case 48: input?.key("Tab")
        case 49: input?.key("Space")
        case 51: input?.key("Del")
        case 123: input?.key("Left")
        case 124: input?.key("Right")
        case 125: input?.key("Down")
        case 126: input?.key("Up")
        case 116: input?.key("PageUp")
        case 121: input?.key("PageDown")
        default:
            interpretKeyEvents([event])
        }
    }
    override func keyUp(with event: NSEvent) {
        if mapping?.up(Int(event.keyCode)) == true { return }
        super.keyUp(with: event)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let value: String
        if let text = string as? String { value = text }
        else if let attributed = string as? NSAttributedString { value = attributed.string }
        else { value = "" }
        marked = NSAttributedString()
        if !value.isEmpty { input?.text(value) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        if let text = string as? String { marked = NSAttributedString(string: text) }
        else if let attributed = string as? NSAttributedString { marked = attributed }
        else { marked = NSAttributedString() }
    }

    func unmarkText() { marked = NSAttributedString() }
    func selectedRange() -> NSRange { NSRange(location: marked.length, length: 0) }
    func markedRange() -> NSRange { marked.length == 0 ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.length) }
    func hasMarkedText() -> Bool { marked.length > 0 }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { 0 }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { window?.convertToScreen(frame) ?? .zero }
    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(NSResponder.deleteBackward(_:)): input?.key("Del")
        case #selector(NSResponder.insertNewline(_:)): input?.key("Enter")
        case #selector(NSResponder.cancelOperation(_:)): input?.key("GoBack")
        default: break
        }
    }
}

/// Hover-highlighted icon button styled for the MuMu/BlueStacks-inspired side rail.
@MainActor
private final class PlayerRailButton: NSButton {
    private var hovered = false
    private var tracking: NSTrackingArea?
    var activeTint: NSColor? {
        didSet { updateAppearance() }
    }
    var isDestructive: Bool = false {
        didSet { updateAppearance() }
    }

    init(symbol: String, tip: String, id: String, target: AnyObject, action: Selector) {
        super.init(frame: .zero)
        let config = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)
        self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?.withSymbolConfiguration(config)
        self.identifier = .init(id)
        self.toolTip = tip
        self.target = target
        self.action = action
        self.isBordered = false
        self.imagePosition = .imageOnly
        self.wantsLayer = true
        self.layer?.cornerRadius = 8
        self.layer?.masksToBounds = true
        updateAppearance()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateAppearance()
    }

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    private func updateAppearance() {
        if let activeTint {
            contentTintColor = activeTint
            layer?.backgroundColor = activeTint.withAlphaComponent(hovered ? 0.28 : 0.20).cgColor
        } else if isDestructive {
            contentTintColor = hovered
                ? NSColor(calibratedRed: 0.98, green: 0.36, blue: 0.38, alpha: 1)
                : NSColor(calibratedWhite: 0.72, alpha: 1)
            layer?.backgroundColor = hovered
                ? NSColor(calibratedRed: 0.95, green: 0.30, blue: 0.32, alpha: 0.18).cgColor
                : NSColor.clear.cgColor
        } else {
            contentTintColor = isEnabled
                ? (hovered ? NSColor.white : NSColor(calibratedWhite: 0.78, alpha: 1))
                : NSColor(calibratedWhite: 0.40, alpha: 1)
            layer?.backgroundColor = (hovered && isEnabled)
                ? NSColor.white.withAlphaComponent(0.11).cgColor
                : NSColor.clear.cgColor
        }
    }
}

@MainActor
final class NativePlayerWindowController: NSWindowController, NSWindowDelegate {
    private static let railWidth: CGFloat = 46
    private static let minimumCanvasWidth: CGFloat = 220
    private static let minimumCanvasHeight: CGFloat = 300
    let canvas = NativePlayerCanvas()
    let endpoint: EmulatorEndpoint
    private let statusCard = NSView()
    private let spinner = NSProgressIndicator()
    private let notice = NSTextField(labelWithString: "")
    private let retry = NSButton(title: "重新连接", target: nil, action: nil)
    private let syncPill = NSView()
    private var streamTask: Task<Void, Never>?
    private var failures = 0
    private var release: PlayerInput?
    private var closed = false
    private var controls: [PlayerRailButton] = []
    private var mappingEditor: KeyMappingEditorController?
    private var mappingWatchTask: Task<Void, Never>?
    private let adbPath: String
    private let observedProcess: RunningProcessInfo?
    private var mappingPackage = "global"
    var onClose: (() -> Void)?
    var onStatus: ((String) -> Void)?
    var onSyncToggle: (() -> Void)?

    init(instance: EmulatorInstance, endpoint: EmulatorEndpoint, adbPath: String = GlobalSettings.makeDefault().adbPath) {
        self.endpoint = endpoint
        self.adbPath = adbPath
        self.observedProcess = instance.process
        let railWidth: CGFloat = 46
        let height = min(780, (NSScreen.main?.visibleFrame.height ?? 900) - 96)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: max(320, height * 9 / 16) + Self.railWidth, height: height),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = instance.config.displayName
        window.subtitle = "Android · :\(endpoint.console)"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(calibratedRed: 0.068, green: 0.078, blue: 0.096, alpha: 1)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: Self.railWidth + Self.minimumCanvasWidth,
                                       height: Self.minimumCanvasHeight)
        super.init(window: window)
        window.delegate = self
        guard let root = window.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedRed: 0.055, green: 0.065, blue: 0.082, alpha: 1).cgColor

        // Right-hand MuMu / BlueStacks vertical side rail
        let rail = NSView()
        rail.wantsLayer = true
        rail.layer?.backgroundColor = NSColor(calibratedRed: 0.085, green: 0.098, blue: 0.122, alpha: 1).cgColor

        let railDivider = NSView()
        railDivider.wantsLayer = true
        railDivider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor

        let topStack = NSStackView()
        topStack.orientation = .vertical
        topStack.alignment = .centerX
        topStack.spacing = 4

        let bottomStack = NSStackView()
        bottomStack.orientation = .vertical
        bottomStack.alignment = .centerX
        bottomStack.spacing = 4

        let toolItems: [(String, String, String)] = [
            ("mapping", "keyboard", "键鼠映射"),
            ("sync", "link", "同步到管理器勾选的原生播放窗口"),
            ("rotate", "rotate.right", "切换横竖屏"),
            ("save", "camera", "保存原始分辨率截图"),
            ("paste", "doc.on.clipboard", "粘贴 macOS 剪贴板"),
            ("copy", "doc.on.doc", "复制 Android 剪贴板"),
            ("VolumeUp", "speaker.wave.3", "提高音量"),
            ("VolumeDown", "speaker.wave.1", "降低音量")
        ]
        for (name, icon, tip) in toolItems {
            let button = PlayerRailButton(symbol: icon, tip: tip, id: name, target: self, action: #selector(press(_:)))
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 34),
                button.heightAnchor.constraint(equalToConstant: 32)
            ])
            controls.append(button)
            topStack.addArrangedSubview(button)
        }

        let navDivider = NSView()
        navDivider.wantsLayer = true
        navDivider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        navDivider.translatesAutoresizingMaskIntoConstraints = false

        let navItems: [(String, String, String, Bool)] = [
            ("GoBack", "chevron.left", "返回 · Esc", false),
            ("GoHome", "circle", "主屏幕 · Home", false),
            ("AppSwitch", "square.on.square", "最近任务 · ⌥Tab", false),
            ("Power", "power", "电源键", true)
        ]
        for (name, icon, tip, destructive) in navItems {
            let button = PlayerRailButton(symbol: icon, tip: tip, id: name, target: self, action: #selector(press(_:)))
            button.isDestructive = destructive
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 34),
                button.heightAnchor.constraint(equalToConstant: 32)
            ])
            controls.append(button)
            bottomStack.addArrangedSubview(button)
        }

        // Centered translucent status card (connecting / error)
        statusCard.wantsLayer = true
        statusCard.layer?.backgroundColor = NSColor(calibratedRed: 0.11, green: 0.125, blue: 0.155, alpha: 0.94).cgColor
        statusCard.layer?.cornerRadius = 14
        statusCard.layer?.borderWidth = 1
        statusCard.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false

        notice.textColor = NSColor(calibratedWhite: 0.94, alpha: 1)
        notice.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        notice.alignment = .center
        notice.lineBreakMode = .byWordWrapping
        notice.maximumNumberOfLines = 4

        retry.target = self
        retry.action = #selector(reconnect)
        retry.bezelStyle = .rounded
        retry.contentTintColor = .white
        retry.bezelColor = NSColor(calibratedRed: 0.06, green: 0.72, blue: 0.52, alpha: 1)

        let cardStack = NSStackView(views: [spinner, notice, retry])
        cardStack.orientation = .vertical
        cardStack.alignment = .centerX
        cardStack.spacing = 10
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        statusCard.addSubview(cardStack)

        // Floating sync pill at top of canvas when acting as sync master
        syncPill.wantsLayer = true
        syncPill.layer?.backgroundColor = NSColor(calibratedRed: 0.16, green: 0.45, blue: 0.96, alpha: 0.92).cgColor
        syncPill.layer?.cornerRadius = 11
        syncPill.layer?.borderWidth = 0.8
        syncPill.layer?.borderColor = NSColor.white.withAlphaComponent(0.28).cgColor
        syncPill.isHidden = true
        let syncLabel = NSTextField(labelWithString: "● 手势同步主控中")
        syncLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        syncLabel.textColor = .white
        syncLabel.translatesAutoresizingMaskIntoConstraints = false
        syncPill.addSubview(syncLabel)

        for view in [canvas, rail, railDivider, statusCard, syncPill] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        for view in [topStack, navDivider, bottomStack] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rail.addSubview(view)
        }

        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: railDivider.leadingAnchor),
            canvas.topAnchor.constraint(equalTo: root.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            railDivider.widthAnchor.constraint(equalToConstant: 1),
            railDivider.trailingAnchor.constraint(equalTo: rail.leadingAnchor),
            railDivider.topAnchor.constraint(equalTo: root.topAnchor),
            railDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            rail.widthAnchor.constraint(equalToConstant: railWidth),
            rail.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rail.topAnchor.constraint(equalTo: root.topAnchor),
            rail.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            topStack.topAnchor.constraint(equalTo: rail.topAnchor, constant: 10),
            topStack.centerXAnchor.constraint(equalTo: rail.centerXAnchor),

            navDivider.heightAnchor.constraint(equalToConstant: 1),
            navDivider.widthAnchor.constraint(equalToConstant: 24),
            navDivider.centerXAnchor.constraint(equalTo: rail.centerXAnchor),
            navDivider.bottomAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -8),
            navDivider.topAnchor.constraint(greaterThanOrEqualTo: topStack.bottomAnchor, constant: 6),

            bottomStack.bottomAnchor.constraint(equalTo: rail.bottomAnchor, constant: -10),
            bottomStack.centerXAnchor.constraint(equalTo: rail.centerXAnchor),

            statusCard.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            statusCard.centerYAnchor.constraint(equalTo: canvas.centerYAnchor),
            statusCard.widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor, multiplier: 0.84),
            statusCard.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),

            cardStack.topAnchor.constraint(equalTo: statusCard.topAnchor, constant: 18),
            cardStack.bottomAnchor.constraint(equalTo: statusCard.bottomAnchor, constant: -18),
            cardStack.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 20),
            cardStack.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -20),

            syncPill.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 10),
            syncPill.centerXAnchor.constraint(equalTo: canvas.centerXAnchor),
            syncLabel.topAnchor.constraint(equalTo: syncPill.topAnchor, constant: 4),
            syncLabel.bottomAnchor.constraint(equalTo: syncPill.bottomAnchor, constant: -4),
            syncLabel.leadingAnchor.constraint(equalTo: syncPill.leadingAnchor, constant: 11),
            syncLabel.trailingAnchor.constraint(equalTo: syncPill.trailingAnchor, constant: -11)
        ])
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    /// Keep the Android canvas proportional while leaving the tool rail at a fixed width.
    /// AppKit's contentAspectRatio cannot express this because the rail is outside the
    /// Android image, so constrain the proposed frame through the window delegate.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let geometry = canvas.geometry,
              geometry.width > 0, geometry.height > 0 else { return frameSize }

        let proposedContent = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize)).size
        let currentContent = sender.contentRect(forFrameRect: sender.frame).size
        let aspect = CGFloat(geometry.width) / CGFloat(geometry.height)
        let widthDelta = abs(proposedContent.width - currentContent.width)
        let heightDelta = abs(proposedContent.height - currentContent.height)

        let canvasWidth: CGFloat
        let canvasHeight: CGFloat
        if widthDelta >= heightDelta {
            canvasWidth = max(Self.minimumCanvasWidth, proposedContent.width - Self.railWidth)
            canvasHeight = canvasWidth / aspect
        } else {
            canvasHeight = max(Self.minimumCanvasHeight, proposedContent.height)
            canvasWidth = canvasHeight * aspect
        }

        let content = NSRect(origin: .zero,
                             size: NSSize(width: canvasWidth + Self.railWidth, height: canvasHeight))
        return sender.frameRect(forContentRect: content).size
    }

    private func resizeCanvasForGeometry() {
        guard let window, let geometry = canvas.geometry,
              geometry.width > 0, geometry.height > 0 else { return }
        let content = window.contentRect(forFrameRect: window.frame)
        let canvasHeight = max(Self.minimumCanvasHeight, content.height)
        let canvasWidth = max(Self.minimumCanvasWidth,
                              canvasHeight * CGFloat(geometry.width) / CGFloat(geometry.height))
        let desired = NSRect(origin: window.frame.origin,
                             size: senderFrameSize(window: window, contentSize: NSSize(width: canvasWidth + Self.railWidth,
                                                                                        height: canvasHeight)))
        window.setFrame(desired, display: true)
    }

    private func senderFrameSize(window: NSWindow, contentSize: NSSize) -> NSSize {
        window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
    }

    @objc private func press(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        switch key {
        case "mapping": showMappingEditor()
        case "sync": onSyncToggle?()
        case "paste":
            if let value = NSPasteboard.general.string(forType: .string) { canvas.input?.paste(value) }
        case "copy":
            Task { [weak self] in
                guard let self, let value = try? await self.canvas.input?.copy() else { return }
                await MainActor.run {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                }
            }
        case "rotate":
            canvas.input?.release()
            canvas.input?.rotate(landscape: canvas.geometry?.rotation == 0)
        case "save":
            guard let image = canvas.image, let window else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = "\(endpoint.avd)-\(Int(Date().timeIntervalSince1970)).png"
            panel.beginSheetModal(for: window) { result in
                guard result == .OK, let url = panel.url else { return }
                do { try Self.png(image).write(to: url, options: .atomic) }
                catch { NSAlert(error: error).beginSheetModal(for: window) }
            }
        default: canvas.input?.key(key)
        }
        window?.makeFirstResponder(canvas)
    }

    func setSyncSource(_ active: Bool) {
        let button = controls.first { $0.identifier?.rawValue == "sync" }
        button?.activeTint = active ? NSColor(calibratedRed: 0.24, green: 0.58, blue: 0.98, alpha: 1) : nil
        button?.toolTip = active ? "停止手势同步" : "同步到管理器勾选的原生播放窗口"
        syncPill.isHidden = !active
        window?.subtitle = active ? "手势同步中 · 主控" : "Android · :\(endpoint.console)"
    }

    private func updateMappingHighlight(_ enabled: Bool) {
        let button = controls.first { $0.identifier?.rawValue == "mapping" }
        button?.activeTint = enabled ? NSColor(calibratedRed: 0.08, green: 0.78, blue: 0.56, alpha: 1) : nil
        button?.toolTip = enabled ? "键鼠映射（已启用）" : "键鼠映射"
    }

    private func showMappingEditor() {
        if let mappingEditor { mappingEditor.window?.makeKeyAndOrderFront(nil); return }
        let saved = (try? KeyMappingStore().load(avd: endpoint.avd, package: mappingPackage)) ?? nil
        let editor = KeyMappingEditorController(initial: saved ?? KeyMapping.defaultMapping(), image: canvas.image) { [weak self] mapping in
            guard let self else { return }
            do {
                try KeyMappingStore().save(mapping, avd: endpoint.avd, package: mappingPackage)
                try setMapping(mapping)
                window?.subtitle = "键鼠映射已启用 · \(mappingPackage)"
            } catch {
                window?.subtitle = error.localizedDescription
            }
        } onDisable: { [weak self] in
            self?.canvas.mapping?.stop()
            self?.canvas.mapping = nil
            self?.updateMappingHighlight(false)
            try? KeyMappingStore().delete(avd: self?.endpoint.avd ?? "", package: self?.mappingPackage ?? "global")
            self?.window?.subtitle = "键鼠映射已关闭"
        }
        mappingEditor = editor
        editor.onClose = { [weak self] in self?.mappingEditor = nil }
        editor.show()
    }

    static func png(_ image: CGImage) throws -> Data {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { throw TransportError.malformed }
        return data
    }

    private func status(_ text: String, retryable: Bool = false) {
        notice.stringValue = text
        statusCard.isHidden = text.isEmpty
        retry.isHidden = !retryable
        if !text.isEmpty && !retryable {
            spinner.startAnimation(nil)
            spinner.isHidden = false
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }
        controls.forEach { $0.isEnabled = text.isEmpty }
        onStatus?(text.isEmpty ? "原生播放中" : retryable ? "连接失败" : "连接中")
    }

    func focus() {
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
        NSApp.activate()
    }

    @objc private func reconnect() {
        failures = 0
        start()
    }

    func start(after prior: Task<PlayerInput?, Never>? = nil) {
        guard !closed, streamTask == nil else { return }
        status("正在连接模拟器…")
        streamTask = Task {
            if let prior { release = await prior.value }
            defer { streamTask = nil }
            while !Task.isCancelled {
                do {
                    let client = try await endpoint.connect()
                    guard !closed else { client.close(); return }
                    let input = PlayerInputQueue(client)
                    input.failed = { client.close() }
                    input.rotationFailed = { [weak window = self.window] in
                        window?.subtitle = "旋转失败，请检查模拟器传感器支持"
                    }
                    do {
                        if let release {
                            try await client.send([release])
                            self.release = nil
                        }
                        try Task.checkCancellation()
                        status("正在等待首帧…")
                        try await client.streamFrames { [weak self] frame in
                            try await self?.display(frame, input: input)
                        }
                        // Treat a clean EOF like a disconnect so the old input queue
                        // and transport are always drained before reconnecting.
                        throw TransportError.unavailable
                    } catch {
                        canvas.clear()
                        if let up = await input.finish() { release = up }
                        throw error
                    }
                } catch {
                    guard !Task.isCancelled, !closed else { return }
                    let delays = [500, 1000, 2000, 4000]
                    guard failures < delays.count else {
                        status(error.localizedDescription, retryable: true)
                        return
                    }
                    status("正在重新连接…  \(failures + 1)/4")
                    let delay = delays[failures]
                    failures += 1
                    try? await Task.sleep(for: .milliseconds(delay))
                }
            }
        }
    }

    func setMapping(_ mapping: KeyMapping?) throws {
        canvas.mapping?.stop()
        guard let mapping, let input = canvas.input, let geometry = canvas.geometry else {
            canvas.mapping = nil
            updateMappingHighlight(false)
            return
        }
        canvas.mapping = try MappingRouter(mapping: mapping, input: input, layout: geometry)
        updateMappingHighlight(true)
    }

    private func display(_ frame: EmulatorFrame, input: PlayerInputQueue) throws {
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        let previous = canvas.geometry
        try canvas.present(frame)
        if previous?.width != canvas.geometry?.width || previous?.height != canvas.geometry?.height {
            resizeCanvasForGeometry()
        }
        if canvas.input == nil {
            failures = 0
            canvas.input = input
            if let saved = try? KeyMappingStore().load(avd: endpoint.avd, package: mappingPackage) {
                try? setMapping(saved)
            }
            startMappingWatch()
            status("")
        }
    }

    private func startMappingWatch() {
        guard mappingWatchTask == nil, observedProcess != nil else { return }
        mappingWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshMappingPackage()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refreshMappingPackage() async {
        guard let process = observedProcess else { return }
        guard let package = try? await KeyMappingStore.foreground(process: process, adbPath: adbPath),
              !closed, package != mappingPackage else { return }
        mappingPackage = package
        canvas.mapping?.stop()
        canvas.mapping = nil
        if let saved = try? KeyMappingStore().load(avd: endpoint.avd, package: package) {
            try? setMapping(saved)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        canvas.cancelSynchronizedGesture()
        canvas.mapping?.stop()
        canvas.input?.releaseAll()
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        canvas.mapping?.stop()
        canvas.input?.releaseAll()
        canvas.clear()
        mappingWatchTask?.cancel()
        mappingWatchTask = nil
        streamTask?.cancel()
        onClose?()
    }

    func drained() async -> PlayerInput? {
        await streamTask?.value
        return release
    }
}

@MainActor
public final class NativePlayerCoordinator {
    private(set) var windows = [String: NativePlayerWindowController]()
    private var draining = [String: (EmulatorEndpoint, Task<PlayerInput?, Never>)]()
    private let synchronizer = MultiInstanceSynchronizer()
    private var syncSource: String?
    private var syncArmedID: String? {
        didSet {
            guard oldValue != syncArmedID else { return }
            if let oldValue { windows[oldValue]?.setSyncSource(false) }
            if let syncArmedID { windows[syncArmedID]?.setSyncSource(true) }
            syncSourceChanged?(syncArmedID)
        }
    }
    public var syncSelection = Set<String>() {
        didSet { if oldValue != syncSelection { stopSynchronization() } }
    }
    public var syncSourceChanged: ((String?) -> Void)?
    private var participants = Set<String>()
    public var changed: ((Set<String>) -> Void)?
    public var statusChanged: ((String, String) -> Void)?
    public init() {}

    public func open(_ instance: EmulatorInstance, adbPath: String = GlobalSettings.makeDefault().adbPath) {
        guard let endpoint = instance.nativeEndpoint else { return }
        let id = instance.id
        if let existing = windows[id], existing.endpoint == endpoint {
            existing.focus()
            return
        }
        close(id)
        let player = NativePlayerWindowController(instance: instance, endpoint: endpoint, adbPath: adbPath)
        attach(player)
        let previous = draining.removeValue(forKey: id)
        player.start(after: previous?.0 == endpoint ? previous?.1 : nil)
        player.focus()
    }

    func attach(_ player: NativePlayerWindowController) {
        let endpoint = player.endpoint
        let id = endpoint.avd
        player.onClose = { [weak self, weak player] in
            guard let self, let player, windows[id] === player else { return }
            player.canvas.syncBegin = nil
            player.canvas.syncMove = nil
            player.canvas.syncEnd = nil
            player.canvas.syncCancel = nil
            player.onStatus = nil
            self.participants.remove(id)
            self.synchronizer.removeTarget(id: id)
            if self.syncArmedID == id || self.participants.count < 2 { self.stopSynchronization() }
            windows[id] = nil
            draining[id] = (endpoint, Task { await player.drained() })
            changed?(Set(windows.keys))
        }
        player.onStatus = { [weak self] text in self?.statusChanged?(id, text) }
        player.canvas.syncBegin = { [weak self, weak player] point in
            guard let self, let player, self.windows[id] === player else { return false }
            return self.beginSynchronization(sourceID: id, at: point)
        }
        player.canvas.syncMove = { [weak self] point in
            guard let self, self.syncSource == id else { return }
            self.synchronizer.move(to: point)
        }
        player.canvas.syncEnd = { [weak self] point in
            guard let self, self.syncSource == id else { return }
            self.synchronizer.end(at: point)
            self.syncSource = nil
        }
        player.canvas.syncCancel = { [weak self] in
            guard let self, self.syncSource == id else { return }
            self.synchronizer.releaseAll()
            self.syncSource = nil
        }
        player.onSyncToggle = { [weak self, weak player] in
            guard let self, let player, self.windows[id] === player else { return }
            if self.syncArmedID == id {
                self.stopSynchronization()
            } else if !self.startSynchronization(sourceID: id) {
                player.window?.subtitle = "请在管理器勾选本机和至少一台已连接的原生窗口"
            }
        }
        windows[id] = player
        changed?(Set(windows.keys))
    }

    public func close(_ id: String) { windows[id]?.window?.close() }

    public func startSynchronization(sourceID: String, focus: Bool = true) -> Bool {
        // Snapshot only explicitly selected and authenticated windows. Opening
        // another window later cannot add it to an ongoing session.
        let ready = syncSelection.filter { id in
            guard let canvas = windows[id]?.canvas else { return false }
            return canvas.geometry != nil && canvas.input != nil
        }
        guard ready.contains(sourceID), ready.count >= 2 else { return false }
        stopSynchronization()
        participants = ready
        syncArmedID = sourceID
        if focus { windows[sourceID]?.focus() }
        return true
    }

    private func beginSynchronization(sourceID: String, at point: SyncPoint) -> Bool {
        guard syncArmedID == sourceID, syncSource == nil else { return false }
        // A fresh gesture always reads current geometry and input queues.
        // No new connection can inherit part of a previous gesture.
        for id in synchronizer.targetIDs { synchronizer.removeTarget(id: id) }
        for id in participants {
            guard let canvas = windows[id]?.canvas, let input = canvas.input,
                  let geometry = canvas.geometry else { continue }
            synchronizer.addTarget(id: id, input: input, geometry: geometry)
        }
        guard synchronizer.targetIDs.contains(sourceID), synchronizer.targetIDs.count > 1 else {
            return false
        }
        syncSource = sourceID
        synchronizer.begin(at: point)
        return true
    }

    public func stopSynchronization() {
        if let syncSource { windows[syncSource]?.canvas.cancelSynchronizedGesture() }
        for id in synchronizer.targetIDs { synchronizer.removeTarget(id: id) }
        syncSource = nil
        syncArmedID = nil
        participants.removeAll()
    }

    public func reconcile(_ items: [EmulatorInstance]) {
        let endpoints = Dictionary(uniqueKeysWithValues: items.compactMap { item in
            item.nativeEndpoint.map { (item.id, $0) }
        })
        for (id, controller) in windows where endpoints[id] != controller.endpoint { close(id) }
        draining = draining.filter { endpoints[$0.key] == $0.value.0 }
    }

    public var visibleWindows: [String: NSWindow] {
        windows.compactMapValues { $0.window }
    }
}
