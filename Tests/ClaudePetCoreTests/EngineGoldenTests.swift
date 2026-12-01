import Foundation
import Testing
@testable import ClaudePetCore

/// FNV-1a 64: a stable, dependency-free hash for pinning output recorded once. Not `Hasher`, which
/// is reseeded every process.
struct FNV1a {
    var h: UInt64 = 0xcbf2_9ce4_8422_2325
    mutating func add<S: Sequence>(_ bytes: S) where S.Element == UInt8 {
        for b in bytes { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
    }
    mutating func add(_ frame: [[UInt8]]) { for row in frame { add(row); add([0xFF]) } }
    mutating func add(_ s: String) { add(Array(s.utf8)); add([0xFE]) }
}

/// Both animation engines replayed for a fixed seed and clock, hashed frame by frame and pinned to
/// the value origin/main produced before `nextStateTable(for:)`, `motion(for:)`/`sprites` and
/// `AnimationRate.maxStep` were pulled out of them. The replay tests in `LiveSnapshotTests` read
/// those same tables back, so they can't see a change that moves the engine and the published data
/// together; this can. Covers every mood and every sky (rain, lightning and a forced strike and
/// confetti included), mid-sequence mood and sky switches, and a 0.7 s stall every 97 steps that
/// hits the `maxStep` clamp. Shown failing once with `maxStep` at 0.6. Re-pin only for a deliberate
/// change to what the pet or sky draws.
@MainActor
struct EngineGoldenTests {
    static let pinned: UInt64 = 0x9a91_a94c_e455_f22f   // recorded on origin/main 6b23241

    private static func dt(_ i: Int) -> Double { i % 97 == 96 ? 0.7 : 1.0 / 15.0 }
    private static let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func enginesDrawWhatOriginMainDrew() {
        var fnv = FNV1a()
        for e in MascotEmotion.allCases {
            let m = MascotEngine(seed: 0xC1A0DE)
            m.setEmotion(e)
            var t = Self.t0
            m.advance(to: t)
            for i in 0..<2_000 {
                t = t.addingTimeInterval(Self.dt(i)); m.advance(to: t)
                fnv.add("\(m.currentState)"); fnv.add(m.currentFrame)
            }
        }
        do {
            let m = MascotEngine(seed: 0xC1A0DE)
            var t = Self.t0
            m.advance(to: t)
            for i in 0..<4_000 {
                if i % 211 == 0 { m.setEmotion(MascotEmotion.allCases[(i / 211) % MascotEmotion.allCases.count]) }
                t = t.addingTimeInterval(Self.dt(i)); m.advance(to: t)
                fnv.add("\(m.currentState)"); fnv.add(m.currentFrame)
            }
        }
        for c in WeatherCondition.allCases {
            let w = WeatherEngine(seed: 9)
            w.setCondition(c)
            var t = Self.t0
            w.advance(to: t)
            for i in 0..<1_500 {
                if i == 700 { w.trigger(.lightningStrike) }
                if i == 900 { w.trigger(.confetti) }
                t = t.addingTimeInterval(Self.dt(i)); w.advance(to: t)
                fnv.add(w.currentFrame)
            }
        }
        do {
            let w = WeatherEngine(seed: 9)
            var t = Self.t0
            w.advance(to: t)
            for i in 0..<3_000 {
                if i % 173 == 0 { w.setCondition(WeatherCondition.allCases[(i / 173) % WeatherCondition.allCases.count]) }
                t = t.addingTimeInterval(Self.dt(i)); w.advance(to: t)
                fnv.add(w.currentFrame)
            }
        }
        for c in WeatherCondition.allCases { fnv.add(WeatherEngine.staticFrame(for: c)) }
        #expect(fnv.h == Self.pinned, "0x\(String(fnv.h, radix: 16))")
    }
}
