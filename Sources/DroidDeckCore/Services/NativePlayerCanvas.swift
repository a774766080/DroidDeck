import AppKit
import Metal
import QuartzCore

@MainActor
final class NativePlayerCanvas: NSView, @preconcurrency NSTextInputClient {
    var mapping: MappingRouter?
    var input: PlayerInputQueue?
    var onDropFiles: (([URL]) -> Void)?
    var syncBegin: ((SyncPoint) -> Bool)?
    var syncMove: ((SyncPoint) -> Void)?
    var syncEnd: ((SyncPoint?) -> Void)?
    var syncCancel: (() -> Void)?
    private var syncingTouch = false
    private(set) var geometry: PlayerGeometry?
    private(set) var image: CGImage?
    private var latestPixels: Data?
    private var latestPixelSize = CGSize.zero
    /// The Metal path is enabled when a device and drawable are available. The
    /// CoreGraphics image remains available for mapping-editor previews and
    /// screenshot export, while normal frame presentation bypasses NSView
    /// bitmap drawing.
    private var metalDevice: MTLDevice?
    private var metalLayer: CAMetalLayer?
    private var metalTexture: MTLTexture?
    private var metalPipeline: MTLRenderPipelineState?
    private var metalCommandQueue: MTLCommandQueue?
    private var metalFrameSize = CGSize.zero
    private var marked = NSAttributedString()
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
        configureMetal()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL])
        configureMetal()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else {
            return []
        }
        return .copy
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                             options: [.urlReadingFileURLsOnly: true]) ?? []
        let urls = objects.compactMap { object -> URL? in
            if let url = object as? URL { return url }
            if let nsURL = object as? NSURL { return nsURL as URL }
            return nil
        }.filter { $0.isFileURL }
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    private func configureMetal() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return }
        let source = """
        #include <metal_stdlib>
        using namespace metal;
        struct Vertex { float2 position; float2 uv; };
        struct Out { float4 position [[position]]; float2 uv; };
        vertex Out dd_vertex(const device Vertex *v [[buffer(0)]], uint id [[vertex_id]]) {
            Out o; o.position = float4(v[id].position, 0, 1); o.uv = v[id].uv; return o;
        }
        fragment float4 dd_fragment(Out in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
            constexpr sampler s(address::clamp_to_edge, filter::linear);
            return float4(tex.sample(s, in.uv).rgb, 1.0);
        }
        """
        guard let library = try? device.makeLibrary(source: source, options: nil) else { return }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "dd_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "dd_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return }

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        self.layer = layer
        self.wantsLayer = true
        metalDevice = device
        metalLayer = layer
        metalCommandQueue = queue
        metalPipeline = pipeline
    }

    override var wantsUpdateLayer: Bool { metalLayer != nil }

    private func syncMetalDrawableMetrics() {
        guard let layer = metalLayer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        layer.contentsScale = scale
        layer.drawableSize = CGSize(
            width: max(1, (bounds.width * scale).rounded()),
            height: max(1, (bounds.height * scale).rounded())
        )
    }

    override func layout() {
        super.layout()
        syncMetalDrawableMetrics()
        if metalLayer != nil {
            _ = renderMetal()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncMetalDrawableMetrics()
        if metalLayer != nil {
            _ = renderMetal()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncMetalDrawableMetrics()
        if metalLayer != nil {
            _ = renderMetal()
        }
    }

    override func updateLayer() {
        _ = renderMetal()
    }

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
        latestPixels = nil
        latestPixelSize = .zero
        geometry = nil
        metalTexture = nil
        metalFrameSize = .zero
        if metalLayer != nil {
            _ = renderMetal()
        } else {
            needsDisplay = true
        }
    }

    func present(_ frame: EmulatorFrame) throws {
        let (pixelCount, pixelCountOverflow) = frame.width.multipliedReportingOverflow(by: frame.height)
        let (byteCount, byteCountOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard frame.width > 0, frame.height > 0,
              !pixelCountOverflow, !byteCountOverflow,
              frame.pixels.count >= byteCount else {
            throw TransportError.malformed
        }
        let layout = PlayerGeometry(width: frame.width, height: frame.height, rotation: frame.rotation)
        if geometry != layout {
            cancelSynchronizedGesture()
            // Rotation invalidates every active slot, including pinch and
            // mapped contacts. Releasing only the primary finger leaves a
            // secondary slot held in the guest.
            input?.releaseAll()
        }
        geometry = layout
        latestPixels = frame.pixels
        latestPixelSize = CGSize(width: frame.width, height: frame.height)
        // Metal presents directly from the frame bytes. Construct a CGImage
        // only when a screenshot or mapping editor explicitly requests one.
        if metalLayer == nil {
            image = makeCurrentImage()
            guard image != nil else { throw TransportError.malformed }
        } else {
            image = nil
        }
        uploadMetal(frame)
        if metalLayer != nil {
            syncMetalDrawableMetrics()
            _ = renderMetal()
        } else {
            needsDisplay = true
        }
    }

    func currentImage() -> CGImage? {
        if let image { return image }
        image = makeCurrentImage()
        return image
    }

    private func makeCurrentImage() -> CGImage? {
        guard let pixels = latestPixels,
              latestPixelSize.width > 0, latestPixelSize.height > 0,
              let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: Int(latestPixelSize.width), height: Int(latestPixelSize.height), bitsPerComponent: 8,
                       bitsPerPixel: 32, bytesPerRow: Int(latestPixelSize.width) * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue |
                                                CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private func uploadMetal(_ frame: EmulatorFrame) {
        guard let device = metalDevice else { return }
        if metalTexture == nil || metalFrameSize != CGSize(width: frame.width, height: frame.height) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,
                                                                       width: frame.width,
                                                                       height: frame.height,
                                                                       mipmapped: false)
            descriptor.usage = [.shaderRead]
            metalTexture = device.makeTexture(descriptor: descriptor)
            metalFrameSize = CGSize(width: frame.width, height: frame.height)
        }
        guard let texture = metalTexture else { return }
        frame.pixels.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(0, 0, frame.width, frame.height),
                            mipmapLevel: 0, withBytes: base, bytesPerRow: frame.width * 4)
        }
    }

    @discardableResult
    private func renderMetal() -> Bool {
        guard let layer = metalLayer,
              let pipeline = metalPipeline, let queue = metalCommandQueue,
              bounds.width > 0, bounds.height > 0,
              let drawable = layer.nextDrawable(), let command = queue.makeCommandBuffer(),
              let encoder = command.makeRenderCommandEncoder(descriptor: {
                  let descriptor = MTLRenderPassDescriptor()
                  descriptor.colorAttachments[0].texture = drawable.texture
                  descriptor.colorAttachments[0].loadAction = .clear
                  descriptor.colorAttachments[0].storeAction = .store
                  descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0.055, green: 0.065, blue: 0.082, alpha: 1)
                  return descriptor
              }()) else { return false }
        if let texture = metalTexture {
            let area = geometry?.rect(in: bounds) ?? bounds
            let scale = layer.contentsScale
            let width = max(1, layer.drawableSize.width)
            let height = max(1, layer.drawableSize.height)
            func x(_ value: CGFloat) -> Float { Float((value * scale / width) * 2 - 1) }
            func y(_ value: CGFloat) -> Float { Float(1 - (value * scale / height) * 2) }
            let vertices: [Float] = [
                x(area.minX), y(area.minY), 0, 0,
                x(area.maxX), y(area.minY), 1, 0,
                x(area.minX), y(area.maxY), 0, 1,
                x(area.maxX), y(area.maxY), 1, 1
            ]
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(vertices, length: vertices.count * MemoryLayout<Float>.size, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        if renderMetal() { return }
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
        // While composing, Space, Return and arrow keys select IME candidates.
        if hasMarkedText() {
            interpretKeyEvents([event])
            return
        }
        if mapping?.down(Int(event.keyCode)) == true { return }
        switch event.keyCode {
        case 53: input?.key("GoBack")
        case 115: input?.key("GoHome")
        case 48 where event.modifierFlags.contains(.option): input?.key("AppSwitch")
        case 36: input?.key("Enter")
        case 48: input?.key("Tab")
        case 49: input?.key(" ")
        case 51: input?.key("Backspace")
        case 123: input?.key("ArrowLeft")
        case 124: input?.key("ArrowRight")
        case 125: input?.key("ArrowDown")
        case 126: input?.key("ArrowUp")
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
        guard !value.isEmpty else { return }
        // The emulator gRPC `text` field is ASCII-only. Keep the fast path for
        // ordinary desktop typing, and use clipboard paste for Unicode text so
        // Chinese, emoji and IME-composed strings are delivered losslessly.
        let asciiText = value.unicodeScalars.allSatisfy {
            $0.value == 9 || $0.value == 10 || (0x20...0x7E).contains($0.value)
        }
        if asciiText && value.utf8.count <= 1024 { input?.text(value) } else { input?.paste(value) }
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
        case #selector(NSResponder.deleteBackward(_:)): input?.key("Backspace")
        case #selector(NSResponder.insertNewline(_:)): input?.key("Enter")
        case #selector(NSResponder.cancelOperation(_:)): input?.key("GoBack")
        default: break
        }
    }
}

