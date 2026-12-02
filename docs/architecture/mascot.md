# Mascot, weather and ground

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### Mascot & weather

**The mascot block carries two numbers, on three layers.** The pet and its sky are the **5h session**;
the ground under its feet is the **week**:

- `MetricsStore.mascotEmotion` reads the 5h gauge's fraction (`gaugeFraction(.block, …)`) **alone**,
  and `WeatherCondition.from(emotion)` derives the sky from it — so face and weather can never disagree, and the whole scene means one
  thing. It used to read `max(5h, weekly)`, which meant a stormy pet could be caused by either limit
  with no way to tell which. Don't fold weekly back in; that makes the ground redundant and the face
  ambiguous again (`MascotEmotionTests` pins both directions).
- **Except on a plan with no 5h limit** (`MetricsStore.hasSessionLimit`, false on Ultra): there the
  5h fraction divides by a cap that doesn't exist, so the face reads the weekly gauge, the only limit
  the account has, and ground and face agree. It still sleeps with no session running. The widget
  and dashboard draw no 5h gauge then, and live.json writes `fiveHour.limited: false`
  (`PlanLimitTests`).
- `GroundCondition` is the weekly fraction as terrain, drawn from `GroundArt` into its own matrix.
  Terrain suits the slower clock: a session resets several times a day, a week once.

Ground and mascot share the **same 16×16 lattice in the same `pet × pet` frame**, so their rows line up
exactly — that is what lets them be separate matrices. The pet's art ends at **row 11** (feet), so
ground owns rows 11 and below and the two can never overlap, and neither has to know about the other.
Row 12 is the surface the feet land on and must never be empty; an empty cell there is a hole, and the
pet reads as levitating over a floating slab. Weather is **not** on that lattice — it is 16×22 in a
taller `pet × sky` frame, deliberately, so the sky sits above the pet; its cell size can therefore
differ from the mascot's. `GroundView` has no `TimelineView`: ground doesn't move.

Adding a mood or a ground state is cheap — the art is parametric (`Eyes × Arms × Accent`) — and that
is exactly the trap. Two states can easily compose to the *same drawing*: the enum then has nine cases,
every test passes, and the user sees seven. `ArtDistinctnessTests` enforces a measured floor of 6
differing pixels; it caught seven collisions the first time it ran, three of them newly introduced.
Render `CLAUDEPET_MASCOT` and look, too — it lays every mood, sky and ground out in rows, with the pet
composited over the ground so a stray pixel in the feet is obvious.

One-shot moments (`WeatherEvent.confetti`, `.lightningStrike`) are edge-detected in
`detectWeatherEdges()` at the end of each `recompute()`, queued, and drained once by `ContentView`;
nothing fires on the first pass after launch.

The live snapshot's `mascot.animation` publishes the engines' own data — `MascotMachine.frames`,
`frameDuration` and `nextStateTable`, and `WeatherEngine.motion(for:)` and `.sprites` — so the Desktop
pane animates exactly as the widget does. Change odds, timings or sky motion in those, never in a
copy: the engines seed and draw from the same values. `LiveSnapshotTests` replays the pet from the
published data frame for frame, and the sky only for conditions without rain or lightning: those are
random, so for them only the parameters are shared, not the drops or flashes. Those replays read the
same tables the engines do, so `EngineGoldenTests` pins both engines' frames to a hash recorded on the
code before the tables were pulled out.

`MascotEngine` and `WeatherEngine` are deliberately plain `@MainActor` classes, **not** `@Observable`
— they're mutated inside `TimelineView` draw closures, and observation there would cause re-render
loops. Same reason the edge-detection state in `MetricsStore` is `@ObservationIgnored`.
