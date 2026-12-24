// Decides what the pet does. It doesn't draw: PetView asks for the pose
// of the moment and shows it.
//
// Most moods are three animations: "typeIn" gets the laptop, "type"
// repeats, "typeOut" puts it away. Every In starts and every Out ends in
// the same resting pose, so any mood can follow any other without a jump.
import AppKit

enum PetMood: String {
    case idle, think, type, many, wait, error, read, sleep

    var enter: String { rawValue + "In" }
    var exit: String { self == .sleep ? "wakeUp" : rawValue + "Out" }
    /// The user should see these right away.
    var isUrgent: Bool { self == .wait || self == .error }
    /// Moving between these waits for the running animation to finish:
    /// sessions start and stop all day.
    var isWork: Bool { self == .think || self == .type || self == .many }
}

/// Something that plays once, between two moods.
enum PetMoment: String {
    case hello, done, milestone
}

struct PetScene: Equatable {
    var mood: PetMood
    /// Room to stroll in the closed notch, in points.
    var lane: CGFloat = 0
    /// In the open notch the pet stands next to text and can't be anywhere
    /// but home.
    var isOpen = false
}

struct PetPose: Equatable {
    var frame: Int
    /// Distance from home, in points.
    var x: CGFloat = 0
    var mirrored = false
    /// Seconds until the next change.
    var holds: TimeInterval
}

@MainActor
final class PetActor {
    static let sleepsAfter: TimeInterval = 10 * 60
    /// Played one at a time between rests, shuffled like a deck of cards.
    static let routines = [
        "look", "stretch", "yawn", "wave", "coffee", "music", "book",
        "skate", "workout", "meditate", "box", "gum", "butterfly", "plant", "juggle",
    ]
    /// The feet are drawn for exactly this pace; any other one slides.
    private static let stride: CGFloat = 3
    /// Clock times are too large to add up step lengths exactly.
    private static let rounding: TimeInterval = 1e-5

    private enum Kind { case enter, loop, exit, moment, rest, routine, walk, turn }

    private struct Play {
        var kind: Kind
        var steps: [PetArt.Step]
        var x: CGFloat = 0
        /// Points moved per step.
        var stride: CGFloat = 0
        var mirrored = false
        var speed: Double = 1
        var seconds: TimeInterval { steps.reduce(0) { $0 + $1.seconds } / speed }
        var endX: CGFloat { x + stride * CGFloat(steps.count) }
    }

    private let art = PetArt.shared
    private var play: Play
    private var started: TimeInterval = 0
    private var lastAsked: TimeInterval = -.infinity
    private var idleSince: TimeInterval = 0
    /// The mood whose In has been played and whose Out is still to come.
    private var inside: PetMood?
    private var moments: [PetMoment] = []
    private var deck: [String] = []
    private var strollsNext = true

    init() {
        play = Play(kind: .rest, steps: PetArt.shared.clips["idle"]!)
    }

    func celebrate(_ moment: PetMoment) {
        switch moment {
        case .hello:     if moments.isEmpty { moments = [.hello] }
        case .done:      if !moments.contains(.milestone) { moments = [.done] }
        case .milestone: moments = [.milestone]
        }
    }

    func pose(at date: Date, in scene: PetScene, reduceMotion: Bool = false) -> PetPose {
        let now = date.timeIntervalSinceReferenceDate
        let mood = resolve(scene, now)
        // Hidden for a while, or just launched: start in the right mood
        // instead of catching up on everything missed.
        if reduceMotion || now < lastAsked || now - lastAsked > 3 {
            settle(into: mood, now)
        }
        lastAsked = now
        if reduceMotion { return PetPose(frame: play.steps[0].frame, holds: 1) }

        if mood.isUrgent { moments = [] }
        if mood != .idle { moments.removeAll { $0 == .hello } }
        interrupt(for: mood, scene, now)
        while now - started + Self.rounding >= play.seconds {
            let end = started + play.seconds
            start(next(for: mood, scene), end)
        }
        return currentPose(now)
    }

    // MARK: - What to show

    /// The mood asked for, or sleep once nothing has happened for a while.
    private func resolve(_ scene: PetScene, _ now: TimeInterval) -> PetMood {
        if scene.mood != .idle || scene.isOpen || !moments.isEmpty || idleSince == 0 || now < idleSince { idleSince = now }
        return scene.mood == .idle && now - idleSince >= Self.sleepsAfter ? .sleep : scene.mood
    }

    private func settle(into mood: PetMood, _ now: TimeInterval) {
        moments = []
        inside = mood == .idle ? nil : mood
        start(mood == .idle ? rest() : clip(mood.rawValue, .loop), now)
    }

    /// Cuts the running animation short when the mood changed.
    private func interrupt(for mood: PetMood, _ scene: PetScene, _ now: TimeInterval) {
        switch play.kind {
        case .exit:
            return
        case .enter:
            // Undo what was played so far, twice as fast.
            guard let current = inside, current != mood, !(current.isWork && mood.isWork) else { return }
            let done = play.steps.prefix(stepIndex(now) + 1)
            inside = nil
            start(Play(kind: .exit, steps: done.reversed(), speed: 2), now)
        case .loop:
            guard let inside, inside != mood || !moments.isEmpty else { return }
            if inside.isWork, mood.isWork, moments.isEmpty { return }
            start(leave(inside, for: mood), now)
        case .moment:
            if mood.isUrgent { start(next(for: mood, scene), now) }
        case .rest, .routine, .walk, .turn:
            let mayStroll = mood == .idle && scene.lane > 0
            if mayStroll, moments.isEmpty { return }
            if play.kind == .rest, mood == .idle, moments.isEmpty { return }
            let x = currentPose(now).x
            if x > 0, !scene.isOpen {
                if play.stride < 0, play.speed > 1 { return }   // already running home
                var run = walk(from: x, steps: Int(x / Self.stride), direction: -1)
                run.speed = 3
                start(run, now)
            } else if play.kind == .turn, !scene.isOpen {
                return
            } else {
                start(next(for: mood, scene, atHome: true), now)
            }
        }
    }

    private func next(for mood: PetMood, _ scene: PetScene, atHome: Bool = false) -> Play {
        if !atHome, play.kind == .walk || play.kind == .turn, let onward = continueStroll() { return onward }
        if let current = inside {
            if current == mood, moments.isEmpty { return clip(mood.rawValue, .loop) }
            return leave(current, for: mood)
        }
        if !moments.isEmpty { return clip(moments.removeFirst().rawValue, .moment) }
        if mood != .idle {
            inside = mood
            return clip(mood.enter, .enter)
        }
        guard play.kind == .rest, scene.lane > 0 else { return rest() }
        let steps = Int(scene.lane / Self.stride) / walkCycle.count * walkCycle.count
        defer { strollsNext.toggle() }
        if strollsNext, steps > 0 { return walk(from: 0, steps: steps, direction: 1) }
        if deck.isEmpty { deck = Self.routines.shuffled() }
        return clip(deck.removeLast(), .routine)
    }

    // MARK: - Pieces

    private func clip(_ name: String, _ kind: Kind) -> Play {
        Play(kind: kind, steps: art.clips[name] ?? art.clips["idle"]!)
    }

    private func rest() -> Play { clip("idle", .rest) }

    private func leave(_ mood: PetMood, for next: PetMood) -> Play {
        inside = nil
        var play = clip(mood.exit, .exit)
        // The notch just opened: don't keep the user waiting.
        if next.isUrgent || next == .read { play.speed = 2 }
        return play
    }

    private var walkCycle: [PetArt.Step] { art.clips["walk"]! }

    private func walk(from x: CGFloat, steps: Int, direction: CGFloat) -> Play {
        let cycle = walkCycle
        return Play(
            kind: .walk, steps: (0..<steps).map { cycle[$0 % cycle.count] },
            x: x, stride: Self.stride * direction, mirrored: direction < 0
        )
    }

    /// Out, turn around, back home, turn around.
    private func continueStroll() -> Play? {
        switch play.kind {
        case .walk:
            return Play(kind: .turn, steps: art.clips["turn"]!, x: play.endX, mirrored: play.mirrored, speed: play.speed > 1 ? 2 : 1)
        case .turn where !play.mirrored && play.x > 0:
            return walk(from: play.x, steps: Int(play.x / Self.stride), direction: -1)
        default:
            return nil
        }
    }

    private func start(_ next: Play, _ now: TimeInterval) {
        play = next
        started = now
    }

    private func stepIndex(_ now: TimeInterval) -> Int {
        var left = (now - started + Self.rounding) * play.speed
        for (i, step) in play.steps.enumerated() {
            if left < step.seconds { return i }
            left -= step.seconds
        }
        return play.steps.count - 1
    }

    private func currentPose(_ now: TimeInterval) -> PetPose {
        let i = stepIndex(now)
        let end = play.steps.prefix(i + 1).reduce(0) { $0 + $1.seconds } / play.speed
        return PetPose(
            frame: play.steps[i].frame,
            x: play.x + play.stride * CGFloat(i),
            mirrored: play.mirrored,
            holds: started + end - now
        )
    }
}
