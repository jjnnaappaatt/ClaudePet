import Foundation

/// What the animated sky does in one `WeatherCondition`, as data: the engine seeds itself from it, and
/// the live snapshot publishes it so the Desktop pane runs the same simulation. The sky is particles
/// (rain at random columns, clouds drifting at their own speeds), not a loop of frames, so this is
/// what can be shared without the two drifting apart. Optionals encode as explicit `null`.
public struct SkyMotion: Codable, Equatable, Sendable {
    public struct Cloud: Codable, Equatable, Sendable {
        /// Grid cells: `x` a column, `y` a row of the 16×22 sky; drawn at their floors.
        public var x: Double
        public var y: Double
        /// Columns per second; negative drifts left.
        public var vx: Double
        public var dark: Bool
        public var big: Bool
    }

    public struct Rain: Codable, Equatable, Sendable {
        public var drops: Int
        /// Base fall speed in rows per second; each drop takes it × a uniform pick in
        /// [2 − `jitter`, `jitter`).
        public var rowsPerSecond: Double
        public var jitter: Double
        /// Each drop is two rows tall (its row and the one above).
        public var tall: Bool
    }

    public struct Lightning: Codable, Equatable, Sendable {
        /// Seconds from entering the condition to the first flash.
        public var firstAfter: Double
        /// The next flash comes a uniform pick in [`everyMin`, `everyMax`) seconds after each one.
        public var everyMin: Double
        public var everyMax: Double
        /// How long the bolt shows, in seconds.
        public var flashSeconds: Double
    }

    /// The sun is drawn.
    public var sun: Bool
    /// When set, the sun's rays twinkle: shown while `floor(t × raysPerSecond)` is even, `t` the
    /// seconds animated so far. Null: the sun has no rays.
    public var raysPerSecond: Double?
    public var clouds: [Cloud]
    public var rain: Rain?
    public var lightning: Lightning?

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sun, forKey: .sun)
        try c.encode(raysPerSecond, forKey: .raysPerSecond)
        try c.encode(clouds, forKey: .clouds)
        try c.encode(rain, forKey: .rain)
        try c.encode(lightning, forKey: .lightning)
    }
}

/// The sky's sprites and constants, which no condition changes: cell offsets as `[row, col]`, the
/// palette index of each ink, and the edges clouds wrap at and rain respawns from.
public struct SkySprites: Codable, Equatable, Sendable {
    /// Absolute cells of the sun's disc, and of its rays.
    public var sun: [[Int]]
    public var rays: [[Int]]
    /// Offsets from a cloud's floored `(y, x)`; a big cloud adds `cloudBig` to `cloud`.
    public var cloud: [[Int]]
    public var cloudBig: [[Int]]
    /// Absolute cells of the lightning bolt.
    public var bolt: [[Int]]
    /// A cloud past `cols + wrapMargin` reappears at `−wrapMargin`, and the reverse.
    public var wrapMargin: Double
    /// A drop past the last row restarts at a uniform row in [−`respawnAbove`, 0) and a uniform
    /// column in [0, cols).
    public var respawnAbove: Double
    public var inkSun: UInt8
    public var inkCloudLight: UInt8
    public var inkCloudDark: UInt8
    public var inkRain: UInt8
    public var inkBolt: UInt8
}

/// Simulates the pet's ambient weather and rasterises it to a pixel frame — drawn by the app's
/// `PixelMatrixRenderer`, exactly like the mascot, so weather pixels align with the pet.
///
/// The grid is taller than the pet (16 wide × 22 tall) so the sky — sun, clouds, the top of the
/// rain — sits *above* the pet rather than on top of it. The pet is overlaid bottom-aligned, so it
/// stands beneath the weather.
///
/// Plain `@MainActor` class (not `@Observable`): it's mutated inside a `TimelineView` draw closure,
/// which drives the cadence — the same rationale as `MascotEngine`.
@MainActor
public final class WeatherEngine {
    public nonisolated static let cols = 16              // matches the mascot's width so pixels line up
    public nonisolated static let rows = 22              // taller than the pet → clear sky overhead
    private static let skyRows = 6           // rows of open sky above the bottom-aligned pet

    /// Palette indices the renderer maps to colors (see `Pal`). Mascot owns 1–8; weather owns 7,9–13.
    private enum Ink {
        static let rain: UInt8 = 7
        static let cloudLight: UInt8 = 9
        static let cloudDark: UInt8 = 10
        static let sun: UInt8 = 11
        static let bolt: UInt8 = 12
        static let confettiA: UInt8 = 13     // confetti also reuses coral(1), belly(2), white(4)
    }
    static let confettiPalette: [UInt8] = [1, 2, 4, 11, 13]

    /// Rain speeds in grid **rows per second**. They are capped by the frame rate, not by taste:
    /// `AnimationRate.standard` has to exceed the fastest of these or drops skip rows between frames
    /// and the rain stops reading as rain. `WeatherEngineTests` enforces the relationship — raise a
    /// speed past the frame rate and a test fails.
    nonisolated static let rainSpeedHeavy = 12.0
    private nonisolated static let rainSpeedJitter = 1.15
    /// The fastest a drop can actually fall, jitter included.
    public static let maxRainRowsPerSecond = rainSpeedHeavy * rainSpeedJitter

    /// The sprites every condition draws with; `drawSun`, `drawCloud` and `drawBolt` read them.
    public nonisolated static let sprites = SkySprites(
        sun: [[1, 1], [1, 2], [2, 1], [2, 2]],               // tucked top-left, well above the pet
        rays: [[0, 1], [1, 0], [3, 2], [2, 3]],
        cloud: [[0, 0], [0, 1], [0, -1], [-1, 0], [-1, 1]],  // a small puff
        cloudBig: [[0, 2], [0, -2], [1, 0], [1, 1], [1, -1]],// a wider lower row
        bolt: [[3, 11], [4, 11], [5, 10], [6, 11], [7, 10], [8, 10]],   // clear of the pet's body
        wrapMargin: 2, respawnAbove: 3,
        inkSun: Ink.sun, inkCloudLight: Ink.cloudLight, inkCloudDark: Ink.cloudDark,
        inkRain: Ink.rain, inkBolt: Ink.bolt)

    private struct Drop { var x, y, vy: Double; var tall: Bool }
    private struct Confetto { var x, y, vx, vy, life: Double; var color: UInt8 }
    private struct Cloud { var x, y, vx: Double; var dark: Bool; var big: Bool }

    private var rng: SeededRNG
    private var condition: WeatherCondition = .clearSky
    private var motion = WeatherEngine.motion(for: .clearSky)
    private var rain: [Drop] = []
    private var confetti: [Confetto] = []
    private var clouds: [Cloud] = []
    private var sunPhase = 0.0
    private var lightningTimer = 3.0          // seconds to the next ambient flash (heavyStorm)
    private var flashTTL = 0.0                // > 0 → a bolt is currently showing
    private var flashCount = 0               // diagnostics
    private var lastTick: Date?

    public private(set) var currentFrame: [[UInt8]]

    public init(seed: UInt64 = 0x57EA_7E) {  // distinct stream from the mascot's RNG
        rng = SeededRNG(seed: seed)
        currentFrame = Self.blank()
    }

    // MARK: - Public API (mirrors MascotEngine)

    /// Switch the steady weather. Reseeds rain/cloud pools to the new condition's targets; leaves
    /// confetti alone (it's event-driven, independent of the steady sky).
    public func setCondition(_ c: WeatherCondition) {
        guard c != condition else { return }
        condition = c
        motion = Self.motion(for: c)
        seedClouds()
        seedRain()
        if let l = motion.lightning { lightningTimer = l.firstAfter }
    }

    /// Fire a one-shot moment: a confetti burst, or a forced lightning strike.
    public func trigger(_ event: WeatherEvent) {
        switch event {
        case .confetti:
            for _ in 0..<22 {
                confetti.append(Confetto(x: rand(0, Double(Self.cols)), y: rand(-3, 1),
                                         vx: rand(-3, 3), vy: rand(-2, 1), life: rand(1.4, 2.1),
                                         color: Self.confettiPalette[Int(rng.next() % UInt64(Self.confettiPalette.count))]))
            }
        case .lightningStrike:
            flashTTL = max(flashTTL, 0.5)
            flashCount += 1
        }
    }

    /// Advance the simulation to `date`. dt is clamped so waking from a pause doesn't fast-forward
    /// (same guard as `MascotEngine.advance`).
    public func advance(to date: Date) {
        guard let last = lastTick else { lastTick = date; rasterize(); return }
        lastTick = date
        let dt = min(date.timeIntervalSince(last), AnimationRate.maxStep)
        guard dt > 0 else { return }
        step(dt)
        rasterize()
    }

    /// Drop accumulated time on resume so particles pick up smoothly (mirrors `MascotEngine.resetClock`).
    public func resetClock() { lastTick = nil }

    /// A single still frame representing `condition`, for Reduce Motion / paused rendering and the
    /// live snapshot's sky — no live particle motion, deterministic layout. Static and pure, so it
    /// needs no engine (or main actor) and two calls for one condition always agree; `clearSky`'s
    /// rays are drawn lit rather than following an engine's twinkle phase.
    public nonisolated static func staticFrame(for c: WeatherCondition) -> [[UInt8]] {
        var g = blank()
        switch c {
        case .clearSky:
            drawSun(into: &g, rays: true)
        case .sunny:
            // Rays are `clearSky`'s marker, not the sun's — `rasterize` has always drawn them only
            // there, so the static frame giving `sunny` rays too meant one condition rendered two
            // different ways depending on whether the panel happened to be paused. Pre-existing;
            // aligned to the animated path, which is what's on screen almost all the time.
            drawSun(into: &g, rays: false)
            drawCloud(into: &g, cx: 11, cy: 2, dark: false, big: false)
        case .partlyCloudy:
            // Sun plus TWO clouds. Size alone separates a big cloud from a small one by only 5px, and
            // clouds drift, so against `sunny`'s single puff this state needs a difference that
            // survives them sliding into the same position. Cloud *count* does; cloud size doesn't.
            drawSun(into: &g, rays: false)
            drawCloud(into: &g, cx: 6, cy: 2, dark: false, big: true)
            drawCloud(into: &g, cx: 13, cy: 4, dark: false, big: false)
        case .cloudy:
            drawCloud(into: &g, cx: 4, cy: 1, dark: false, big: false)
            drawCloud(into: &g, cx: 11, cy: 3, dark: false, big: true)
        case .overcast:
            // No sun and no rain — the whole band closes over. This is the state that says "working
            // hard" without yet saying "in trouble", so nothing falls out of it.
            drawCloud(into: &g, cx: 3, cy: 1, dark: false, big: true)
            drawCloud(into: &g, cx: 9, cy: 2, dark: true, big: true)
            drawCloud(into: &g, cx: 14, cy: 1, dark: false, big: false)
        case .drizzle:
            drawCloud(into: &g, cx: 7, cy: 1, dark: true, big: true)
            for (r, c) in [(6, 5), (9, 9), (12, 3)] { plot(&g, r, c, Ink.rain) }
        case .storm:
            drawCloud(into: &g, cx: 8, cy: 1, dark: true, big: true)
            for (r, c) in [(5, 2), (8, 4), (7, 12), (10, 13), (12, 7), (14, 10)] { plot(&g, r, c, Ink.rain) }
        case .heavyStorm:
            drawCloud(into: &g, cx: 8, cy: 1, dark: true, big: true)
            for (r, c) in [(5, 1), (8, 3), (11, 2), (6, 13), (9, 14), (12, 12), (10, 7), (14, 5), (16, 10)] {
                plot(&g, r, c, Ink.rain)
            }
            for (r, c) in [(3, 10), (4, 11), (5, 10), (6, 11), (7, 10)] { plot(&g, r, c, Ink.bolt) }
        }
        return g
    }

    // Diagnostics (used by tests).
    public var debugRainCount: Int { rain.count }
    public var debugConfettiCount: Int { confetti.count }
    public var debugFlashCount: Int { flashCount }
    public var debugFlashing: Bool { flashTTL > 0 }

    // MARK: - Simulation

    private func step(_ dt: Double) {
        sunPhase += dt

        // Clouds drift sideways and wrap.
        let margin = Self.sprites.wrapMargin
        for i in clouds.indices {
            clouds[i].x += clouds[i].vx * dt
            if clouds[i].x > Double(Self.cols) + margin { clouds[i].x = -margin }
            if clouds[i].x < -margin { clouds[i].x = Double(Self.cols) + margin }
        }

        // Rain falls; respawn at the top when it leaves the bottom.
        for i in rain.indices {
            rain[i].y += rain[i].vy * dt
            if rain[i].y > Double(Self.rows) {
                rain[i].y = rand(-Self.sprites.respawnAbove, 0)
                rain[i].x = rand(0, Double(Self.cols))
            }
        }

        // Confetti: gravity + drift + fade; remove when spent.
        for i in confetti.indices {
            confetti[i].vy += 13 * dt                 // gravity (rows/s²)
            confetti[i].x += confetti[i].vx * dt
            confetti[i].y += confetti[i].vy * dt
            confetti[i].life -= dt
        }
        confetti.removeAll { $0.life <= 0 || $0.y > Double(Self.rows) + 1 }

        // Ambient lightning cadence in the heavy storm.
        if let l = motion.lightning {
            lightningTimer -= dt
            if lightningTimer <= 0 {
                flashTTL = max(flashTTL, l.flashSeconds)   // a beat, not a frame count — see AnimationRate
                flashCount += 1
                lightningTimer = rand(l.everyMin, l.everyMax)
            }
        }
        if flashTTL > 0 { flashTTL -= dt }
    }

    private func rasterize() {
        var g = Self.blank()
        // Back-to-front: sun, clouds, rain, bolt, confetti (confetti on top).
        if motion.sun {
            Self.drawSun(into: &g, rays: motion.raysPerSecond.map { Int(sunPhase * $0) % 2 == 0 } ?? false)
        }
        for c in clouds { Self.drawCloud(into: &g, cx: c.x, cy: c.y, dark: c.dark, big: c.big) }
        for d in rain {
            let r = Int(d.y.rounded(.down)), c = Int(d.x.rounded(.down))
            Self.plot(&g, r, c, Ink.rain)
            if d.tall { Self.plot(&g, r - 1, c, Ink.rain) }
        }
        if flashTTL > 0 { Self.drawBolt(into: &g) }
        for p in confetti { Self.plot(&g, Int(p.y.rounded(.down)), Int(p.x.rounded(.down)), p.color) }
        currentFrame = g
    }

    // MARK: - Seeding

    private func seedRain() {
        guard let r = motion.rain else { rain = []; return }
        rain = (0..<r.drops).map { _ in
            Drop(x: rand(0, Double(Self.cols)), y: rand(0, Double(Self.rows)),
                 vy: r.rowsPerSecond * rand(2 - r.jitter, r.jitter), tall: r.tall)
        }
    }

    private func seedClouds() {
        clouds = motion.clouds.map { Cloud(x: $0.x, y: $0.y, vx: $0.vx, dark: $0.dark, big: $0.big) }
    }

    /// The steady motion of each condition. All clouds live in the top sky band so they sit clear of
    /// the pet below.
    public nonisolated static func motion(for c: WeatherCondition) -> SkyMotion {
        typealias C = SkyMotion.Cloud
        // Drop counts over a 16×22 lattice = 352 cells. The old 12 for a storm covered 3.4% of the
        // sky, which reads as a few stray specks rather than rain; these put a storm at ~4.5% and a
        // heavy one at ~7.4%, with `tall` doubling the apparent density of the heaviest.
        func rain(_ drops: Int, _ speed: Double, tall: Bool = false) -> SkyMotion.Rain {
            .init(drops: drops, rowsPerSecond: speed, jitter: rainSpeedJitter, tall: tall)
        }
        switch c {
        case .clearSky:
            // Rays are this condition's marker, not the sun's: `sunny` and `partlyCloudy` have none.
            return .init(sun: true, raysPerSecond: 1.5, clouds: [], rain: nil, lightning: nil)
        case .sunny:
            return .init(sun: true, raysPerSecond: nil,
                         clouds: [C(x: 11, y: 2, vx: 0.5, dark: false, big: false)], rain: nil, lightning: nil)
        case .partlyCloudy:
            return .init(sun: true, raysPerSecond: nil,
                         clouds: [C(x: 6, y: 2, vx: 0.45, dark: false, big: true),
                                  C(x: 13, y: 4, vx: -0.35, dark: false, big: false)],
                         rain: nil, lightning: nil)
        case .cloudy:
            return .init(sun: false, raysPerSecond: nil,
                         clouds: [C(x: 4, y: 1, vx: 0.5, dark: false, big: false),
                                  C(x: 11, y: 3, vx: -0.4, dark: false, big: true)],
                         rain: nil, lightning: nil)
        case .overcast:
            return .init(sun: false, raysPerSecond: nil,
                         clouds: [C(x: 3, y: 1, vx: 0.2, dark: false, big: true),
                                  C(x: 9, y: 2, vx: 0.3, dark: true, big: true),
                                  C(x: 14, y: 1, vx: 0.2, dark: false, big: false)],
                         rain: nil, lightning: nil)
        case .drizzle:
            // Thin and slow — it should read as "not yet raining hard".
            return .init(sun: false, raysPerSecond: nil,
                         clouds: [C(x: 7, y: 1, vx: 0.35, dark: true, big: true)],
                         rain: rain(7, 6), lightning: nil)
        case .storm:
            return .init(sun: false, raysPerSecond: nil,
                         clouds: [C(x: 8, y: 1, vx: 0.3, dark: true, big: true)],
                         rain: rain(16, 9), lightning: nil)
        case .heavyStorm:
            return .init(sun: false, raysPerSecond: nil,
                         clouds: [C(x: 7, y: 1, vx: 0.25, dark: true, big: true),
                                  C(x: 13, y: 2, vx: -0.3, dark: true, big: false)],
                         rain: rain(26, rainSpeedHeavy, tall: true),
                         lightning: .init(firstAfter: 2.5, everyMin: 2.5, everyMax: 5.0, flashSeconds: 0.34))
        }
    }

    // MARK: - Drawing primitives (grid-space)

    private nonisolated static func blank() -> [[UInt8]] {
        [[UInt8]](repeating: [UInt8](repeating: 0, count: cols), count: rows)
    }

    private nonisolated static func plot(_ g: inout [[UInt8]], _ r: Int, _ c: Int, _ v: UInt8) {
        guard r >= 0, r < rows, c >= 0, c < cols else { return }
        g[r][c] = v
    }

    /// `rays` is the caller's call: the animated path twinkles them with the sun phase.
    private nonisolated static func drawSun(into g: inout [[UInt8]], rays: Bool) {
        for p in sprites.sun { plot(&g, p[0], p[1], Ink.sun) }
        if rays { for p in sprites.rays { plot(&g, p[0], p[1], Ink.sun) } }
    }

    private nonisolated static func drawCloud(into g: inout [[UInt8]], cx: Double, cy: Double, dark: Bool, big: Bool) {
        let color = dark ? Ink.cloudDark : Ink.cloudLight
        let r = Int(cy.rounded(.down)), c = Int(cx.rounded(.down))
        for d in sprites.cloud { plot(&g, r + d[0], c + d[1], color) }
        if big { for d in sprites.cloudBig { plot(&g, r + d[0], c + d[1], color) } }
    }

    private nonisolated static func drawBolt(into g: inout [[UInt8]]) {
        for p in sprites.bolt { plot(&g, p[0], p[1], Ink.bolt) }
    }

    // MARK: - RNG helpers

    /// Uniform Double in [lo, hi) from the seeded generator (mirrors MascotMachine's roll style).
    private func rand(_ lo: Double, _ hi: Double) -> Double {
        lo + (hi - lo) * (Double(rng.next() % 100_000) / 100_000.0)
    }
}
