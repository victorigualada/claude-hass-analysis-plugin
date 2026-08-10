---
name: Plugin postmortem defect
about: A defect in the hass-analysis plugin, found by /hass:postmortem from its own runtime evidence. Anonymized — no Home Assistant instance data.
title: "<class>: <one-line defect>"
labels: postmortem
---

<!--
This is the canonical body for a /hass:postmortem defect. The command renders
to this exact shape and files it verbatim with `gh issue create --body-file`;
a human filing by hand fills the same sections. Keep every heading — a fixed
shape is what makes these readable without the session that produced them.

Anonymization is not optional (see skills/postmortem/SKILL.md): no entity,
area, device or automation names; no measured values; no event timestamps; no
paths carrying a username. Integration names, tool names and error text stay —
they are the diagnostic payload. If a field cannot be filled without instance
data, write the shape of it, not the data.
-->

> **Auto-generated and anonymized.** Found by `/hass:postmortem` from the
> plugin's own runtime evidence. Contains no Home Assistant instance data.
> _Provenance:_ plugin `<version>` · `<N>` occurrence(s) over `<M>` session(s).

## Summary

<!-- One sentence: what misbehaves, and the surface it lives in. This is the
     whole defect in a line — the reader decides from here whether to read on. -->

## Symptom

<!-- What the user or the run experienced. Observable behaviour, no diagnosis
     yet. "The reload after a patch was blocked; the run ended with the config
     patched but not reloaded." -->

## Evidence

<!-- Verbatim lines from the incident stream / ledger, aliases substituted,
     times as T+HH:MM offsets. Never "I recall it doing this". -->

```
T+02:19  denied      op=<op>  reason=target-mismatch  targets=[<entity_a>]
T+02:21  retry_loop  key=approval  strike=3
```

## Root cause

<!-- The mechanism, in terms of the code — not a restated symptom. "The reload's
     argument is the config entry id; the approval was minted for the entity id,
     so the sentinel cannot match." -->

## Affected surface

<!-- The file, and where possible the function or section, that must change.
     One per line if several. Repo-relative paths. -->

- `path/to/file` — function or section

## Proposed fix

<!-- The smallest edit that resolves the root cause. Say explicitly when a
     surface should NOT change ("no change to the gate: it refused correctly").
     A rewrite proposal gets ignored — name the minimal change. -->

## How to verify the fix

<!-- Executable where the surface is a hook or script: a case in hooks/tests/,
     or a command with its expected output. For doctrine changes, the
     observation that would prove the rule stuck. -->

```bash
bash hooks/tests/run-tests.sh
```

## Risk if applied wrong

<!-- The ingesting session has no context. Name the trap: the "obvious" fix that
     would trade this annoyance for a hole in the approval gate, etc. -->

## Classification

| Field | Value |
|---|---|
| Class | `gate` \| `ledger` \| `routing` \| `skill-flow` \| `agents` \| `scripts-data` \| `generated-config` \| `doctrine` |
| Confidence | high \| medium \| low |
| Occurrences | `<N>` over `<M>` session(s) |
| Plugin version | `<version>` |

<!-- Deduplication key — do not edit. /hass:postmortem searches it before
     opening a new issue; a match means comment the new occurrence count on the
     existing issue instead of filing a duplicate. -->
<!-- hass-analysis-defect: <class>/<surface-basename>/<slug> -->
