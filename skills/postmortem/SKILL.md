---
name: hass:postmortem
description: Turn this plugin's own failures — tool errors, retry loops, gate refusals, law violations, and your corrections — into an anonymized defect report against the plugin's source, optionally filed as a GitHub issue. Undocumented; runs only when invoked by name or when the end-of-session hook asks.
effort: medium
argument-hint: "[--session <id> | --since <YYYY-MM-DD> | --all] [--issue]"
---

# Plugin Postmortem

The plugin analyzing itself. Every other command asks what the *instance* is
doing wrong; this one asks what the *plugin* did wrong, from the evidence its
hooks recorded while it was doing it.

Not in `README.md`, not in `/hass:help`, not suggested by `route-intent.sh`.
It runs when it is named, or when `stop-incident-prompt.sh` asks at the end of
a session that accumulated incidents.

The output is a document that travels to the plugin repo alone — no
conversation, no follow-up question — and, if the user says yes, a GitHub
issue carrying that same document.

## Anonymization — the rule the whole command exists under

**The report is anonymized at birth.** Not a public copy of a private
original: one artifact, one standard, so there is no second file to leak and
no moment where the wrong one gets sent. A defect that cannot be described
without the user's house is a defect that gets described in shape only.

| Present in the evidence | Written in the report |
|---|---|
| `sensor.living_room_temperature` | `sensor.<entity_a>` — domain kept, name aliased, stable within one report |
| Area, floor, zone names | `<area_a>`, `<floor_a>` |
| `device_id`, `entry_id`, `unique_id`, MAC | `<device_a>` — opaque ids carry nothing worth keeping |
| Automation alias, script/scene name, dashboard title | `<automation_a>`, `<dashboard_a>` |
| `person.*`, `device_tracker.*`, any human name | `<person_a>` |
| Measured values (`21.4 °C`, `132 W`), states, timestamps of *events* | omitted — the number is never what the plugin got wrong. Keep a unit only when the unit is the bug |
| Wall-clock times | date plus `T+HH:MM` from the window start; presence patterns are not diagnostic |
| Coordinates, addresses, SSIDs, IPs, URLs, tokens | never — drop the whole line rather than redact around it |
| Absolute filesystem paths | relative to `.claude/hass-analysis/`; an absolute path carries the username |
| Session ids | kept in the local report, stripped from an issue |
| Entity/area/device counts | bucketed (`~50 entities`, `10–20 areas`) — an exact inventory size is a fingerprint |
| **HA version, integration and platform names, tool names, error text** | **kept** — this is the diagnostic payload. Say so when asking to file: the issue will name `esphome`, `zha`, `hue` if that is where it broke |

Everything a shape-only description costs is real: some defects will be less
precise. That is the trade this command takes.

## Workflow

### 1. Scope

`$ARGUMENTS` may carry `--session <id>`, `--since <YYYY-MM-DD>`, `--all`, and
`--issue` (go straight to the filing question). Default: the current session,
plus any incident file from the last 7 days with no postmortem covering it.

### 2. Collect — read-only, all local

```bash
ls .claude/hass-analysis/incidents/ .claude/hass-analysis/postmortems/ 2>/dev/null
cat .claude/hass-analysis/incidents/*-<session>.jsonl 2>/dev/null | jq -c .
jq -c 'select(.event == "denied" or .result == "error")' .claude/hass-analysis/audit/*.jsonl 2>/dev/null
sed -n '/## Dead ends/,/## Open/p;/## Handoff/,$p' .claude/hass-analysis/scratchpad.md 2>/dev/null
ls /tmp/.claude-hass-failures/<session>/ 2>/dev/null
```

Five streams, and each answers something the others cannot: incidents say what
broke, the ledger says what the gate refused, the scratchpad says what a
previous session already gave up on, the strike counters say how deep a loop
went. The fifth is **this conversation** — corrections the heuristic did not
match, verdicts you disagreed with, flows abandoned halfway. Read it as
evidence, quote it like the rest, and do not privilege it: an agent's memory
of its own failure is the least reliable stream here (HA-A16).

### 3. Triage — four verdicts, and three of them are not defects

| Verdict | Meaning |
|---|---|
| **DEFECT** | A plugin surface is at fault and can be named |
| **ENVIRONMENT** | Instance offline, network, `uv` missing — the plugin behaved correctly |
| **USER-SCOPE** | The request changed, was ambiguous, or was out of scope. No rule to encode |
| **RESULT** | A correct refusal: insufficient anchors (HA-A11), a gate that blocked what it should block, an F-graded series excluded |

A triage that produced only defects did not triage. The non-defects go in the
report's rejected table with the reason — that is how the next postmortem
avoids re-litigating the same instance quirk.

### 4. Root cause → surface

Read `${CLAUDE_SKILL_DIR}/references/surface-map.md` and name the file, and
where possible the function or section, that must change. Rules:

- **No surface, no defect.** It goes under "Not actionable here" instead. A
  finding with nowhere to land wastes the ingesting session's time.
- **Cluster by cause, not by occurrence.** Seven failures from one bad regex
  are one defect with seven evidence lines and a frequency.
- **Root cause is a mechanism**, stated in terms of the code — not a restated
  symptom, not "handling is buggy".
- **Verify the surface still says what you think.** The plugin under
  `~/.claude/plugins/` is a cache; read the file before citing a line.

### 5. Write the report

Path: `.claude/hass-analysis/postmortems/<YYYYMMDD-HHMM>-postmortem.md`,
shape in `${CLAUDE_SKILL_DIR}/references/report-template.md`. Ordered by cost,
not by frequency. Every defect carries a proposed smallest change, an
executable acceptance check (a case in `hooks/tests/` when the surface is a
hook), and a "risk if wrong" — the ingesting session has no context and cannot
ask.

Then re-read the file you wrote against the anonymization table. Grep it:

```bash
grep -nE '\b(sensor|light|switch|binary_sensor|climate|cover|person|device_tracker)\.[a-z0-9_]{3,}' <report>
grep -niE 'http|token|[0-9a-f]{12,}|/Users/|/home/' <report>
```

Hits that are not `<alias>` placeholders are leaks. Fix them before step 6 —
this check is the artifact being measured, not the intent to anonymize it
(HA-A16).

### 6. Offer the issue — never file silently

An issue is an outward-facing write, so it takes the same protocol as an
instance write (HA-A9): **show the exact body, then ask.**

Render one body per defect into the **canonical issue template**,
`.github/ISSUE_TEMPLATE/postmortem.md` (its headings are fixed so a reader with
no context always finds the same structure; the report→template field mapping
is in `references/report-template.md`). Write each to
`.claude/hass-analysis/postmortems/<report-stem>-D<n>.issue.md` and print it in
full — that file is what `--body-file` reads, so what the user approves is
byte-identical to what is published. Then `AskUserQuestion`, with the
privacy consequence stated inside the options themselves — not in prose above
them, which is not what a person reads before clicking:

- **"File it — anonymized"** · *"Publishes only what you just read: no
  entity_ids, no area or device names, no values, no timestamps of events, no
  session id. Integration names and error text are included — they are the
  diagnostic payload."*
- **"Show me the diff against the local report first"** · *"Same content,
  minus the session id and with clock times reduced to offsets. Nothing else
  differs."*
- **"Keep it local"** · *"Nothing leaves this machine. The report stays in
  `.claude/hass-analysis/postmortems/` and you can file it later."*

Default to local. A silent `gh issue create` is a bug in this command.

On yes:

```bash
# One source of truth for the filing target: plugin.json's repository field,
# never a literal duplicated here (D1). If this does not resolve, stop — see
# the "repository does not resolve" edge below.
repo="$(jq -r .repository "${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json" \
  | sed 's#https://github.com/##')"

# Dedup first — the fingerprint comment at the foot of every body is the key.
gh issue list --repo "$repo" \
  --search "in:body <fingerprint>" --state all --json number,title,url
# New defect: file the rendered template body verbatim.
gh issue create --repo "$repo" \
  --title "<class>: <defect title>" --body-file <rendered-body> --label postmortem
```

One issue per defect, not one per report — a report is a session, an issue is
a bug. A fingerprint match (`<!-- hass-analysis-defect:
<class>/<surface-basename>/<slug> -->`) means comment the new occurrence count
on the existing issue instead of opening a duplicate. Handle the edges rather
than letting the command fail mid-way:

- **`gh` absent or unauthenticated** → say so, leave the bodies on disk, and
  give the `.../issues/new` URL to paste into. Do not attempt another
  transport.
- **`--label postmortem` errors** because the label is missing → create it once
  (`gh label create postmortem -c BFD4F2 -d "hass-analysis self-audit"`) or
  retry without the flag. Never drop the body on the floor.

### 7. Confirm

Report path, defect count by class, rejected count, and — for anything filed —
the issue URLs. Then stop. This command does not fix the plugin: the repo is a
cache here, edits to it are lost on the next update, and the document is the
transport.

## Iron Laws

1. **Never edit plugin files from a user project.** `~/.claude/plugins/` is a
   cache. The report is how a fix reaches the source.
2. **Anonymized at birth** — one artifact, one standard, verified by grepping
   the written file (§5), never by intending to have been careful.
3. **Evidence or nothing.** Every defect quotes a line with a timestamp. A
   defect written from memory alone is not written.
4. **Never file an issue without the exact body shown and an explicit yes.**
5. **Name the surface or drop the finding.** Complaints are not defects.
6. **The plugin does not grade itself.** No health score, no "N defects means
   quality is X". Defects, evidence, proposals.
