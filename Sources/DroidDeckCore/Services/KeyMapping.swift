import Foundation
import AppKit

/// Coordinates are fractions of the visible Android image, excluding letterboxing.
struct MapPosition: Codable, Equatable {
    var x: Double
    var y: Double

    var valid: Bool { (0...1).contains(x) && (0...1).contains(y) }

    static func dragged(to point: CGPoint, in area: CGRect) -> MapPosition? {
        guard !area.isEmpty, area.width.isFinite, area.height.isFinite,
              point.x.isFinite, point.y.isFinite else { return nil }
        return MapPosition(x: min(1, max(0, (point.x - area.minX) / area.width)),
                           y: min(1, max(0, (point.y - area.minY) / area.height)))
    }

    func point(in area: CGRect) -> CGPoint {
        CGPoint(x: area.minX + area.width * x, y: area.minY + area.height * y)
    }

    func pixel(in layout: PlayerGeometry) -> TouchPixel? {
        let bounds = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
        let point = point(in: bounds)
        return layout.pixel(CGPoint(x: min(bounds.maxX - 1, max(0, point.x)),
                                    y: min(bounds.maxY - 1, max(0, point.y))), in: bounds)
    }
}

struct KeyMapping: Codable, Equatable {
    struct Skill: Codable, Equatable {
        var key: Int
        var position: MapPosition
        var tapsPerSecond: Int = 0
    }

    static let leftMouse = 1000, rightMouse = 1001, middleMouse = 1002
    static let directions = [13: CGPoint(x: 0, y: -1), 0: CGPoint(x: -1, y: 0),
                             1: CGPoint(x: 0, y: 1), 2: CGPoint(x: 1, y: 0)]
    // Mac virtual key codes stay stable across input sources, including IMEs.
    static let keys: [(code: Int, title: String)] = [
        (0,"A"), (11,"B"), (8,"C"), (2,"D"), (14,"E"), (3,"F"), (5,"G"), (4,"H"),
        (34,"I"), (38,"J"), (40,"K"), (37,"L"), (46,"M"), (45,"N"), (31,"O"),
        (35,"P"), (12,"Q"), (15,"R"), (1,"S"), (17,"T"), (32,"U"), (9,"V"),
        (13,"W"), (7,"X"), (16,"Y"), (6,"Z"), (29,"0"), (18,"1"), (19,"2"),
        (20,"3"), (21,"4"), (23,"5"), (22,"6"), (26,"7"), (28,"8"), (25,"9"),
        (49,"空格"), (36,"回车"), (48,"Tab"), (123,"←"), (124,"→"), (125,"↓"), (126,"↑"),
        (leftMouse,"左键"), (rightMouse,"右键"), (middleMouse,"中键")
    ]
    static let maxSkills = 7 // 0,1 for pointer/pinch, 2 for stick, 3...9 for skills
    var version = 1
    var stick: MapPosition? = MapPosition(x: 0.2, y: 0.76)
    var radiusPercent = 10
    var skills: [Skill] = []

    static func defaultMapping() -> KeyMapping {
        var mapping = KeyMapping()
        mapping.skills = [
            Skill(key: 38, position: .init(x: 0.78, y: 0.72)),
            Skill(key: 40, position: .init(x: 0.86, y: 0.62)),
            Skill(key: 37, position: .init(x: 0.88, y: 0.82))
        ]
        return mapping
    }

    var empty: Bool { stick == nil && skills.isEmpty }

    func validate() throws {
        guard version == 1, stick?.valid != false, (2...30).contains(radiusPercent),
              skills.count <= Self.maxSkills, Set(skills.map(\.key)).count == skills.count,
              skills.allSatisfy({ skill in
                  skill.position.valid && (0...15).contains(skill.tapsPerSecond)
                    && Self.keys.contains { $0.code == skill.key }
                    && (stick == nil || Self.directions[skill.key] == nil)
              }) else { throw MappingError.invalid }
    }

    func stickTarget(held: Set<Int>, layout: PlayerGeometry) -> TouchPixel? {
        guard let stick, layout.width > 0, layout.height > 0 else { return nil }
        let vector = held.compactMap { Self.directions[$0] }.reduce(CGPoint.zero) {
            CGPoint(x: $0.x + $1.x, y: $0.y + $1.y)
        }
        let distance = Double(min(layout.width, layout.height)) * Double(radiusPercent) / 100
        let scale = distance / max(1, hypot(vector.x, vector.y))
        return MapPosition(x: stick.x + vector.x * scale / Double(layout.width),
                           y: stick.y + vector.y * scale / Double(layout.height)).pixel(in: layout)
    }
}

enum MappingError: LocalizedError {
    case invalid, identity
    var errorDescription: String? {
        switch self {
        case .invalid: return "映射版本、按键或位置无效，请检查映射文件"
        case .identity: return "无法确认当前应用，请检查 ADB 连接并重试"
        }
    }
}

struct KeyMappingStore {
    var root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/DroidDeck/Keymaps")

    func url(avd: String, package: String) throws -> URL {
        for name in [avd, package] {
            guard name.wholeMatch(of: #/[A-Za-z0-9_.-]+/#) != nil, name != ".", name != ".." else {
                throw MappingError.identity
            }
        }
        return root.appendingPathComponent(avd).appendingPathComponent(package + ".json")
    }

    func load(avd: String, package: String) throws -> KeyMapping? {
        let path = try url(avd: avd, package: package)
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        let mapping = try JSONDecoder().decode(KeyMapping.self, from: data)
        try mapping.validate()
        return mapping
    }

    func save(_ mapping: KeyMapping, avd: String, package: String) throws {
        try mapping.validate()
        let path = try url(avd: avd, package: package)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(mapping).write(to: path, options: .atomic)
    }

    func delete(avd: String, package: String) throws {
        let path = try url(avd: avd, package: package)
        try? FileManager.default.removeItem(at: path)
    }

    /// Returns whether this AVD has any application-specific mapping file.
    /// `global.json` is intentionally excluded because it does not require
    /// foreground-package polling.
    func hasPerPackageMappings(avd: String) -> Bool {
        guard avd.wholeMatch(of: #/[A-Za-z0-9_.-]+/#) != nil else { return false }
        let directory = root.appendingPathComponent(avd, isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return false }
        return files.contains { url in
            guard url.pathExtension.lowercased() == "json", url.lastPathComponent != "global.json" else { return false }
            return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    static func focusedPackage(_ dump: String) -> String? {
        let lines = dump.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        func package(in line: String) -> String? {
            guard !line.localizedCaseInsensitiveContains("statusbar"),
                  !line.localizedCaseInsensitiveContains("notificationshade"),
                  !line.localizedCaseInsensitiveContains("null") else { return nil }
            // Android 7-15 commonly prints `u0 package/.Activity`, including
            // inside ActivityRecord when mCurrentFocus is absent.
            if let match = line.firstMatch(of: #/\bu\d+\s+([a-zA-Z][a-zA-Z0-9_.]*)\//#) {
                return String(match.1)
            }
            if let match = line.firstMatch(of: #/\b([a-zA-Z][a-zA-Z0-9_.]*)\/[a-zA-Z][a-zA-Z0-9_.$]*/#) {
                return String(match.1)
            }
            return nil
        }
        func uniquePackage(in selected: [String]) -> String? {
            let packages = selected.compactMap { package(in: String($0)) }
            let unique = Set(packages)
            return unique.count == 1 ? unique.first : nil
        }
        let current = lines.filter { $0.hasPrefix("mCurrentFocus=") }
        if let value = uniquePackage(in: current) { return value }
        // Android 11+ may expose only mFocusedApp or mFocusedWindow. Use the
        // fallback only when mCurrentFocus had no valid application candidate.
        let fallback = lines.filter { line in
            line.hasPrefix("mFocusedApp=") || line.hasPrefix("mFocusedWindow=")
        }
        return uniquePackage(in: fallback)
    }

    static func foreground(process: RunningProcessInfo, adbPath: String) async throws -> String {
        guard await ProcessMonitor.matchesGuest(process, adbPath: adbPath) else { throw MappingError.identity }
        try Task.checkCancellation()
        let serial = "emulator-\(process.port)"
        let commands = [
            ["-s", serial, "shell", "dumpsys", "window", "windows"],
            ["-s", serial, "shell", "dumpsys", "window"]
        ]
        for (index, arguments) in commands.enumerated() {
            let result = await ShellRunner.run(executable: adbPath, arguments: arguments, timeoutSeconds: 2)
            guard result.succeeded, ProcessMonitor.current(process) else { throw MappingError.identity }
            if let name = focusedPackage(result.stdout) { return name }
            // The second form is a compatibility fallback for Android 11+ where
            // some builds omit the detailed `windows` section.
            if index == 0 { continue }
        }
        throw MappingError.identity
    }
}

/// Only sends touch updates. No synthetic keyboard down events can remain held in Android.
@MainActor
final class MappingRouter {
    let mapping: KeyMapping
    private let input: PlayerInputQueue
    private let layout: PlayerGeometry
    private(set) var held = Set<Int>()
    private var repeats = [Int: Task<Void, Never>]()
    private var repeatEpoch = 0

    init(mapping: KeyMapping, input: PlayerInputQueue, layout: PlayerGeometry) throws {
        try mapping.validate()
        self.mapping = mapping
        self.input = input
        self.layout = layout
    }

    @discardableResult
    func down(_ key: Int, repeating: Bool = false) -> Bool {
        let direction = mapping.stick != nil && KeyMapping.directions[key] != nil
        let index = mapping.skills.firstIndex { $0.key == key }
        guard direction || index != nil else { return false }
        guard !repeating, held.insert(key).inserted else { return true }
        if direction {
            if let center = mapping.stick?.pixel(in: layout), !input.hasContact(2) {
                input.contact(2, at: center)
            }
            updateStick()
        } else if let index, let pixel = mapping.skills[index].position.pixel(in: layout) {
            let slot = Int32(3 + index)
            let rate = mapping.skills[index].tapsPerSecond
            input.contact(slot, at: pixel)
            if rate > 0 {
                let epoch = repeatEpoch
                repeats[key] = Task { [weak self, weak input] in
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: .milliseconds(32))
                            guard let self, self.repeatEpoch == epoch, !Task.isCancelled else { return }
                            input?.lift(slot)
                            try await Task.sleep(for: .milliseconds(1000 / rate - 32))
                            guard self.repeatEpoch == epoch, let input,
                                  !Task.isCancelled, input.canRepeat else { return }
                            input.contact(slot, at: pixel)
                        }
                    } catch { return }
                }
            }
        }
        return true
    }

    @discardableResult
    func up(_ key: Int) -> Bool {
        guard held.remove(key) != nil else { return false }
        repeats.removeValue(forKey: key)?.cancel()
        if let index = mapping.skills.firstIndex(where: { $0.key == key }) {
            input.lift(Int32(3 + index))
        } else { updateStick() }
        return true
    }

    private func updateStick() {
        if held.contains(where: { KeyMapping.directions[$0] != nil }),
           let target = mapping.stickTarget(held: held, layout: layout) {
            input.contact(2, at: target)
        } else { input.lift(2) }
    }

    func stop() {
        repeatEpoch &+= 1
        for job in repeats.values { job.cancel() }
        repeats.removeAll()
        held.removeAll()
        input.releaseAll()
    }

    deinit { for job in repeats.values { job.cancel() } }
}

/// The static frame stays local to this window. Dragging only edits a draft.
@MainActor
final class KeyMappingPreviewView: NSView {
    var mapping: KeyMapping { didSet { needsDisplay = true } }
    var onMoved: ((Int, MapPosition) -> Void)?
    private let image: CGImage?
    private var draggedIndex: Int?

    init(mapping: KeyMapping, image: CGImage?) {
        self.mapping = mapping
        self.image = image
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    var imageRect: CGRect {
        let layout = PlayerGeometry(width: image?.width ?? 16, height: image?.height ?? 9, rotation: 0)
        return layout.rect(in: bounds.insetBy(dx: 14, dy: 14))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let area = imageRect
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12)
        NSColor(calibratedRed: 0.06, green: 0.072, blue: 0.092, alpha: 1).setFill()
        bgPath.fill()
        NSColor.white.withAlphaComponent(0.10).setStroke()
        bgPath.lineWidth = 1
        bgPath.stroke()

        guard !area.isEmpty else { return }
        if let image, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.translateBy(x: area.minX, y: area.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: area.size))
            context.restoreGState()
        } else {
            NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.18, alpha: 1).setFill()
            NSBezierPath(roundedRect: area, xRadius: 6, yRadius: 6).fill()
        }

        // Crisp subtle frame around device image
        NSColor.white.withAlphaComponent(0.16).setStroke()
        let framePath = NSBezierPath(rect: area)
        framePath.lineWidth = 1
        framePath.stroke()

        if let stick = mapping.stick {
            drawJoystick(at: stick.point(in: area), in: area)
        }
        for (index, skill) in mapping.skills.enumerated() {
            let keyName = KeyMapping.keys.first { $0.code == skill.key }?.title ?? "\(index + 1)"
            drawSkillMarker(
                index: index + 1,
                keyTitle: keyName,
                rate: skill.tapsPerSecond,
                at: skill.position.point(in: area)
            )
        }
    }

    private func drawJoystick(at center: CGPoint, in area: CGRect) {
        let radius = max(24, min(area.width, area.height) * CGFloat(mapping.radiusPercent) / 100.0)
        let outerRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        let outer = NSBezierPath(ovalIn: outerRect)
        NSColor(calibratedRed: 0.16, green: 0.56, blue: 0.98, alpha: 0.16).setFill()
        outer.fill()
        outer.lineWidth = 1.4
        outer.setLineDash([4, 3], count: 2, phase: 0)
        NSColor(calibratedRed: 0.35, green: 0.72, blue: 1.0, alpha: 0.85).setStroke()
        outer.stroke()

        let coreR: CGFloat = 15
        let core = NSBezierPath(ovalIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2))
        NSColor(calibratedRed: 0.14, green: 0.48, blue: 0.95, alpha: 0.92).setFill()
        core.fill()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        core.lineWidth = 1.5
        core.stroke()

        let label = NSAttributedString(string: "WASD", attributes: [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .heavy),
            .foregroundColor: NSColor.white
        ])
        let sz = label.size()
        label.draw(at: CGPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2))
    }

    private func drawSkillMarker(index: Int, keyTitle: String, rate: Int, at center: CGPoint) {
        let r: CGFloat = 14
        let glow = NSBezierPath(ovalIn: CGRect(x: center.x - r - 2.5, y: center.y - r - 2.5, width: (r + 2.5) * 2, height: (r + 2.5) * 2))
        NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.14, alpha: 0.22).setFill()
        glow.fill()

        let disc = NSBezierPath(ovalIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
        NSColor(calibratedRed: 0.12, green: 0.13, blue: 0.16, alpha: 0.88).setFill()
        disc.fill()
        NSColor(calibratedRed: 0.98, green: 0.65, blue: 0.18, alpha: 1.0).setStroke()
        disc.lineWidth = 2.0
        disc.stroke()

        let fontSize: CGFloat = keyTitle.count > 2 ? 8.5 : 11
        let label = NSAttributedString(string: keyTitle, attributes: [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
            .foregroundColor: NSColor.white
        ])
        let sz = label.size()
        label.draw(at: CGPoint(x: center.x - sz.width / 2, y: center.y - sz.height / 2))

        // Index corner badge
        let badgeR: CGFloat = 6.5
        let bx = center.x + r * 0.72
        let by = center.y - r * 0.72
        let badge = NSBezierPath(ovalIn: CGRect(x: bx - badgeR, y: by - badgeR, width: badgeR * 2, height: badgeR * 2))
        NSColor(calibratedRed: 0.98, green: 0.62, blue: 0.14, alpha: 1).setFill()
        badge.fill()
        let idxLabel = NSAttributedString(string: "\(index)", attributes: [
            .font: NSFont.systemFont(ofSize: 8.5, weight: .heavy),
            .foregroundColor: NSColor.black
        ])
        let isz = idxLabel.size()
        idxLabel.draw(at: CGPoint(x: bx - isz.width / 2, y: by - isz.height / 2))

        if rate > 0 {
            let hzText = NSAttributedString(string: "\(rate)Hz", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .bold),
                .foregroundColor: NSColor(calibratedRed: 0.32, green: 0.95, blue: 0.72, alpha: 1)
            ])
            let hsz = hzText.size()
            let pillRect = CGRect(x: center.x - hsz.width / 2 - 4, y: center.y + r + 2, width: hsz.width + 8, height: hsz.height + 2)
            NSColor.black.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4).fill()
            hzText.draw(at: CGPoint(x: center.x - hsz.width / 2, y: center.y + r + 3))
        }
    }

    func skillIndex(at point: CGPoint) -> Int? {
        let area = imageRect
        guard !area.isEmpty else { return nil }
        func distance(_ index: Int) -> CGFloat {
            let center = mapping.skills[index].position.point(in: area)
            return hypot(center.x - point.x, center.y - point.y)
        }
        guard let nearest = mapping.skills.indices.reversed().min(by: { distance($0) < distance($1) }),
              distance(nearest) <= 14 else { return nil }
        return nearest
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(nil)
        draggedIndex = skillIndex(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        guard let index = draggedIndex, mapping.skills.indices.contains(index),
              let position = MapPosition.dragged(to: convert(event.locationInWindow, from: nil), in: imageRect)
        else { return }
        mapping.skills[index].position = position
        onMoved?(index, position)
    }

    override func mouseUp(with event: NSEvent) { draggedIndex = nil }
}

@MainActor
final class KeyMappingEditorController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private let preview: KeyMappingPreviewView
    private let initial: KeyMapping
    private let onSave: (KeyMapping) -> Void
    private let onDisable: () -> Void
    var onClose: (() -> Void)?
    private var keyFields = [NSTextField]()
    private var positionFields = [(NSTextField, NSTextField, NSTextField)]()

    init(initial: KeyMapping, image: CGImage? = nil, onSave: @escaping (KeyMapping) -> Void, onDisable: @escaping () -> Void) {
        self.preview = KeyMappingPreviewView(mapping: initial, image: image)
        self.initial = initial
        self.onSave = onSave
        self.onDisable = onDisable
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 640),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 560, height: 380)
        window.title = "键鼠映射配置"
        window.appearance = NSAppearance(named: .darkAqua)
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(calibratedRed: 0.075, green: 0.086, blue: 0.106, alpha: 1)
        super.init(window: window)
        window.delegate = self
        build()
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    private func build() {
        guard let root = window?.contentView else { return }
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor(calibratedRed: 0.075, green: 0.086, blue: 0.106, alpha: 1).cgColor

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 10
        content.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 8, right: 4)
        content.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: "拖动琥珀色键位调整技能坐标，或直接编辑下方 0~1 归一化坐标 · 蓝色虚线圈为 WASD 摇杆")
        title.font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
        title.textColor = NSColor(calibratedWhite: 0.93, alpha: 1)
        title.lineBreakMode = .byWordWrapping
        title.maximumNumberOfLines = 3
        content.addArrangedSubview(title)

        let help = NSTextField(labelWithString: "支持 A-Z、数字、方向键或鼠标键 · 连点频率 0~15 Hz（0 表示按住不连点）")
        help.font = NSFont.systemFont(ofSize: 11.5)
        help.textColor = NSColor(calibratedWhite: 0.62, alpha: 1)
        content.addArrangedSubview(help)

        preview.heightAnchor.constraint(equalToConstant: 320).isActive = true
        content.addArrangedSubview(preview)
        preview.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -8).isActive = true

        for (index, skill) in initial.skills.enumerated() {
            let row = NSStackView()
            row.spacing = 8
            row.alignment = .centerY
            row.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
            row.wantsLayer = true
            row.layer?.backgroundColor = NSColor(calibratedRed: 0.115, green: 0.130, blue: 0.160, alpha: 1).cgColor
            row.layer?.cornerRadius = 9
            row.layer?.borderWidth = 0.8
            row.layer?.borderColor = NSColor.white.withAlphaComponent(0.08).cgColor

            let badge = NSTextField(labelWithString: "技能 \(index + 1)")
            badge.font = NSFont.systemFont(ofSize: 12, weight: .bold)
            badge.textColor = NSColor(calibratedRed: 0.98, green: 0.65, blue: 0.18, alpha: 1)
            badge.widthAnchor.constraint(equalToConstant: 48).isActive = true

            let key = NSTextField(string: KeyMapping.keys.first { $0.code == skill.key }?.title ?? "")
            key.placeholderString = "键名"
            key.alignment = .center
            key.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
            key.widthAnchor.constraint(equalToConstant: 66).isActive = true

            let x = NSTextField(string: String(format: "%.3f", skill.position.x))
            x.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            x.widthAnchor.constraint(equalToConstant: 68).isActive = true

            let y = NSTextField(string: String(format: "%.3f", skill.position.y))
            y.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            y.widthAnchor.constraint(equalToConstant: 68).isActive = true

            let rate = NSTextField(string: "\(skill.tapsPerSecond)")
            rate.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            rate.alignment = .center
            rate.widthAnchor.constraint(equalToConstant: 50).isActive = true

            func dimLabel(_ s: String) -> NSTextField {
                let l = NSTextField(labelWithString: s)
                l.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
                l.textColor = NSColor(calibratedWhite: 0.64, alpha: 1)
                return l
            }

            row.addArrangedSubview(badge)
            row.addArrangedSubview(dimLabel("按键")); row.addArrangedSubview(key)
            row.addArrangedSubview(dimLabel("X")); row.addArrangedSubview(x)
            row.addArrangedSubview(dimLabel("Y")); row.addArrangedSubview(y)
            row.addArrangedSubview(dimLabel("连点 Hz")); row.addArrangedSubview(rate)
            content.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -8).isActive = true

            x.delegate = self
            y.delegate = self
            key.delegate = self
            rate.delegate = self
            keyFields.append(key)
            positionFields.append((x, y, rate))
        }
        preview.onMoved = { [weak self] index, position in
            guard let self, self.positionFields.indices.contains(index) else { return }
            self.positionFields[index].0.stringValue = String(format: "%.3f", position.x)
            self.positionFields[index].1.stringValue = String(format: "%.3f", position.y)
        }
        let note = NSTextField(labelWithString: "提示：无效按键或越界数值会阻止保存，关闭窗口则放弃本次草稿。")
        note.font = NSFont.systemFont(ofSize: 11)
        note.textColor = NSColor(calibratedWhite: 0.54, alpha: 1)
        content.addArrangedSubview(note)

        scroll.documentView = content
        content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scroll)

        let bar = NSStackView()
        bar.spacing = 10
        bar.translatesAutoresizingMaskIntoConstraints = false
        let disable = NSButton(title: "停用映射", target: self, action: #selector(disableMapping))
        disable.bezelStyle = .rounded
        let save = NSButton(title: "保存并启用", target: self, action: #selector(saveMapping))
        save.bezelStyle = .rounded
        save.bezelColor = NSColor(calibratedRed: 0.06, green: 0.72, blue: 0.52, alpha: 1)
        save.contentTintColor = .white
        save.keyEquivalent = "\r"
        bar.addArrangedSubview(disable)
        bar.addArrangedSubview(save)
        root.addSubview(bar)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -14),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        if let index = keyFields.firstIndex(where: { $0 === field }) {
            if let key = KeyMapping.keys.first(where: { $0.title.caseInsensitiveCompare(field.stringValue) == .orderedSame }) {
                preview.mapping.skills[index].key = key.code
            }
            return
        }
        guard let index = positionFields.firstIndex(where: { $0.0 === field || $0.1 === field || $0.2 === field }) else { return }
        let fields = positionFields[index]
        if let x = Double(fields.0.stringValue), let y = Double(fields.1.stringValue) {
            let position = MapPosition(x: x, y: y)
            if position.valid { preview.mapping.skills[index].position = position }
        }
        if let rate = Int(fields.2.stringValue), (0...15).contains(rate) {
            preview.mapping.skills[index].tapsPerSecond = rate
        }
    }

    @objc private func saveMapping() {
        var result = initial
        var skills = [KeyMapping.Skill]()
        for (index, fields) in positionFields.enumerated() {
            guard let key = KeyMapping.keys.first(where: { $0.title.caseInsensitiveCompare(keyFields[index].stringValue) == .orderedSame }),
                  let x = Double(fields.0.stringValue), let y = Double(fields.1.stringValue),
                  let rate = Int(fields.2.stringValue) else { NSSound.beep(); return }
            skills.append(.init(key: key.code, position: .init(x: x, y: y), tapsPerSecond: rate))
        }
        result.skills = skills
        do { try result.validate(); onSave(result); close() } catch { NSSound.beep() }
    }

    @objc private func disableMapping() { onDisable(); close() }
    func show() { showWindow(nil); NSApp.activate() }
    func windowWillClose(_ notification: Notification) { onClose?() }
}
