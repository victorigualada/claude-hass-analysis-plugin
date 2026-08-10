# Conversion guide — elixir-phoenix → hass-analysis

Every plugin in this lineage ships the recipe of its own port. Chain so far:

```
elixir-phoenix (Oliver Kriska)
  → typescript-nestjs-lit        (docs/conversion-guide.md, dev domain)
    → home-assistant-plugin      (docs/conversion-guide.md, dev domain)
  → hass-analysis                (THIS — first non-development port)
```

`hass-analysis` ports the **architecture**, not the roster: the source plugins
are about *writing code*; this one is about *analyzing a running installation*.
A 1:1 roster port would produce zombie commands (deps-audit, pr-review,
deploy/submit have no analog in analysis), so the roster was right-sized while
every structural mechanism was preserved.

## Identity table

| Property | elixir-phoenix | hass-analysis |
|---|---|---|
| Domain | Elixir/Phoenix development | HA installation analysis |
| Command prefix | `phx:` | `hass:` |
| Commands are | skills (frontmatter `name:`) — no `commands/` dir | same |
| Project gate | `mix.exs` exists | `home-assistant` MCP server configured OR `.claude/hass-analysis/` exists |
| Verification loop | `mix compile && mix test` | `uv run pytest tests/scripts/` + `hooks/tests/run-tests.sh` |
| Law body | 14 Iron Laws (LiveView/Ecto/Security/OTP) | 14 Iron Laws (HA-A*) + 40 automation laws (AUT-*) |
| Law provenance | idioms/community | ha-mcp tool semantics + recorder architecture + stats practice; AUT body from vendored best-practices skill + official docs (cited per law) |
| Compute substrate | mix/BEAM tooling | bundled PEP 723 Python scripts via `uv run` (pandas/scipy) |
| External brain | Tidewave MCP (optional) | ha-mcp MCP server (required for live work; fixture DB offline) |

## Structural mechanisms preserved verbatim (shape, not content)

| Mechanism | Source | Here |
|---|---|---|
| Skills-as-commands, `user-invocable: false` knowledge packs | ✓ | ✓ |
| Agent frontmatter (`model`, `effort`, `maxTurns`, `skills[]`, `permissionMode: bypassPermissions`, `omitClaudeMd`) | ✓ | ✓ |
| hooks.json event map with `if:` tool patterns, `${CLAUDE_PLUGIN_ROOT}`, timeouts, `statusMessage`, `async` | ✓ | ✓ |
| Fail-open hook contract (denies via JSON `permissionDecision`, `\|\| exit 0`) | block-dangerous-ops.sh | block-instance-writes.sh |
| Dual-role gate script (sourced guard + SessionStart banner) | detect-target.sh | instance-gate.sh |
| SubagentStart law injection | inject-iron-laws.sh | inject-iron-laws.sh |
| UserPromptSubmit intent router (session-deduped, never blocks) | route-intent.sh | route-intent.sh |
| Error critic (3-strike structured recovery) | error-critic.sh | error-critic.sh |
| Scratchpad + PreCompact/PostCompact phase re-injection | ✓ | ✓ (dataset id + phase + approval state) |
| CLAUDE.md injection between markers via init skill | `<!-- ELIXIR-PHOENIX-PLUGIN:* -->` | `<!-- HASS-ANALYSIS-PLUGIN:* -->` |
| compound/recall knowledge loop with frontmatter schema | ✓ | ✓ (insight categories) |
| Bash hook test harness in `hooks/tests/` | ✓ | ✓ |

## Concept mapping (development → analysis)

| Development concept | Analysis analog |
|---|---|
| `mix xref` call graph | floor→area→entity topology (`ha_list_floors_areas`) |
| Schema/migration design (ecto-schema-designer) | dataset contract + fetch planning (data-fetcher) |
| N+1 / blocking-I/O detection | data-quality gate (gaps, flapping, stuck, unavailable) |
| Code reviewer agents | correlation-analyst + hypothesis-verifier (adversarial) |
| iron-law-judge | hypothesis-verifier (confounders, FDR survival, n, lag) |
| Dangerous-ops blocker (`mix ecto.drop`, force-push) | tiered instance-mutation gate (`.apply` sentinel; write / destructive / irreversible, per action, non-escalating) |
| Generated-code format hooks | automation-yaml-verifier (AUT mechanical subset) |
| deps-audit supply chain | — no analog (dropped, not forced) |
| deploy/submit | `/hass:automate` (new artifacts) + `/hass:fix` (remediation) — the two approval-gated write paths |
| Linter that only reports | `/hass:fix` — findings are executed, not described |
| Solution docs (`.claude/solutions/`) | insight docs (`.claude/hass-analysis/insights/` + `cache/semantics.json`) |

## New mechanisms with no source analog

- **The compute pipeline** — fetch → dataset contract → `uv run` scripts →
  compact stdout summary. Source plugins delegate computation to the language
  toolchain; analysis has no toolchain, so the plugin ships one.
- **Tiered approval sentinel** (`.apply`) — a single-shot token consumed by
  the PreToolUse hook, in three grammars: a bare slug (write),
  `delete:<target>` (one removal, one target) and `irreversible:<scope>`
  (purge/restore). The hook tiers by the *effective* operation, so a proxy
  cannot smuggle a removal past a write approval, and refuses cross-grammar
  reuse in every direction. Source plugins never gate MCP writes.
- **The remediation loop** — `/hass:fix` turns findings from health,
  investigate and audit-automations into executed repairs, with a
  backup→patch→diff→readback protocol for surgical edits of existing config.
- **Semantic context elicitation** — user-labeled patterns persisted to
  `cache/semantics.json`, fed back as confounders and automation names.
- **Report artifacts** — `templates/artifact-report.html` +
  `render_charts.py` deterministic SVG snippets.

## Porting rules that carried over

1. Skill frontmatter `name:` fields carry the prefix; cross-references inside
   documents must be rewritten together with it.
2. Where a source concept has NO analog, keep the *mechanism* and re-target its
   *purpose* (deps-audit gate → instance-write gate), or drop it explicitly —
   never ship a zombie.
3. Mappings are evidence-backed, not invented: the AUT law body cites its
   sources per law; the Iron Laws state their provenance honestly.
4. Every guard self-gates on the project detection so hooks never bleed into
   unrelated projects.
