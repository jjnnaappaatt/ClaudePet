---
id: R001
roles: [orchestrator, reflect]
title: A lessons PR that edits verify-claudepet says the canary must re-run after merge
from: doublej 0.1.189 (ClaudePet spec #25)
spec: "#25"
---
Rule:
- When a lessons PR edits `.claude/skills/verify-claudepet/**`, its body and the round's report say that `/jjstack:setup` must re-run the verify canary after the merge.
Why: from that edit on, `setup_drift.py` reports the canary stale, and `Merge: auto` then acts as pick for every later spec. #24 edited the skill after the 2026-11-29 canary, so all of spec #25 ran with a stale canary.
