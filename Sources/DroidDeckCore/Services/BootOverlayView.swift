import AppKit
import Foundation
import QuartzCore

/// Ordered boot milestones for the native emulator player splash overlay.
public enum BootStage: Int, Comparable, Equatable, Sendable {
    case connectingEngine = 0
    case bootingKernel = 1
    case startingServices = 2
    case loadingLauncher = 3
    case ready = 4

    public static func < (lhs: BootStage, rhs: BootStage) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .connectingEngine: return "正在连接虚拟引擎…"
        case .bootingKernel: return "正在引导 Android 内核…"
        case .startingServices: return "正在启动系统服务…"
        case .loadingLauncher: return "正在加载桌面画面…"
        case .ready: return "启动完成"
        }
    }

    /// Immediate target progress upon entering this stage.
    public var floorProgress: Double {
        switch self {
        case .connectingEngine: return 0.08
        case .bootingKernel: return 0.28
        case .startingServices: return 0.50
        case .loadingLauncher: return 0.86
        case .ready: return 1.0
        }
    }

    /// Soft asymptotic ceiling the progress bar creeps toward while waiting in this stage.
    public var ceilingProgress: Double {
        switch self {
        case .connectingEngine: return 0.25
        case .bootingKernel: return 0.46
        case .startingServices: return 0.82
        case .loadingLauncher: return 0.96
        case .ready: return 1.0
        }
    }
}

/// Pure, deterministic progress state machine for smooth monotonic boot progress.
public struct BootProgressModel: Equatable, Sendable {
    public private(set) var stage: BootStage
    public private(set) var progress: Double

    public init(stage: BootStage = .connectingEngine) {
        self.stage = stage
        self.progress = stage == .ready ? 1.0 : 0.03
    }

    /// Advances to a newer boot stage (never regresses backward).
    public mutating func advance(to newStage: BootStage) {
        if newStage > stage {
            stage = newStage
        }
        if newStage == .ready {
            progress = 1.0
        }
    }

    /// Advances `progress` smoothly over elapsed time `dt` (seconds).
    public mutating func tick(dt: Double) {
        guard dt > 0 else { return }
        if stage == .ready {
            progress = 1.0
            return
        }
        let target = stage.ceilingProgress
        let rate = progress < stage.floorProgress ? 3.2 : 0.28
        let factor = 1.0 - exp(-rate * dt)
        let next = progress + (target - progress) * factor
        progress = min(stage.ceilingProgress, max(progress, next))
    }

    public var percentage: Int {
        Int((min(1.0, max(0.0, progress)) * 100.0).rounded())
    }
}

/// Fast O(1) visual-blank detector used to avoid dismissing the boot splash onto a pitch-black frame.
public enum FrameLuminanceProbe {
    /// Returns `true` when the RGBA8888 frame is virtually all-black (e.g., before Android draws its first UI).
    public static func isBlankFrame(_ frame: EmulatorFrame) -> Bool {
        isBlankPixels(frame.pixels, width: frame.width, height: frame.height)
    }

    public static func isBlankPixels(_ pixels: Data, width: Int, height: Int) -> Bool {
        let expectedBytes = width * height * 4
        guard width >= 8, height >= 8, pixels.count >= expectedBytes else {
            return true
        }
        let cols = 8
        let rows = 8
        var litSamples = 0
        pixels.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for r in 0..<rows {
                let y = ((r + 1) * height) / (rows + 1)
                let rowOffset = y * width * 4
                for c in 0..<cols {
                    let x = ((c + 1) * width) / (cols + 1)
                    let idx = rowOffset + x * 4
                    let maxChannel = max(ptr[idx], max(ptr[idx + 1], ptr[idx + 2]))
                    if maxChannel >= 16 {
                        litSamples += 1
                        if litSamples >= 3 { return }
                    }
                }
            }
        }
        return litSamples < 3
    }
}

/// Native macOS CoreAnimation boot splash overlay rendered over the emulator canvas
/// while Android is booting (especially useful when `-no-boot-anim` is active).
@MainActor
final class BootOverlayView: NSView {
    private let backgroundGradient = CAGradientLayer()
    private let ambientGlow = CAGradientLayer()
    private let emblemHost = NSView()
    private let outerTrackRing = CAShapeLayer()
    private let pulseRing = CAShapeLayer()
    private let orbitContainer = CALayer()
    private let orbitArc = CAShapeLayer()
    private let iconBadge = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let specBadge = NSView()
    private let rootBadge = NSView()
    private let progressTrack = NSView()
    private let progressFill = NSView()
    private let progressFillGradient = CAGradientLayer()
    private let progressShimmer = CAGradientLayer()
    private var progressFillWidthConstraint: NSLayoutConstraint?
    private let stageLabel = NSTextField(labelWithString: "")
    private let percentLabel = NSTextField(labelWithString: "0%")
    private let footerLabel = NSTextField(labelWithString: "")

    private static let trackWidth: CGFloat = 224
    private static let trackHeight: CGFloat = 6

    private var model = BootProgressModel()
    private var tickTimer: Timer?
    private var lastTickTime: TimeInterval = 0
    private var isDismissing = false
    private var animationsActive = false

    init(displayName: String, androidVersionText: String, specsText: String, isRooted: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        setupLayers()
        setupContent(
            displayName: displayName,
            androidVersionText: androidVersionText,
            specsText: specsText,
            isRooted: isRooted
        )
        applyModelToUI()
    }

    required init?(coder: NSCoder) { nil }

    var currentStage: BootStage { model.stage }

    private func setupLayers() {
        backgroundGradient.colors = [
            NSColor(calibratedRed: 0.043, green: 0.063, blue: 0.094, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.059, green: 0.102, blue: 0.153, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.035, green: 0.047, blue: 0.075, alpha: 1).cgColor
        ]
        backgroundGradient.locations = [0.0, 0.48, 1.0]
        backgroundGradient.startPoint = CGPoint(x: 0.2, y: 1.0)
        backgroundGradient.endPoint = CGPoint(x: 0.8, y: 0.0)
        layer?.addSublayer(backgroundGradient)

        ambientGlow.type = .radial
        ambientGlow.colors = [
            NSColor(calibratedRed: 0.06, green: 0.76, blue: 0.56, alpha: 0.24).cgColor,
            NSColor(calibratedRed: 0.05, green: 0.62, blue: 0.82, alpha: 0.08).cgColor,
            NSColor.clear.cgColor
        ]
        ambientGlow.locations = [0.0, 0.48, 1.0]
        ambientGlow.startPoint = CGPoint(x: 0.5, y: 0.5)
        ambientGlow.endPoint = CGPoint(x: 1.0, y: 1.0)
        layer?.addSublayer(ambientGlow)
    }

    private func setupContent(displayName: String, androidVersionText: String, specsText: String, isRooted: Bool) {
        // Center animated emblem (124x124)
        emblemHost.wantsLayer = true
        emblemHost.translatesAutoresizingMaskIntoConstraints = false

        let center = CGPoint(x: 62, y: 62)

        outerTrackRing.path = CGPath(ellipseIn: CGRect(x: 10, y: 10, width: 104, height: 104), transform: nil)
        outerTrackRing.fillColor = NSColor.clear.cgColor
        outerTrackRing.strokeColor = NSColor.white.withAlphaComponent(0.09).cgColor
        outerTrackRing.lineWidth = 1.5
        emblemHost.layer?.addSublayer(outerTrackRing)

        pulseRing.bounds = CGRect(x: 0, y: 0, width: 104, height: 104)
        pulseRing.position = center
        pulseRing.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 104, height: 104), transform: nil)
        pulseRing.fillColor = NSColor.clear.cgColor
        pulseRing.strokeColor = NSColor(calibratedRed: 0.12, green: 0.85, blue: 0.68, alpha: 0.55).cgColor
        pulseRing.lineWidth = 1.5
        emblemHost.layer?.addSublayer(pulseRing)

        orbitContainer.bounds = CGRect(x: 0, y: 0, width: 104, height: 104)
        orbitContainer.position = center
        let arcPath = CGMutablePath()
        arcPath.addArc(center: CGPoint(x: 52, y: 52), radius: 52, startAngle: 0, endAngle: .pi * 0.62, clockwise: false)
        orbitArc.path = arcPath
        orbitArc.fillColor = NSColor.clear.cgColor
        orbitArc.strokeColor = NSColor(calibratedRed: 0.14, green: 0.88, blue: 0.72, alpha: 0.95).cgColor
        orbitArc.lineWidth = 2.6
        orbitArc.lineCap = .round
        orbitArc.shadowColor = NSColor(calibratedRed: 0.08, green: 0.85, blue: 0.75, alpha: 1).cgColor
        orbitArc.shadowOpacity = 0.85
        orbitArc.shadowRadius = 6
        orbitArc.shadowOffset = .zero
        orbitContainer.addSublayer(orbitArc)
        emblemHost.layer?.addSublayer(orbitContainer)

        // Glowing central squircle badge (66x66)
        iconBadge.wantsLayer = true
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        let iconGrad = CAGradientLayer()
        iconGrad.frame = CGRect(x: 0, y: 0, width: 66, height: 66)
        iconGrad.cornerRadius = 18
        iconGrad.colors = [
            NSColor(calibratedRed: 0.06, green: 0.78, blue: 0.55, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.05, green: 0.58, blue: 0.86, alpha: 1).cgColor
        ]
        iconGrad.startPoint = CGPoint(x: 0, y: 1)
        iconGrad.endPoint = CGPoint(x: 1, y: 0)
        iconBadge.layer?.addSublayer(iconGrad)
        iconBadge.layer?.cornerRadius = 18
        iconBadge.layer?.shadowColor = NSColor(calibratedRed: 0.06, green: 0.78, blue: 0.62, alpha: 1).cgColor
        iconBadge.layer?.shadowOpacity = 0.45
        iconBadge.layer?.shadowRadius = 16
        iconBadge.layer?.shadowOffset = CGSize(width: 0, height: -2)

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 28, weight: .semibold)
        let symbolView = NSImageView()
        symbolView.image = NSImage(systemSymbolName: "iphone.gen3", accessibilityDescription: "Android")?
            .withSymbolConfiguration(symbolConfig)
        symbolView.contentTintColor = .white
        symbolView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(symbolView)
        emblemHost.addSubview(iconBadge)

        NSLayoutConstraint.activate([
            emblemHost.widthAnchor.constraint(equalToConstant: 124),
            emblemHost.heightAnchor.constraint(equalToConstant: 124),
            iconBadge.widthAnchor.constraint(equalToConstant: 66),
            iconBadge.heightAnchor.constraint(equalToConstant: 66),
            iconBadge.centerXAnchor.constraint(equalTo: emblemHost.centerXAnchor),
            iconBadge.centerYAnchor.constraint(equalTo: emblemHost.centerYAnchor),
            symbolView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            symbolView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor)
        ])

        // Title & spec pills
        titleLabel.stringValue = displayName
        titleLabel.font = NSFont.systemFont(ofSize: 17, weight: .bold)
        titleLabel.textColor = .white
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        configurePill(
            specBadge,
            text: "\(androidVersionText) · \(specsText)",
            tint: NSColor.white.withAlphaComponent(0.75),
            fill: NSColor.white.withAlphaComponent(0.08),
            border: NSColor.white.withAlphaComponent(0.14)
        )
        configurePill(
            rootBadge,
            text: "ROOT · Magisk",
            tint: NSColor(calibratedRed: 0.78, green: 0.62, blue: 1.0, alpha: 1),
            fill: NSColor(calibratedRed: 0.58, green: 0.35, blue: 0.96, alpha: 0.22),
            border: NSColor(calibratedRed: 0.72, green: 0.52, blue: 1.0, alpha: 0.42)
        )
        rootBadge.isHidden = !isRooted

        let badgesRow = NSStackView(views: isRooted ? [specBadge, rootBadge] : [specBadge])
        badgesRow.orientation = .horizontal
        badgesRow.alignment = .centerY
        badgesRow.spacing = 6

        // Progress bar track + glowing gradient fill
        progressTrack.wantsLayer = true
        progressTrack.translatesAutoresizingMaskIntoConstraints = false
        progressTrack.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.10).cgColor
        progressTrack.layer?.cornerRadius = Self.trackHeight / 2
        progressTrack.layer?.borderWidth = 0.5
        progressTrack.layer?.borderColor = NSColor.white.withAlphaComponent(0.14).cgColor
        progressTrack.layer?.masksToBounds = true

        progressFill.wantsLayer = true
        progressFill.translatesAutoresizingMaskIntoConstraints = false
        progressFill.layer?.cornerRadius = Self.trackHeight / 2
        progressFill.layer?.masksToBounds = true

        progressFillGradient.colors = [
            NSColor(calibratedRed: 0.06, green: 0.78, blue: 0.55, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.08, green: 0.76, blue: 0.88, alpha: 1).cgColor,
            NSColor(calibratedRed: 0.28, green: 0.84, blue: 1.0, alpha: 1).cgColor
        ]
        progressFillGradient.startPoint = CGPoint(x: 0, y: 0.5)
        progressFillGradient.endPoint = CGPoint(x: 1, y: 0.5)
        progressFill.layer?.addSublayer(progressFillGradient)

        progressShimmer.colors = [
            NSColor.clear.cgColor,
            NSColor.white.withAlphaComponent(0.55).cgColor,
            NSColor.clear.cgColor
        ]
        progressShimmer.startPoint = CGPoint(x: 0, y: 0.5)
        progressShimmer.endPoint = CGPoint(x: 1, y: 0.5)
        progressFill.layer?.addSublayer(progressShimmer)

        progressTrack.addSubview(progressFill)
        let fillWidth = progressFill.widthAnchor.constraint(equalToConstant: 8)
        progressFillWidthConstraint = fillWidth

        let preferredTrackWidth = progressTrack.widthAnchor.constraint(equalToConstant: Self.trackWidth)
        preferredTrackWidth.priority = .dragThatCannotResizeWindow
        NSLayoutConstraint.activate([
            preferredTrackWidth,
            progressTrack.heightAnchor.constraint(equalToConstant: Self.trackHeight),
            progressFill.leadingAnchor.constraint(equalTo: progressTrack.leadingAnchor),
            progressFill.topAnchor.constraint(equalTo: progressTrack.topAnchor),
            progressFill.bottomAnchor.constraint(equalTo: progressTrack.bottomAnchor),
            fillWidth
        ])

        // Stage label + percentage row
        stageLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        stageLabel.textColor = NSColor.white.withAlphaComponent(0.84)
        stageLabel.lineBreakMode = .byTruncatingTail
        stageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        percentLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        percentLabel.textColor = NSColor(calibratedRed: 0.22, green: 0.88, blue: 0.74, alpha: 1)
        percentLabel.alignment = .right

        let progressMetaRow = NSStackView(views: [stageLabel, NSView(), percentLabel])
        progressMetaRow.orientation = .horizontal
        progressMetaRow.alignment = .centerY
        progressMetaRow.translatesAutoresizingMaskIntoConstraints = false
        let progressBlock = NSStackView(views: [progressTrack, progressMetaRow])
        progressMetaRow.widthAnchor.constraint(equalTo: progressTrack.widthAnchor).isActive = true
        progressBlock.orientation = .vertical
        progressBlock.alignment = .centerX
        progressBlock.spacing = 8

        let centerStack = NSStackView(views: [emblemHost, titleLabel, badgesRow, progressBlock])
        centerStack.orientation = .vertical
        centerStack.alignment = .centerX
        centerStack.spacing = 12
        centerStack.setCustomSpacing(16, after: emblemHost)
        centerStack.setCustomSpacing(26, after: badgesRow)
        centerStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(centerStack)

        footerLabel.stringValue = isRooted ? "DroidDeck · Magisk Root 已就绪" : "DroidDeck · Apple Silicon 原生引擎"
        footerLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        footerLabel.textColor = NSColor.white.withAlphaComponent(0.36)
        footerLabel.alignment = .center
        footerLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(footerLabel)

        NSLayoutConstraint.activate([
            centerStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            centerStack.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -10),
            centerStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 18),
            centerStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -18),
            footerLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            footerLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18)
        ])
    }

    private func configurePill(_ view: NSView, text: String, tint: NSColor, fill: NSColor, border: NSColor) {
        view.wantsLayer = true
        view.layer?.backgroundColor = fill.cgColor
        view.layer?.cornerRadius = 9
        view.layer?.borderWidth = 0.75
        view.layer?.borderColor = border.cgColor
        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = tint
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: view.topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -3),
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 9),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -9)
        ])
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backgroundGradient.frame = bounds
        let glowSize = max(bounds.width, bounds.height) * 0.95
        ambientGlow.frame = CGRect(
            x: (bounds.width - glowSize) * 0.5,
            y: (bounds.height - glowSize) * 0.5 + 30,
            width: glowSize,
            height: glowSize
        )
        progressFillGradient.frame = progressTrack.bounds
        progressShimmer.frame = CGRect(x: -70, y: 0, width: 70, height: Self.trackHeight)
        CATransaction.commit()
    }

    // MARK: - Lifecycle & Animation

    func startBootAnimation(initialStage: BootStage = .connectingEngine) {
        isDismissing = false
        isHidden = false
        alphaValue = 1.0
        layer?.setAffineTransform(.identity)
        model = BootProgressModel(stage: initialStage)
        applyModelToUI()
        startLayerAnimations()
        startTickTimer()
    }

    func advance(to stage: BootStage) {
        guard !isDismissing else { return }
        model.advance(to: stage)
        applyModelToUI()
    }

    func finishAndFadeOut(completion: (() -> Void)? = nil) {
        guard !isHidden, !isDismissing else {
            completion?()
            return
        }
        isDismissing = true
        model.advance(to: .ready)
        applyModelToUI()
        stopTickTimer()

        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, self.isDismissing else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.30
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isHidden = true
                    self.alphaValue = 1.0
                    self.isDismissing = false
                    self.stopLayerAnimations()
                    completion?()
                }
            })
        }
    }

    func hideImmediately() {
        isDismissing = false
        isHidden = true
        alphaValue = 1.0
        stopTickTimer()
        stopLayerAnimations()
    }

    private func startLayerAnimations() {
        guard !animationsActive else { return }
        animationsActive = true

        // 1. Continuous orbital arc spin
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -Double.pi * 2
        spin.duration = 1.85
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        orbitContainer.add(spin, forKey: "dd.orbit.spin")

        // 2. Concentric sonar pulse
        let pulseScale = CABasicAnimation(keyPath: "transform.scale")
        pulseScale.fromValue = 0.88
        pulseScale.toValue = 1.38
        let pulseOpacity = CABasicAnimation(keyPath: "opacity")
        pulseOpacity.fromValue = 0.55
        pulseOpacity.toValue = 0.0
        let pulseGroup = CAAnimationGroup()
        pulseGroup.animations = [pulseScale, pulseOpacity]
        pulseGroup.duration = 2.0
        pulseGroup.timingFunction = CAMediaTimingFunction(name: .easeOut)
        pulseGroup.repeatCount = .infinity
        pulseGroup.isRemovedOnCompletion = false
        pulseRing.add(pulseGroup, forKey: "dd.pulse")

        // 3. Soft breathing background aura
        let glowBreath = CABasicAnimation(keyPath: "opacity")
        glowBreath.fromValue = 0.55
        glowBreath.toValue = 1.0
        glowBreath.duration = 2.2
        glowBreath.autoreverses = true
        glowBreath.repeatCount = .infinity
        glowBreath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        glowBreath.isRemovedOnCompletion = false
        ambientGlow.add(glowBreath, forKey: "dd.glow")

        // 4. Progress bar shimmer sweep
        let shimmer = CABasicAnimation(keyPath: "position.x")
        shimmer.fromValue = -40
        shimmer.toValue = Self.trackWidth + 50
        shimmer.duration = 1.5
        shimmer.repeatCount = .infinity
        shimmer.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        shimmer.isRemovedOnCompletion = false
        progressShimmer.add(shimmer, forKey: "dd.shimmer")
    }

    private func stopLayerAnimations() {
        animationsActive = false
        orbitContainer.removeAllAnimations()
        pulseRing.removeAllAnimations()
        ambientGlow.removeAllAnimations()
        progressShimmer.removeAllAnimations()
    }

    private func startTickTimer() {
        stopTickTimer()
        lastTickTime = Date.timeIntervalSinceReferenceDate
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleTick()
            }
        }
    }

    private func stopTickTimer() {
        tickTimer?.invalidate()
        tickTimer = nil
    }

    private func handleTick() {
        let now = Date.timeIntervalSinceReferenceDate
        let dt = min(0.1, max(0.0, now - lastTickTime))
        lastTickTime = now
        model.tick(dt: dt)
        applyModelToUI()
    }

    private func applyModelToUI() {
        let width = max(Self.trackHeight, CGFloat(model.progress) * progressTrack.bounds.width)
        progressFillWidthConstraint?.constant = width
        stageLabel.stringValue = model.stage.label
        percentLabel.stringValue = "\(model.percentage)%"
    }

    /// Formats an AVD target like `"android-25"` into `"Android 7.1"` for display.
    static func friendlyAndroidVersion(target: String) -> String {
        let digits = target.split(separator: "-").last.flatMap { Int($0) }
        switch digits {
        case 25: return "Android 7.1"
        case 28: return "Android 9"
        case 29: return "Android 10"
        case 30: return "Android 11"
        case 31: return "Android 12"
        case 32: return "Android 12L"
        case 33: return "Android 13"
        case 34: return "Android 14"
        case 35: return "Android 15"
        case 36: return "Android 16"
        case let api?: return "Android API \(api)"
        default: return "Android"
        }
    }
}
