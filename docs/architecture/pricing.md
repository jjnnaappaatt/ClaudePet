# Pricing

Moved verbatim from CLAUDE.md's Architecture section; CLAUDE.md links here.

### Pricing

`PricingTable` is user-editable and persisted. `defaultOverrides` handles version-specific rates
(Opus 4/4.1 $15/$75; Opus 5.5/5.6 $4/$20 with cache reads 0.05×; Fable/Mythos 5.2 $8/$40 and 5.1
$10/$50, both with cache reads 0.025×; Sonnet 5/5.5/5.6 $2/$10, cache reads 0.05× from 5.5; Haiku 5.5
$0.10/$0.50, or $0.50/$2.50 for a prompt over 100k tokens, through `overPromptTokens`) and is **first-match-wins**, so a specific id goes before any id it contains.
Cache-read multipliers matter more than headline rates — cache reads are ~97% of tokens.
`mergingMissingDefaults()` adds new families *and* new overrides to a saved table, and swaps a saved
override only if it equals an entry in `retiredDefaultOverrides` (our stale default, not a user edit).
It also removes a long-prompt rate that lost its `overPromptTokens`: a build from before the key saves the
table back without it. When the merge changes the table, `MetricsStore.repriceFitsIfNeeded` moves the
fitted US$ budgets by the same usage's cost at both tables, once, and only then saves the new one.
`throughDate` is read on a **Gregorian** calendar — on `Calendar.current` (Buddhist here) every dated
override had lapsed in 1483, and the test helper shared the bug, so it passed. A new model that matches
no override falls to its family's rate **silently**: Opus 5.6 did, at 2.5× its real cache-read price, so
check the published table when a model id first appears in the logs. Fast mode (`usage.speed`, 2×) is
not priced; no logged turn used it as of 2026-12-28. Costs are *notional* API-equivalent — the user is
likely on a subscription.
