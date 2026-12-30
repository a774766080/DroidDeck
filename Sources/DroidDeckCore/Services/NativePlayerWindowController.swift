import AppKit
import Metal
import QuartzCore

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

private final class ToolRailDocument: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class NativePlayerWindowController: NSWindowController, NSWindowDelegate {
    private static let railWidth: CGFloat = 46
    private static let dividerWidth: CGFloat = 1
    private static var sidebarWidth: CGFloat { railWidth + dividerWidth }
    private static let minimumCanvasWidth: CGFloat = 220
    private static let minimumCanvasHeight: CGFloat = 300
    let canvas = NativePlayerCanvas()
    let endpoint: EmulatorEndpoint
    private let bootOverlay: BootOverlayView
    private let statusCard = NSView()
    private let spinner = NSProgressIndicator()
    private let notice = NSTextField(labelWithString: "")
    private let retry = NSButton(title: "重新连接", target: nil, action: nil)
    private let syncPill = NSView()
    private var liveResize: PlayerWindowResize?
    private var adjustingOrigin = false
    private var streamTask: Task<Void, Never>?
    private var bootPollTask: Task<Void, Never>?
    private var bootFallbackTask: Task<Void, Never>?
    private var failures = 0
    private var release: PlayerInput?
    private var closed = false
    private var controls: [PlayerRailButton] = []
    private var mappingEditor: KeyMappingEditorController?
    private var mappingWatchTask: Task<Void, Never>?
    private let frameAdmission: FrameAdmission
    private let adbPath: String
    private let observedProcess: RunningProcessInfo?
    private let noBootAnim: Bool
    private var showingBootOverlay: Bool
    private var guestBootCompleted: Bool
    private var bootCompletedAt: Date?
    private var receivedNonBlankFrame = false
    private var mappingPackage = "global"
    private var operationStatusToken = UUID()
    private var operationStatusActive = false
    var onClose: (() -> Void)?
    var onFilesDropped: (([URL]) -> Void)?
    var onStatus: ((String) -> Void)?
    var onSyncToggle: (() -> Void)?
    var onOpenFileTransfer: (() -> Void)?

    init(instance: EmulatorInstance, endpoint: EmulatorEndpoint,
         adbPath: String = GlobalSettings.makeDefault().adbPath,
         settings: GlobalSettings = .makeDefault()) {
        self.endpoint = endpoint
        self.frameAdmission = FrameAdmission(enabled: settings.throttleBackgroundWindows, maxFPS: settings.backgroundMaxFPS)
        self.adbPath = adbPath
        self.observedProcess = instance.process
        self.noBootAnim = instance.profile.noBootAnim
        self.guestBootCompleted = instance.state.bootCompleted
        self.showingBootOverlay = !instance.state.bootCompleted && instance.process != nil
        self.bootOverlay = BootOverlayView(
            displayName: instance.config.displayName,
            androidVersionText: BootOverlayView.friendlyAndroidVersion(target: instance.config.target),
            specsText: "\(instance.config.cpuArch.uppercased()) · \(instance.config.resolutionText)",
            isRooted: instance.profile.hasRootAccess
        )
        let height = min(780, (NSScreen.main?.visibleFrame.height ?? 900) - 96)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: max(320, height * 9 / 16) + Self.sidebarWidth, height: height),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = instance.config.displayName
        window.subtitle = "Android · :\(endpoint.console)"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(calibratedRed: 0.068, green: 0.078, blue: 0.096, alpha: 1)
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: Self.sidebarWidth + Self.minimumCanvasWidth,
                                       height: Self.minimumCanvasHeight)
        super.init(window: window)
        window.delegate = self
        canvas.onDropFiles = { [weak self] urls in self?.onFilesDropped?(urls) }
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
            ("files", "folder.badge.person.crop", "文件互传 / 共享文件夹"),
            ("rotate", "rotate.right", "切换横竖屏"),
            ("save", "camera", "保存原始分辨率截图"),
            ("paste", "doc.on.clipboard", "粘贴 macOS 剪贴板"),
            ("copy", "doc.on.doc", "复制 Android 剪贴板"),
            ("VolumeUp", "speaker.wave.3", "提高音量"),
            ("VolumeDown", "speaker.wave.1", "降低音量"),
            ("audio", "speaker.slash", "静音 / 取消静音"),
            ("gps", "location", "设置虚拟 GPS 坐标")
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

        // Short windows keep navigation fixed and scroll only the tools.
        let tools = NSScrollView()
        tools.drawsBackground = false
        tools.hasHorizontalScroller = false
        tools.hasVerticalScroller = true
        tools.autohidesScrollers = true
        tools.scrollerStyle = .overlay
        topStack.frame.size = NSSize(width: Self.railWidth, height: topStack.fittingSize.height)
        let document = ToolRailDocument(frame: topStack.frame)
        document.addSubview(topStack)
        tools.documentView = document

        let navDivider = NSView()
        navDivider.wantsLayer = true
        navDivider.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        navDivider.translatesAutoresizingMaskIntoConstraints = false

        let navItems: [(String, String, String)] = [
            ("GoBack", "chevron.left", "返回 · Esc"),
            ("GoHome", "circle", "主屏幕 · Home"),
            ("AppSwitch", "square.on.square", "最近任务 · ⌥Tab")
        ]
        for (name, icon, tip) in navItems {
            let button = PlayerRailButton(symbol: icon, tip: tip, id: name, target: self, action: #selector(press(_:)))
            button.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(equalToConstant: 34),
                button.heightAnchor.constraint(equalToConstant: 32)
            ])
            controls.append(button)
            bottomStack.addArrangedSubview(button)
        }

        // The status card must fit even when the player is at its minimum width.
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
        notice.maximumNumberOfLines = 2
        notice.lineBreakMode = .byTruncatingTail

        retry.target = self
        retry.action = #selector(reconnect)
        retry.bezelStyle = .rounded
        retry.contentTintColor = .white
        retry.bezelColor = NSColor(calibratedRed: 0.06, green: 0.72, blue: 0.52, alpha: 1)

        let cardStack = NSStackView(views: [spinner, notice, retry])
        cardStack.orientation = .horizontal
        cardStack.alignment = .centerY
        cardStack.spacing = 9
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

        for view in [canvas, bootOverlay, rail, railDivider, statusCard, syncPill] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(view)
        }
        if showingBootOverlay {
            bootOverlay.startBootAnimation(initialStage: .connectingEngine)
        } else {
            bootOverlay.hideImmediately()
        }
        for view in [tools, navDivider, bottomStack] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rail.addSubview(view)
        }

        let preferredCardWidth = statusCard.widthAnchor.constraint(equalToConstant: 320)
        preferredCardWidth.priority = .dragThatCannotResizeWindow
        notice.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: railDivider.leadingAnchor),
            canvas.topAnchor.constraint(equalTo: root.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            bootOverlay.leadingAnchor.constraint(equalTo: canvas.leadingAnchor),
            bootOverlay.trailingAnchor.constraint(equalTo: canvas.trailingAnchor),
            bootOverlay.topAnchor.constraint(equalTo: canvas.topAnchor),
            bootOverlay.bottomAnchor.constraint(equalTo: canvas.bottomAnchor),

            railDivider.widthAnchor.constraint(equalToConstant: Self.dividerWidth),
            railDivider.trailingAnchor.constraint(equalTo: rail.leadingAnchor),
            railDivider.topAnchor.constraint(equalTo: root.topAnchor),
            railDivider.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            rail.widthAnchor.constraint(equalToConstant: Self.railWidth),
            rail.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            rail.topAnchor.constraint(equalTo: root.topAnchor),
            rail.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            tools.topAnchor.constraint(equalTo: rail.topAnchor, constant: 10),
            tools.leadingAnchor.constraint(equalTo: rail.leadingAnchor),
            tools.trailingAnchor.constraint(equalTo: rail.trailingAnchor),

            navDivider.heightAnchor.constraint(equalToConstant: 1),
            navDivider.widthAnchor.constraint(equalToConstant: 24),
            navDivider.centerXAnchor.constraint(equalTo: rail.centerXAnchor),
            navDivider.bottomAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -8),
            navDivider.topAnchor.constraint(equalTo: tools.bottomAnchor, constant: 6),

            bottomStack.bottomAnchor.constraint(equalTo: rail.bottomAnchor, constant: -10),
            bottomStack.centerXAnchor.constraint(equalTo: rail.centerXAnchor),

            statusCard.trailingAnchor.constraint(equalTo: canvas.trailingAnchor, constant: -16),
            statusCard.topAnchor.constraint(equalTo: canvas.topAnchor, constant: 16),
            preferredCardWidth,
            statusCard.widthAnchor.constraint(lessThanOrEqualTo: canvas.widthAnchor, multiplier: 0.84),
            statusCard.heightAnchor.constraint(greaterThanOrEqualToConstant: 64),
            statusCard.heightAnchor.constraint(lessThanOrEqualToConstant: 120),

            cardStack.centerYAnchor.constraint(equalTo: statusCard.centerYAnchor),
            cardStack.leadingAnchor.constraint(equalTo: statusCard.leadingAnchor, constant: 14),
            cardStack.trailingAnchor.constraint(equalTo: statusCard.trailingAnchor, constant: -14),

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

    func windowWillStartLiveResize(_ notification: Notification) {
        beginLiveResize(at: NSEvent.mouseLocation)
    }

    func beginLiveResize(at pointer: NSPoint) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        liveResize = PlayerWindowResize(frame: window.frame, pointer: pointer)
    }

    func windowDidResize(_ notification: Notification) {
        guard let window, let liveResize, !adjustingOrigin else { return }
        let frame = window.frame
        let x = liveResize.originX(width: frame.width, centered: window.resizeFlags.contains(.option))
        guard abs(x - frame.minX) >= 0.5 else { return }
        adjustingOrigin = true
        defer { adjustingOrigin = false }
        window.setFrameOrigin(NSPoint(x: x, y: frame.minY))
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        liveResize = nil
    }

    // The divider and tool rail do not scale with the Android image.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard let geometry = canvas.geometry, geometry.width > 0, geometry.height > 0,
              !sender.styleMask.contains(.fullScreen) else { return frameSize }
        let proposed = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize)).size
        let aspect = CGFloat(geometry.width) / CGFloat(geometry.height)
        let canvasSize = NSSize(width: proposed.width - Self.sidebarWidth, height: proposed.height)
        let height = liveResize?.canvasHeight(proposed: canvasSize, aspect: aspect) ?? canvasSize.height
        return playerFrameSize(window: sender, height: height, aspect: aspect)
    }

    private func playerFrameSize(window: NSWindow, height: CGFloat, aspect: CGFloat) -> NSSize {
        let minimum = max(Self.minimumCanvasHeight, Self.minimumCanvasWidth / aspect)
        let canvasHeight = max(minimum, height)
        let content = NSSize(width: (canvasHeight * aspect).rounded() + Self.sidebarWidth,
                             height: canvasHeight.rounded())
        return window.frameRect(forContentRect: NSRect(origin: .zero, size: content)).size
    }

    private func resizeCanvasForGeometry() {
        guard let window, liveResize == nil, !window.styleMask.contains(.fullScreen),
              let geometry = canvas.geometry, geometry.width > 0, geometry.height > 0 else { return }
        let frame = window.frame
        let content = window.contentRect(forFrameRect: frame)
        let aspect = CGFloat(geometry.width) / CGFloat(geometry.height)
        let size = playerFrameSize(window: window, height: content.height, aspect: aspect)
        guard size != frame.size else { return }
        window.setFrame(NSRect(origin: frame.origin, size: size), display: true)
    }

    @objc private func press(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        switch key {
        case "mapping": showMappingEditor()
        case "sync": onSyncToggle?()
        case "files": onOpenFileTransfer?()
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
        case "audio":
            // The bundled controller exposes microphone control but no setAudio RPC.
            // Toggle the guest volume without interrupting the display connection.
            guard let process = observedProcess, process.avdId == endpoint.avd,
                  process.pid == endpoint.pid, process.port == endpoint.console else {
                window?.subtitle = "无法核对音量控制目标"
                break
            }
            guard !process.commandLine.split(whereSeparator: \.isWhitespace).contains("-no-audio") else {
                window?.subtitle = "音频已在启动时关闭，请在实例设置中开启后重启"
                break
            }
            Task { [weak self, adbPath] in
                guard await ProcessMonitor.matchesGuest(process, adbPath: adbPath),
                      let self, !closed else {
                    self?.window?.subtitle = "无法核对音量控制目标"
                    return
                }
                let result = await ShellRunner.run(executable: adbPath, arguments: [
                    "-s", "emulator-\(process.port)", "shell", "input", "keyevent", "KEYCODE_VOLUME_MUTE"
                ], timeoutSeconds: 4)
                if !result.succeeded { window?.subtitle = "切换静音失败，请检查 ADB 连接" }
            }
        case "gps":
            let alert = NSAlert()
            alert.messageText = "设置虚拟 GPS"
            alert.informativeText = "输入纬度、经度和海拔，使用逗号分隔。"
            let field = NSTextField(string: "0,0,0")
            field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
            alert.accessoryView = field
            alert.addButton(withTitle: "应用")
            alert.addButton(withTitle: "取消")
            guard let window else { return }
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn else { return }
                guard let gps = EmulatorProto.GpsState(coordinates: field.stringValue) else {
                    window.subtitle = "GPS 坐标无效"
                    return
                }
                guard let input = self?.canvas.input else {
                    window.subtitle = "模拟器尚未连接"
                    return
                }
                Task { [weak self] in
                    do {
                        try await input.setGps(gps)
                        guard self?.canvas.input === input else { return }
                        window.subtitle = "GPS · \(gps.latitude), \(gps.longitude)"
                    } catch {
                        guard self?.canvas.input === input else { return }
                        window.subtitle = "GPS 设置失败，\(error.localizedDescription)"
                    }
                }
            }
        case "save":
            guard let image = canvas.currentImage(), let window else { return }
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
        let editor = KeyMappingEditorController(initial: saved ?? KeyMapping.defaultMapping(), image: canvas.currentImage()) { [weak self] mapping in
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
        if operationStatusActive && !retryable { return }
        if retryable {
            showingBootOverlay = false
            stopBootTracking()
            bootOverlay.hideImmediately()
        }
        let suppressCardForBoot = showingBootOverlay && !retryable
        notice.stringValue = text
        statusCard.isHidden = text.isEmpty || suppressCardForBoot
        retry.isHidden = !retryable
        if !text.isEmpty && !retryable && !suppressCardForBoot {
            spinner.startAnimation(nil)
            spinner.isHidden = false
        } else {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }
        controls.forEach { $0.isEnabled = text.isEmpty && !showingBootOverlay }
        onStatus?(text.isEmpty ? "原生播放中" : retryable ? "连接失败" : "连接中")
    }

    func showOperationStatus(_ text: String, completed: Bool = false, failed: Bool = false) {
        let token = UUID()
        operationStatusToken = token
        operationStatusActive = true
        notice.stringValue = text
        statusCard.isHidden = false
        retry.isHidden = true
        if completed || failed {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
            notice.textColor = failed
                ? NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.40, alpha: 1)
                : NSColor(calibratedRed: 0.30, green: 0.92, blue: 0.68, alpha: 1)
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, self.operationStatusToken == token else { return }
                self.operationStatusActive = false
                self.statusCard.isHidden = true
                self.notice.textColor = NSColor(calibratedWhite: 0.94, alpha: 1)
                self.controls.forEach { $0.isEnabled = !self.showingBootOverlay }
            }
        } else {
            notice.textColor = NSColor(calibratedWhite: 0.94, alpha: 1)
            spinner.isHidden = false
            spinner.startAnimation(nil)
            controls.forEach { $0.isEnabled = false }
        }
    }

    func updateBootState(adbReady: Bool, bootCompleted: Bool) {
        guard showingBootOverlay else { return }
        if adbReady {
            bootOverlay.advance(to: .startingServices)
        }
        if bootCompleted {
            markGuestBootCompleted()
        }
    }

    private func startBootPolling() {
        guard showingBootOverlay, !guestBootCompleted, bootPollTask == nil,
              let process = observedProcess else { return }
        let adb = adbPath
        let serial = "emulator-\(process.port)"
        bootPollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.closed, self.showingBootOverlay, !self.guestBootCompleted else { return }
                let state = await ShellRunner.run(
                    executable: adb,
                    arguments: ["-s", serial, "get-state"],
                    timeoutSeconds: 2
                )
                guard !Task.isCancelled else { return }
                if state.succeeded, state.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "device" {
                    self.bootOverlay.advance(to: .startingServices)
                    let boot = await ShellRunner.run(
                        executable: adb,
                        arguments: ["-s", serial, "shell", "getprop", "sys.boot_completed"],
                        timeoutSeconds: 2
                    )
                    guard !Task.isCancelled else { return }
                    if boot.succeeded, boot.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                        self.markGuestBootCompleted()
                        return
                    }
                }
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    private func markGuestBootCompleted() {
        guard !guestBootCompleted else { return }
        guestBootCompleted = true
        bootCompletedAt = Date()
        bootPollTask?.cancel()
        bootPollTask = nil
        bootOverlay.advance(to: .loadingLauncher)
        maybeDismissBootOverlay()
        if showingBootOverlay, bootFallbackTask == nil {
            // Safety timeout: even if the home screen is completely black, dismiss after 1.6s.
            bootFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1600))
                guard let self, !Task.isCancelled, !self.closed else { return }
                self.dismissBootOverlay()
            }
        }
    }

    private func maybeDismissBootOverlay() {
        guard showingBootOverlay else { return }
        if guestBootCompleted {
            if receivedNonBlankFrame {
                dismissBootOverlay()
            } else if let completedAt = bootCompletedAt, Date().timeIntervalSince(completedAt) >= 1.6 {
                dismissBootOverlay()
            }
        } else if !noBootAnim, receivedNonBlankFrame {
            // User explicitly enabled Android's native boot animation; hand over once pixels appear.
            dismissBootOverlay()
        }
    }

    private func dismissBootOverlay() {
        guard showingBootOverlay else { return }
        showingBootOverlay = false
        stopBootTracking()
        bootOverlay.finishAndFadeOut { [weak self] in
            guard let self, !self.closed else { return }
            self.controls.forEach { $0.isEnabled = self.canvas.input != nil }
        }
    }

    private func stopBootTracking() {
        bootPollTask?.cancel()
        bootPollTask = nil
        bootFallbackTask?.cancel()
        bootFallbackTask = nil
    }

    func focus() {
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvas)
        NSApp.activate()
    }

    @objc private func reconnect() {
        failures = 0
        if !guestBootCompleted, observedProcess != nil {
            showingBootOverlay = true
            bootOverlay.startBootAnimation(initialStage: .connectingEngine)
        }
        start()
    }

    func start(after prior: Task<PlayerInput?, Never>? = nil) {
        guard !closed, streamTask == nil else { return }
        if showingBootOverlay {
            bootOverlay.startBootAnimation(initialStage: .connectingEngine)
            startBootPolling()
        }
        status("正在连接模拟器…")
        streamTask = Task {
            if let prior { release = await prior.value }
            defer { streamTask = nil }
            while !Task.isCancelled {
                do {
                    let client = try await endpoint.connect()
                    guard !closed else { client.close(); return }
                    if showingBootOverlay {
                        bootOverlay.advance(to: .bootingKernel)
                        startBootPolling()
                    }
                    if let transport = client as? GRPCTransport { transport.frameAdmission = frameAdmission }
                    frameAdmission.update(focused: window?.isKeyWindow ?? true, miniaturized: window?.isMiniaturized ?? false)
                    let pasteFallback: (() async throws -> Void)? = observedProcess.map { process in
                        { [adbPath] in
                            guard await ProcessMonitor.matchesGuest(process, adbPath: adbPath) else {
                                throw TransportError.identity
                            }
                            let result = await ShellRunner.run(
                                executable: adbPath,
                                arguments: ["-s", "emulator-\(process.port)", "shell", "input", "keyevent", "279"],
                                timeoutSeconds: 4
                            )
                            guard result.succeeded else { throw TransportError.unavailable }
                        }
                    }
                    let input = PlayerInputQueue(client, pasteFallback: pasteFallback)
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
        if showingBootOverlay {
            bootOverlay.advance(to: .bootingKernel)
            if !receivedNonBlankFrame, !FrameLuminanceProbe.isBlankFrame(frame) {
                receivedNonBlankFrame = true
            }
            maybeDismissBootOverlay()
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
        guard mappingWatchTask == nil, observedProcess != nil,
              window?.isKeyWindow == true,
              KeyMappingStore().hasPerPackageMappings(avd: endpoint.avd) else { return }
        mappingWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshMappingPackage()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func stopMappingWatch() {
        mappingWatchTask?.cancel()
        mappingWatchTask = nil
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

    func windowDidBecomeKey(_ notification: Notification) {
        // Resume package polling only while this window can receive mapped input.
        frameAdmission.update(focused: true, miniaturized: false)
        startMappingWatch()
    }

    func windowDidResignKey(_ notification: Notification) {
        frameAdmission.update(focused: false, miniaturized: window?.isMiniaturized ?? false)
        canvas.cancelSynchronizedGesture()
        canvas.mapping?.stop()
        canvas.input?.releaseAll()
        stopMappingWatch()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        frameAdmission.update(focused: false, miniaturized: true)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        frameAdmission.update(focused: window?.isKeyWindow ?? false, miniaturized: false)
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        stopBootTracking()
        bootOverlay.hideImmediately()
        canvas.mapping?.stop()
        canvas.input?.releaseAll()
        canvas.clear()
        stopMappingWatch()
        streamTask?.cancel()
        onClose?()
    }

    func drained() async -> PlayerInput? {
        await streamTask?.value
        return release
    }
}

