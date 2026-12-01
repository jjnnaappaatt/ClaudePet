# Memory and CPU: the scan pipeline

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### Data pipeline (continued)

**This pipeline sets the app's memory high-water mark, and the peak is what you pay for.** Parsing
1.9 GB of transcripts into ~125k entries once drove the footprint to 1.2 GB and left it there: `vmmap`
showed ~1 GB of `MALLOC_SMALL` regions marked **"(empty)"** — freed arenas the allocator keeps against
a next allocation an idle widget won't make for hours. Three things hold it down now, and all three
are easy to undo by accident:

- `malloc_zone_pressure_relief` after a **scan** (`MetricsStore.refresh`), never after a recompute.
- A `StringInterner` threaded through the parse. `model` and `cwd` arrive as a fresh `String` per line
  and both exceed Swift's 15-byte inline limit, so each heap-allocates — 250k allocations for ~130
  distinct values. Any new per-entry `String` field belongs in the same table.
- One allocation in `UsageScanner.merge`: count, `reserveCapacity`, then compact **in place**.
  `flatMap` + `filter` built the 125k-entry array three times over.
- A `"usage"` substring test before `JSONDecoder` in `JSONLParser.entries`. Only 125,806 of 289,259
  logged lines carry the key; the rest were decoded into a full `LogRecord` just to be dropped. Safe
  in one direction only, which is the point: a false positive costs a decode that was happening
  anyway, a false negative is impossible. It bought **scan speed, not footprint** — the peak did not
  move — so don't cite it as a memory fix.

**Two full-array copies were being made per cycle by code whose comments said otherwise.** Both are
now pinned by `AllocationTests`, which exists because these produce *byte-identical output* — every
functional test in the suite passes either way, so the only visible symptom is memory:

- **`UsageScanner.merge` takes its parameter `consuming`.** It always meant to sort in place, but a
  plain parameter is *borrowed*: the caller's array stays live for the call, so `var sorted = entries`
  left the buffer non-uniquely referenced and `sort()` silently took a full COW copy. ~15.7 MB
  allocated and freed on **every scan**, and FSEvents rescans on every transcript write.
- **`FiveHourBlockEngine.timeOrdered` replaces two `entries.sorted { }` calls.** `merge` had already
  sorted, so those were re-sorting sorted data — but `.sorted` allocates unconditionally, twice per
  `recompute()`, on a 30s idle timer. It returns the same array (copy-on-write; both callers only
  read) when input is already ordered, and the O(n) check is real rather than a precondition comment
  because `ingestForTesting` assigns arbitrary arrays straight to `lastEntries`.

**`UsageEntry` is 96 bytes and holds no per-entry string.** Two copies are resident for the process's
life, so every byte costs ~250 KB twice at 128k entries. Field order is load-bearing: `family` and
`isSidechain` are one byte each and, declared between 8-aligned fields, each dragged a 7-byte hole —
14 bytes of the original 128 were padding. Grouped at the end, with the five counts narrowed to
`Int32` (stored `Int32`, read `Int`, summed in `Int`, clamped on construction so a corrupt value
saturates instead of wrapping negative), it is 96. `messageID` is a 128-bit `MessageKey`: unique per
entry so interning cannot help it, and as a 28-char `String` it cost a 64-byte heap node each —
129,692 nodes, 8.3 MB, allocated only to be compared. 128 bits rather than 64 because dedup keeps the
first entry per key, so a collision silently drops a real turn; verified 0 collisions over 129,806
real ids. Measured settled: live set 73.3 → 40.6 MB, malloc nodes 215,283 → 86,206. Pinned by
`AllocationTests` — both changes leave every figure identical, so nothing else can see them regress.

**The cold scan's peak was the largest transcript, held whole — fixed by moving one line.**
`JSONLParser.parse` read each 1 MB chunk in its `while` condition, outside the per-chunk
`autoreleasepool`. `readData` autoreleases, so every chunk of a file stayed live until the whole file
finished: 36 live 1 MB nodes mid-file in `heap`, and afterwards **~250 MB of "Malloc Small/Large
(empty)"** that malloc kept. Peak was **483–495 MB → 271–280 MB** with nothing else changed. The same bug
was in `CodexRolloutReader` and (briefly) `StatsReplica`, where it reached 3.8 GB. **Any loop that reads
a file in chunks must call `readData` inside the pool.** `heap` showing a live set far below the
footprint, with `(empty)` regions making up the difference, is this bug's signature.

**The dedup-mode per-file cache keeps only the earliest copy of each message per file**
(`UsageScanner.appendKeepingEarliest`). Claude Code re-logs one response several times, always within
one file, so a cache of every line was 2.5× the merged result: 56 MB of per-file arrays for a 22 MB merge,
and `fullMerge` concatenated all of it. Cross-file copies are kept per file, so deleting the file with
the kept copy still resurrects the other. The cost: the cache no longer serves both counting modes, so
toggling "Count repeated log lines" **re-reads** every file. With the fix above, end to end: peak
**450–488 → 206 MB**, settled **170–202 → 116–152 MB**, CPU over the first ~5 min 29–40 → 19–22 s.
`InFileDedupTests` pins the cache size —
the merge is identical either way, so nothing else can see this regress.

**Dedup order is `UsageEntry.keptBefore`, a total order — never sort by timestamp alone.** 1,555 messages
have their earliest copy logged at the same instant in more than one place, 35 of them with different
usage, and the unstable sort picked a different survivor per launch: two simultaneous runs of one build
read 761,647 vs 764,068 for the 30-day daily average. That made every A/B between builds noise. The
tie-break prefers the more complete record (more output, input, cache reads), then the project folder.
Use it wherever a copy is chosen — `merge`, the delta batch, `appendKeepingEarliest` — and note the
delta path re-merges on a repeat **at or before** `baseLast`, not just before it, because a tie can now
beat the kept copy.

**Two more that looked obvious and measured WORSE — do not re-propose:**

- **Exact-sizing the per-file arrays** (`reserveCapacity` + copy at the end of `JSONLParser.entries`).
  The premise was geometric-doubling slack. Measured on the real corpus: natural `append` growth is
  only **1.09×** count, while `reserveCapacity(count)` rounds up to **1.21×** — the "fix" was **1 MB
  worse**. Swift's growth and malloc's size classes already land tighter than an explicit reserve.
- **Routing `scanOnce` through `concatenated`.** Correct for the *cached* path, wrong here: `scanOnce`
  has no cache, so collecting `[[UsageEntry]]` to count them holds every per-file array alive
  *alongside* the merged result, where the unreserved `append(contentsOf:)` frees each as it goes.
  Measured **+20.6 MB**.

**Three measurement traps, all hit while doing the above:**

- `grep`ing `vmmap` for a literal region size (`"15.6M"`) reported the regions as *gone* when the
  corpus had merely grown and they were now `15.7M`. Match the shape, not the number.
- Hand-rolled `awk` over `vmmap` mis-parsed the columns twice (`$2` is `(empty)`, not the address).
  Parse it in Python and print what you matched.
- Instantaneous `Physical footprint` swings **123–527 MB at the same uptime** depending on where in
  the scan cycle you sample. Single samples cannot support a delta; the snapshot path's peak is set
  during *parsing*, so it cannot see a 15 MB transient at merge time at all.

`.claude/skills/measure-claudepet` scripts everything in this paragraph (and records config, binary
hash, uptime, corpus size and load with each figure) — use it rather than hand-running the tools.
Measure with `vmmap -summary <pid>`, not `ps` — RSS counts clean resident pages and still reads
~709 MB against a 181 MB footprint. `heap <pid>` is the one that ends arguments: it put the live set
at 82.5 MB (41.9 MB of per-file entry arrays, 8.1 MB of interned strings), which is what proved the
~500 MB of "(empty)" arenas really were free rather than leaked. Compare **`Physical footprint (peak)`**, and quote it as a
range: FSEvents re-scans on every transcript write and each re-scan re-peaks, so over 11 minutes of
active use it wandered 526–790 MB. Do **not** compare current footprint between two runs of different
ages — an idle process sheds hundreds of MB, so a 17-minute "before" against a 1-minute "after" is not
a measurement, it is a clock.

**Dedup is load-bearing:** on the real corpus (2026-12-01) **137,788 of 187,837 `message.id`s appear
more than once**, almost every repeat inside the same file. They are re-logs of one API response, not
streaming deltas: only 408 repeated ids (0.3%) carry differing usage, and most of those date from
2026-09. October's copies, still on disk, carry the final output from their first line on. Keep one per
`messageID` — the first by `UsageEntry.keptBefore` — never sum, or tokens and cost roughly triple.

**Keeping the largest copy instead was measured and rejected (#11).** It adds 0.35% to all-time work
(166.43M → 167.01M) and 0 for 2026-12, and it would put a `.full` re-merge or an O(n) fold back on the
delta path for nearly every streaming write. Don't re-propose it on a "copies grow as they stream"
claim without re-measuring first: #11 said 72,984 of 73,016 repeated ids grew, and that did not reproduce.

**…but it is switched off by a setting, so never read a figure as deduped without checking.**
`countRepeatedLogLines` (Settings → "Count repeated log lines (match /stats)") passes
`deduplicated: false` all the way down; it is a supported mode, not a bug. This paragraph used to stop
at the sentence above, which reads as a guarantee — and cost a full investigation into a "3× overcount"
that was the user's own preference working correctly. **Check the preference before diagnosing any
figure that looks too large.** With it on, ClaudePet's all-time work reads 185.6M against `/stats`'
140.5M; with it off, 60.6M.

Verify a token figure against the transcripts directly rather than against another figure in the app:
sum `input_tokens + output_tokens` over `~/.claude/projects/**/*.jsonl`, keyed on
`message.id ?? requestId`. That is what settled it, and it takes about a minute.

**But dedupe the walk by inode, or the check is wrong and looks right.** Claude Code **symlinks a
workflow's agent directory into every session that resumed it** — e.g.
`<sessionA>/subagents/workflows/wf_…` → `<sessionB>/subagents/workflows/wf_…`, one physical file
(same inode, byte-identical) reachable by two paths. Python's `glob(recursive=True)` follows those
directory symlinks and counts the file once per path; `FileManager`'s enumerator, which the app uses,
does not. A scan built the obvious way therefore reports MORE than the app and the app looks like it
is undercounting. Measured here: 11 duplicate paths, one day (2026-07-29) inflated by 113,808
sidechain tokens, which moved a 30-day mean by 3,794/day — small, stable, and easy to write off as
"live drift", which is exactly what happened for several verifications before it was caught. Skip any
path whose `(st_dev, st_ino)` you have already read; with that one line the same scan matched the app
**to the token** on both pace baselines.

### CPU — the scan, not the animation

Every optimisation round before this one was about memory, so the first CPU measurement found the
widget burning **45–100% of a core, sustained, while Claude Code was in use**. Memory was fine at the
time (93.6 MB settled) and is not the lever here.

**Profile before touching anything, and split by thread.** `sample <pid> 5` showed the main thread
**blocked in `mach_msg2_trap` for 3110 of 3178 samples** while the scanner's cooperative queue was
on-CPU for **3619 of 3621**. A UI review had concluded the mascot's `TimelineView` was the top cost;
it was not, and after the fixes below the whole animation stack measures **0.8% of main-thread
samples on a thread that is 90.7% blocked**. Don't optimise the mascot — gating it further risks
freezing the pet for a saving that does not exist.

**Root cause: an append re-parsed the whole file.** The per-file cache is keyed `(mtime, size)`, so
one new line invalidated everything. Transcripts are append-only and huge — measured live, one
appended line cost a **180 MB** re-parse on one live session and **682 MB** on another, against
~220 KB of genuinely new data over twelve minutes. `JSONLParser.parse(fileAt:from:)` now resumes from
a byte offset, guarded by an FNV-1a fingerprint of the 4 KB ending at that offset.

Four things about that guard, all of which have already caught something:

- **`parsedUpTo` stops at the last complete *newline*.** An unterminated final line is still parsed
  and returned, but not counted as consumed — and `FileParse.tailCount` says how many entries came
  from it, so the scanner drops them before appending. Without that, a line split across two scans is
  counted twice; dedup hides it in the default mode while `countRepeatedLogLines` shows a doubled
  figure. Verified: 400 of 400 sampled transcripts end with a newline, so this is the mid-write case.
- **`size >= hit.size` is a cheap early-out, not the truncation guard.** Mutation testing says so —
  deleting it leaves every test green, because a file shorter than `parsedUpTo` cannot produce a
  fingerprint there. The fingerprint is what makes this safe.
- **The `StringInterner` moved onto the actor.** It was per-scan, correctly, while every changed file
  was re-parsed whole. Now a file's head is parsed once and its tail by hundreds of later scans, so a
  per-scan table would hand out a fresh `String` per append and the sharing would decay as the app ran.
- **Transcripts really are append-only**, verified rather than assumed: the first line is
  `type: last-prompt` and looks like a mutable header, but there are **822 of them at strictly
  increasing offsets**, and a file with 12 compaction markers still held all 180 MB.

Three hot spots inside the parse, each replaced by a byte scan, each one-directional:

- **`TimestampParser` used `ISO8601DateFormatter`** — ICU `SimpleDateFormat::parse`, **676 of 3103
  samples (19%)** — and tried the *fractional* formatter first with a fallback, so any timestamp
  without a fraction paid two ICU parses. 6,014 timestamps sampled across 120 random files were
  **100.0% `NNNN-NN-NNTNN:NN:NN.NNNZ`**, so that shape is decoded arithmetically and everything else
  still goes to the formatters. Pinned bit-for-bit against them.
- **`Data.split(separator:)`** for lines — **1015 samples (28%)** — is now a `memchr` walk.
- **`Data.range(of:)`** for the `"usage"` probe — **261 samples (7%)** — bridged to `NSData`
  Boyer-Moore per line; now `memchr` + `memcmp`. The probe itself is unchanged and still earns its keep.

**`String.contains(_:)` on a `String` argument is not a byte scan** — it resolves to
`range(of:options:range:locale:)`, locale-aware NSString searching. It sat in `ModelFamily.init`
(once per parsed line) and `PricingTable.effectivePrice` (once per entry, from three full-history
loops per recompute — order 384k calls every 30s), each preceded by a `lowercased()` allocation.
`String.asciiContains` replaces both. **Fold `A...Z` explicitly, not with `| 0x20`:** the bit trick is
the obvious way to write it and it also maps `@`→`` ` `` and `[`→`{`, so `"A@B"` matched `` "a`b" ``.
Harmless for today's needles and exactly the "sound for current inputs" reasoning that stops being
true when someone adds an override with an underscore.

Measured end to end, matched back-to-back runs on the same 2.29 GB corpus:

| | before | after |
|---|---|---|
| cold scan, wall clock | 12.4–13.0 s | **2.25–3.78 s** |
| cold scan, user CPU | 11.7–12.3 s | **1.79–1.80 s** |
| live steady-state CPU | 45–100% | **6.3–26.5%, mostly ~6.5%** |
| `UsageScanner.scan` samples | 3103 | **52** |
| `JSONLParser` samples | ~2941 | **0** |
| max RSS | 794 MB | 785 MB (unchanged — this was never a memory fix) |

Equivalence was checked on real data, not just fixtures: 27,561 lines and 14,666 timestamps A/B'd
against the old implementations with **0 mismatches** (and 0 falling back to the formatter), and the
old and new binaries rendered **pixel-identical dashboards** apart from the burn-rate figure, whose
denominator is elapsed wall clock.

### CPU, second round — the steady state under heavy use

The round above fixed the *parse*. The installed v0.14.0, 3.7 days up on a 5.8 GB corpus, still
measured **101–107% of a core**: `sample` put it all in `refresh()` — every FSEvents burst started
its own overlapping scan, each walked + stat'd every transcript, re-sorted and re-deduplicated all
~130k entries (`merge`), then ran the full-history `recompute()` on the main actor, where
`PricingTable.effectivePrice` re-parsed a date string through `Calendar` per entry. What replaced it,
and the traps in each:

- **`requestRefresh` / `refresh(changes:)`**: one scan at a time, chained in order, ≥2 s apart, a
  burst coalesced into one. Order is now a correctness requirement, not a nicety — each delta is
  relative to the result before it.
- **`FileWatcher` passes paths; `scanChanges` stats only those.** FSEvents reports *resolved* paths
  (`/private/var/…`), so `inRoot` maps both spellings and the cache is keyed by standardized path,
  never `URL` — a miss makes an existing file look new and counts it twice. Directory create/move/
  remove and dropped-event flags force a full walk; `tick()` walks every 5 min as the watchdog.
- **`ScanDelta.appended` is merged in place** by `UsageScanner.mergeAppended`. That only works because
  `lastEntries` is `@ObservationIgnored` (observed properties mutate through accessors that leave the
  buffer shared → a silent 15 MB COW copy per scan) and the actor never retains the array it hands
  out. Anything that removes or replaces a delivered entry — re-parse from zero, a dropped
  `tailCount`, a deletion, a mode flip, a repeat *earlier* than the kept copy — must return `.full`.
  `DeltaScanTests` churns randomly against cold scans; each of those guards was mutation-checked.
- **`tick()` skips the recompute** unless `recomputeIsDue`: new entries, a side file's mtime, or
  `nextRecomputeDeadline` (next hour, session end/expiry, week/cycle end, server resets, statusline
  staleness). **A new clock-driven figure must add its boundary to `computeNextDeadline`**, or it
  updates up to an hour late — the hourly floor bounds the damage, it doesn't remove it.
- **`PriceResolver`: build one per loop.** `PricingTable.cost(for:)` still exists but builds a fresh
  resolver per call — fine once, the old hot spot again inside a history loop.

Cold scan is ~10 s now (`/usr/bin/time` on the snapshot path, 5.8 GB) — the corpus grew 2.5×, not the code.
