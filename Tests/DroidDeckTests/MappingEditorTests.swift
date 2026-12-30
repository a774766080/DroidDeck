import AppKit
import Testing
@testable import DroidDeckCore

struct MappingEditorTests {
    @Test("拖动坐标按真实画面归一化并限制边界")
    func dragBounds() {
        let area = CGRect(x: 28, y: 40, width: 320, height: 180)
        #expect(MapPosition.dragged(to: .zero, in: area) == MapPosition(x: 0, y: 0))
        #expect(MapPosition.dragged(to: CGPoint(x: 600, y: 1200), in: area) == MapPosition(x: 1, y: 1))
        #expect(MapPosition.dragged(to: CGPoint(x: 188, y: 85), in: area) == MapPosition(x: 0.5, y: 0.25))
        #expect(MapPosition.dragged(to: .zero, in: .zero) == nil)
        #expect(MapPosition.dragged(to: CGPoint(x: CGFloat.nan, y: 0), in: area) == nil)
    }

    @Test("无截图时按横屏预览，重叠点优先命中顶层，空白不选择")
    @MainActor
    func hitTesting() {
        var mapping = KeyMapping.defaultMapping()
        mapping.skills[0].position = mapping.skills[1].position
        let preview = KeyMappingPreviewView(mapping: mapping, image: nil)
        preview.frame = CGRect(x: 0, y: 0, width: 500, height: 400)
        let area = preview.imageRect
        #expect(area.width * 9 == area.height * 16)
        #expect(preview.skillIndex(at: mapping.skills[1].position.point(in: area)) == 1)
        #expect(preview.skillIndex(at: mapping.skills[2].position.point(in: area)) == 2)
        #expect(preview.skillIndex(at: .zero) == nil)
        preview.mapping.skills.removeAll()
        #expect(preview.skillIndex(at: area.origin) == nil)
    }

    @Test("竖屏编辑器在黑边内保持比例，拖动后保存对应技能")
    @MainActor
    func dragAndSave() throws {
        _ = NSApplication.shared
        let context = try #require(CGContext(data: nil, width: 90, height: 160, bitsPerComponent: 8,
                                             bytesPerRow: 360, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try #require(context.makeImage())
        let initial = KeyMapping.defaultMapping()
        var saved: KeyMapping?
        let editor = KeyMappingEditorController(initial: initial, image: image, onSave: { saved = $0 }, onDisable: {})
        let root = try #require(editor.window?.contentView)
        root.layoutSubtreeIfNeeded()
        let scroll = try #require(root.subviews.compactMap { $0 as? NSScrollView }.first)
        let content = try #require(scroll.documentView as? NSStackView)
        let preview = try #require(content.arrangedSubviews.compactMap { $0 as? KeyMappingPreviewView }.first)
        let area = preview.imageRect
        #expect(area.width > 0 && area.width * 16 == area.height * 9)
        #expect(preview.visibleRect.height > 0)
        func event(_ type: NSEvent.EventType, at position: MapPosition) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: preview.convert(position.point(in: area), to: nil),
                                            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                            eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let target = MapPosition(x: 0.4, y: 0.25)
        preview.mouseDown(with: try event(.leftMouseDown, at: initial.skills[1].position))
        preview.mouseDragged(with: try event(.leftMouseDragged, at: target))
        preview.mouseUp(with: try event(.leftMouseUp, at: target))
        #expect(saved == nil)
        let bar = try #require(root.subviews.compactMap { $0 as? NSStackView }.first)
        let button = try #require(bar.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.keyEquivalent == "\r" })
        button.performClick(nil)
        var expected = initial
        expected.skills[1].position = target
        #expect(saved == expected)
    }
}
