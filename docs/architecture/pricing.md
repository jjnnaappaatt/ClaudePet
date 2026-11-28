# Pricing

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### Pricing

`PricingTable` is user-editable and persisted. `defaultOverrides` handles version-specific rates
(Opus 4.1 $15/$75; Opus 5.5 $4/$20 with cache reads 0.05×; Fable/Mythos 5.1 cache reads 0.025×;
Sonnet 5/5.5 $2/$10) and is **first-match-wins**, so a specific id goes before any id it contains.
Cache-read multipliers matter more than headline rates — cache reads are ~97% of tokens.
`mergingMissingDefaults()` adds new families *and* new overrides to a saved table, and swaps a saved
override only if it equals an entry in `retiredDefaultOverrides` (our stale default, not a user edit).
`throughDate` is read on a **Gregorian** calendar — on `Calendar.current` (Buddhist here) every dated
override had lapsed in 1483, and the test helper shared the bug, so it passed. Costs are *notional* API-equivalent — the user is
likely on a subscription.
