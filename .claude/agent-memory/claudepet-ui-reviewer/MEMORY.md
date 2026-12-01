# claudepet-ui-reviewer memory

Lessons approved through the Learning loop land here, one line each: the rule and why.

- Check every formula, and every "the widget/dashboard shows X" sentence, that a diff adds to `docs/` against the view that draws it: the billing multiple is `BillingLineView`'s cycle cost over price plus credits spent. Why: #28 put `cycleUSD ÷ monthlyPriceUSD` into docs/live-json.md and no view check caught it (issue 29, spec #25).
