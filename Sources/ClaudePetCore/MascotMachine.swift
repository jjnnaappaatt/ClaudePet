import Foundation

/// Deterministic RNG so mascot behavior is testable.
struct SeededRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed == 0 ? 0x9E3779B97F4A7C15 : seed }
    mutating func next() -> UInt64 {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// Raw values are the names the live snapshot writes (`mascot.animation.states`).
public enum MascotState: String, CaseIterable, Sendable {
    case sit, blink, walk, hop, glance
}

/// Weighted-random idle state machine. Each state owns a frame sequence and a
/// per-frame duration; when a sequence finishes, the next state is chosen by weight.
public struct MascotMachine {
    private var rng: SeededRNG

    public init(seed: UInt64 = 0xC1A0_DE) { rng = SeededRNG(seed: seed) }

    public func frames(for state: MascotState, emotion: MascotEmotion = .neutral) -> [[[UInt8]]] {
        func f(_ eye: MascotArt.Eyes? = nil, leg: Int = 0, y: Int = 0) -> [[UInt8]] {
            MascotArt.face(emotion, eyeOverride: eye, legPhase: leg, yOffset: y)
        }
        switch state {
        case .sit:    return [f()]
        case .blink:  return [f(.closed), f()]
        case .walk:   return [f(leg: 1), f(), f(leg: 2), f()]
        case .hop:    return [f(), f(y: 2), f(y: 2), f()]
        case .glance: return [f(.lookLeft), f(), f(.lookRight), f()]   // the CLI's look-left/right poses
        }
    }

    public func frameDuration(for state: MascotState) -> Double {
        switch state {
        case .sit:    return 1.1
        case .blink:  return 0.11
        case .walk:   return 0.18
        case .hop:    return 0.14
        case .glance: return 0.55                             // unhurried look around
        }
    }

    /// Pick the next idle action, biased by mood: calm moods wander/hop, stressed moods stay
    /// put and just blink, sleeping holds still. The roll is drawn for every mood, sleeping
    /// included, so the RNG stream doesn't depend on which moods the pet passed through.
    public mutating func nextState(for emotion: MascotEmotion = .neutral) -> MascotState {
        let roll = Double(rng.next() % 1000) / 1000.0
        let table = Self.nextStateTable(for: emotion)
        return table.first { roll < $0.below }?.state ?? table[table.count - 1].state
    }

    /// The weights behind `nextState`, as cumulative bounds: the first row whose `below` exceeds a
    /// roll in [0, 1) is picked. One table for the engine and the live snapshot, which publishes it
    /// so the Desktop pane picks idle actions by the same odds instead of a copy that could drift.
    public static func nextStateTable(for emotion: MascotEmotion) -> [(state: MascotState, below: Double)] {
        switch emotion {
        case .sleeping:
            return [(.sit, 1)]                                     // hold the sleeping pose
        case .worried, .alarmed:
            return [(.sit, 0.7), (.blink, 1)]                      // anxious — no wandering
        case .exhausted:
            return [(.sit, 1)]                                     // spent; holds the slumped pose
        case .focused:
            return [(.sit, 0.85), (.blink, 1)]                     // head down, working
        case .happy, .celebrating:                                 // livelier
            return [(.sit, 0.30), (.blink, 0.60), (.glance, 0.75), (.walk, 0.88), (.hop, 1)]
        case .content:                                             // settled, but still looks about
            return [(.sit, 0.34), (.blink, 0.66), (.glance, 0.84), (.walk, 1)]
        case .neutral:                                             // idle mix with the odd look-around
            return [(.sit, 0.36), (.blink, 0.68), (.glance, 0.83), (.walk, 0.94), (.hop, 1)]
        }
    }
}
