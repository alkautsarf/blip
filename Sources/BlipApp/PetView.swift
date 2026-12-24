// Shows the pet at almost no CPU cost.
//
// Redrawing a SwiftUI Canvas on a timeline lays out the whole notch on
// every frame. Here a plain CALayer shows ready-made pictures: a frame
// only swaps the image or moves the layer, and does nothing at all when
// neither changed. The timer stops while the notch can't be seen
// (fullscreen app, locked screen).
import AppKit
import SwiftUI

struct Pet: View {
    /// Asked on every tick: what the pet shows at this moment.
    let pose: @MainActor (Date) -> PetPose
    /// How far the pet may stroll, in points. 0 keeps it at home.
    var lane: CGFloat = 0

    @State private var opacity: Double = 1

    var body: some View {
        PetLayer(pose: pose)
            .frame(width: PetArt.size.width, height: PetArt.size.height)
            .opacity(opacity)
            // Reserve the whole lane so the pet doesn't overlap its
            // neighbors. Leading alignment keeps home at the left edge.
            .frame(width: max(PetArt.size.width, PetArt.bodyWidth + lane), alignment: .leading)
            .onAppear {
                // Appearing with a lane means the notch just closed. The
                // header swap would slide the pet in from outside the
                // pill, so hide it until that motion settles.
                guard lane > 0 else { return }
                opacity = 0
                withAnimation(.easeInOut(duration: 0.55).delay(0.35)) { opacity = 1 }
            }
    }
}

private struct PetLayer: NSViewRepresentable {
    let pose: @MainActor (Date) -> PetPose

    func makeNSView(context: Context) -> PetNSView { PetNSView() }
    func updateNSView(_ view: PetNSView, context: Context) { view.show(pose) }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PetNSView, context: Context) -> CGSize? { PetArt.size }
}

@MainActor
final class PetNSView: NSView {
    /// A change of state shows up after at most this long, even while
    /// the current picture is held for longer.
    private static let longestWait: TimeInterval = 0.25

    private let sprite = CALayer()
    private var pose: (@MainActor (Date) -> PetPose)?
    private var shown: PetPose?
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        sprite.bounds = CGRect(origin: .zero, size: PetArt.size)
        // The pet mirrors around its own middle, not the canvas's: its
        // props reach out to the right.
        sprite.anchorPoint = CGPoint(x: PetArt.bodyWidth / 2 / PetArt.size.width, y: 0)
        sprite.magnificationFilter = .nearest
        layer?.addSublayer(sprite)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ pose: @escaping @MainActor (Date) -> PetPose) {
        self.pose = pose
        tick()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        if let window {
            center.addObserver(
                self, selector: #selector(tick),
                name: NSWindow.didChangeOcclusionStateNotification, object: window
            )
        }
        tick()
    }

    @objc private func tick() {
        timer?.invalidate()
        timer = nil
        guard let pose, window?.occlusionState.contains(.visible) == true else { return }
        let next = pose(Date())
        draw(next)
        let wait = min(max(next.holds, 0.01), Self.longestWait)
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = min(0.02, wait / 10)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func draw(_ pose: PetPose) {
        guard pose.frame != shown?.frame || pose.x != shown?.x || pose.mirrored != shown?.mirrored else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if pose.frame != shown?.frame { sprite.contents = PetArt.shared.image(pose.frame) }
        sprite.position = CGPoint(x: pose.x + PetArt.bodyWidth / 2, y: 0)
        sprite.transform = CATransform3DMakeScale(pose.mirrored ? -1 : 1, 1, 1)
        CATransaction.commit()
        shown = pose
    }
}
