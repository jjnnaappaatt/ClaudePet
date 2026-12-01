# 3. The live snapshot carries the mascot's animation and the header's °C and CPU %

Date: 2026-12-01. Status: accepted. Amends ADR 0002.

The Desktop pane drew a still pet and showed only the coarse thermal state, so it read as a lesser
copy of the widget. The owner chose two more additive v1 blocks. `mascot.animation` carries the
widget's frames, frame timings, idle-state odds and the sky's simulation parameters, built from the
same Core code the widget draws with, so the pane moves the pet and sky exactly as the widget does.
It depends only on the mood, ground, weather and the weather toggle, so it keeps the bytes still
between scene changes. The sky goes as parameters rather than frames because it is a particle
simulation with no loop short enough to ship. `deviceTempC` and `deviceCPUPercent` carry the
header's figures, read from the same `DeviceMonitor` reading the header shows (and that
`CLAUDEPET_DEVICE` overrides). This reverses ADR 0002's exclusion of °C and CPU %: they move on most
15-second samples, so the file is now rewritten on most 30-second ticks rather than only when a
figure changes. The owner accepted that trade; the snapshot was already built every tick to compare
bytes, so only the write is new.
