---
name: hass:compound
description: Capture a confirmed finding, labeled routine, instance quirk, or data-quality issue as a searchable insight doc. Use after an analysis produced something worth keeping — findings not captured are findings re-computed next month.
effort: low
argument-hint: "[description of the insight to capture]"
---

# Capture Insight

Turn what this session learned into `.claude/hass-analysis/insights/` docs per
the `compound-docs` schema.

## Workflow

1. Identify the capturable: verified findings (with verdicts), user labels
   from elicitation, quirks surfaced by health/investigate, dead ends worth
   recording. `$ARGUMENTS` may name one directly.
2. Check for an existing doc on the same entities/pattern (grep frontmatter
   `entities:`/`title:`): update it (refresh effect/dataset, bump date) rather
   than duplicating; supersede explicitly when the finding replaced an older
   one.
3. Write the doc(s) — schema in `compound-docs`. Frontmatter complete (recall
   greps it); numbers from the results files, not memory.
4. Routines also go to `cache/semantics.json` (`patterns[]`) if elicitation
   didn't already write them — that file feeds the verifier and
   `/hass:automate`.
5. Dead ends go to the scratchpad's **Dead ends** section instead (one line +
   why), not to insights/.
6. Confirm: list the files written/updated, one line each. If a captured
   quirk has a live remediation (dead device, noisy sensor, stale entry),
   offer `/hass:fix` before ending.
