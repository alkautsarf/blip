// Plays pixel-art animation at almost no CPU cost.
//
// Redrawing a SwiftUI Canvas on a timeline lays out the whole notch on
// every frame. Here each picture is drawn once, kept as an image, and
// shown by a plain CALayer; a frame only swaps the image or moves the
// layer, and does nothing at all when neither changed. The timer stops
// while the notch can't be seen (fullscreen app, locked screen).
import AppKit
import SwiftUI

struct Sprite: Equatable {
    /// Names the picture. Same name, same picture.
    var name: String
    /// Offset from the resting place, in points. Positive y is down.
    var x: CGFloat = 0
    var y: CGFloat = 0
    var mirrored = false
}

struct SpriteView: NSViewRepresentable {
    let size: CGSize
    /// Frames start on whole multiples of 1/fps, so poses derived from
    /// the clock are never skipped or shown twice.
    let fps: Double
    let sprite: @MainActor (Date) -> Sprite
    let picture: @MainActor (Sprite) -> AnyView

    func makeNSView(context: Context) -> SpriteNSView { SpriteNSView() }
    func updateNSView(_ view: SpriteNSView, context: Context) { view.show(self) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SpriteNSView, context: Context) -> CGSize? { size }
}

@MainActor
final class SpriteNSView: NSView {
    private static var pictures: [String: CGImage] = [:]

    private let spriteLayer = CALayer()
    private var content: SpriteView?
    private var shown: Sprite?
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        spriteLayer.contentsGravity = .topLeft
        layer?.addSublayer(spriteLayer)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ content: SpriteView) {
        if self.content?.fps != content.fps { stopTimer() }
        self.content = content
        updateTimer()
        render()
    }

    // MARK: - Visibility

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(
                self, selector: #selector(visibilityChanged),
                name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
        }
        visibilityChanged()
    }

    @objc private func visibilityChanged() {
        updateTimer()
        render()
    }

    override func layout() {
        super.layout()
        shown = nil
        render()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        shown = nil
        render()
    }

    private func updateTimer() {
        guard let content, window?.occlusionState.contains(.visible) == true else { return stopTimer() }
        guard timer == nil else { return }
        let step = 1 / content.fps
        let next = (Date().timeIntervalSinceReferenceDate / step).rounded(.up) * step + 0.002
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: next), interval: step, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.render() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Drawing

    private func render() {
        guard let content, let window else { return }
        let sprite = content.sprite(Date())
        guard sprite != shown else { return }
        let scale = window.backingScaleFactor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if sprite.name != shown?.name {
            spriteLayer.contentsScale = scale
            spriteLayer.contents = Self.image(for: sprite, in: content, scale: scale)
        }
        // Whole pixels only, or the pixel art blurs.
        func snap(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        spriteLayer.bounds = CGRect(origin: .zero, size: Self.pictureSize(content.size))
        spriteLayer.anchorPoint = CGPoint(x: 0.5, y: 1)
        spriteLayer.position = CGPoint(
            x: snap(sprite.x) + spriteLayer.bounds.width / 2,
            y: bounds.height - snap(sprite.y)
        )
        spriteLayer.transform = CATransform3DMakeScale(sprite.mirrored ? -1 : 1, 1, 1)
        CATransaction.commit()
        shown = sprite
    }

    private static func pictureSize(_ size: CGSize) -> CGSize {
        CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    private static func image(for sprite: Sprite, in content: SpriteView, scale: CGFloat) -> CGImage? {
        let key = "\(sprite.name)|\(content.size.width)x\(content.size.height)@\(scale)"
        if let known = pictures[key] { return known }
        let full = pictureSize(content.size)
        let renderer = ImageRenderer(
            content: content.picture(sprite)
                .frame(width: content.size.width, height: content.size.height)
                .frame(width: full.width, height: full.height, alignment: .topLeading)
        )
        renderer.scale = scale
        let image = renderer.cgImage
        pictures[key] = image
        return image
    }
}
