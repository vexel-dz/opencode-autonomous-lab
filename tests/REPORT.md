# tests/REPORT.md — QA verification report

- **Date:** 2026-12-22 (COMPANY_PULSE / 25-agent sync run)
- **Repo:** `opencode-autonomous-lab`
- **Harness:** `tests/run-tests.sh`
- **Aggregate result:** **PASS** on the latest run — exit code 0 (4/4 suites: `test-config`, `test-deploy`, `test-new-lab-project`, `test-backup`; `bash -n` clean).

## Environment / tool versions

| Tool | Version / status |
|---|---|
| OS | Linux (Ubuntu, kernel 6.8) |
| bash | 5.2.21(1)-release |
| python3 | 3.12.3 (PyYAML 6.0.1 available for frontmatter validation) |
| openssl | 3.0.13 |
| git | 2.43.0 |
| systemd-analyze | systemd 255 (255.4-1ubuntu8.19) — present |
| shellcheck | **not installed** → documented waiver (below) |

## Commands run in this pass

```bash
# syntax / structure
for f in tests/*.sh scripts/* deploy.sh bootstrap-server.sh; do bash -n "$f"; done
python3 -m json.tool config/opencode.template.json >/dev/null
# YAML frontmatter of every config/agents/*.md (PyYAML safe_load)
#   -> 27 files parsed as mappings; COMPANY_PULSE.template.md correctly has none
# full suite
bash tests/run-tests.sh
```

Result: `bash -n` clean on 9 scripts; JSON valid; 27/27 frontmatter blocks parse;
`RESULT: PASS (bash -n clean, 4/4 suites passed)`.

## Per-suite results

| Check group | Result | Notes |
|---|---|---|
| `bash -n` (every repo shell script) | **PASS** | 9 scripts: `tests/*.sh` (5), `bootstrap-server.sh`, `deploy.sh`, `scripts/new-lab-project`, `scripts/opencode-backup` |
| `test-config` | **PASS** | 290 asserts. Template: `model == small_model == freellmapi/qwen3.8-flash-next`; `agents.title.model == opencode/subq-savant-1.4-free` and `title` not in `agent{}`; routing-scoped negative (no `agent{}.model` / `agents.title.model` / top-level `model`/`small_model` is `ollama/` or contains `glm`; provider catalog entries allowed); **25 `agent{}` entries (11 company + 14 engineering, roster by name)** with per-agent model/temperature for the engineering 14; 13 pinned MCP ids; 2 plugins; providers/URLs; `$schema`/`autoupdate`; `@WORKSPACE_ROOT@` sentinel; whole-repo secret scan (3 allowlisted pattern-definition hits only) and no live workspace path; docs (English-only, no `CTO_MEMORY`, 6-department narrative, every referenced path exists); unit template; **`COMPANY_PULSE.template.md`** exists, no frontmatter, no `/root`, no absolute path, no email, no token patterns, placeholders only from the allowed 7-name set; **privacy cross-check** extracts distinctive tokens from the live `COMPANY_PULSE.md` at runtime (21 tokens this run) and asserts none appears in the public seed (0 leaked, private values never printed); **company-agent consistency** compares `mode`, `model`, temperature (when declared) and the permission map between `agent{}` JSON and markdown frontmatter for all 11 company agents (no drift); parity green after two-sided ignores (repo-only `COMPANY_PULSE.template.md`, live-only `COMPANY_PULSE.md`): `config/AGENTS.md` hash equal and 27-entry agents tree hash-equal to live, skills tree hash-equal |
| `test-deploy` | **PASS** | 50 asserts in temp TEST_ROOTs only. Rendered JSON (600, no sentinel), `{env:...}` preserved and fake values absent from files and combined output (incl. 12-char prefixes), `opencode.env` 600, idempotent rerun (byte-identical JSON, identical env hash), `.bak.*.secret` 600 with previous content, `--auto` probe both branches with stubbed opencode, secret rejections (newline, `$`, placeholder, `WORKSPACE_ROOT` `&`/`%`/`|`), `SERVICE_USER=nobody` ownership/mode, rendered units verified; deployed agents include `cto-advisor.md` and exclude `COMPANY_PULSE.template.md`; fresh root has no `COMPANY_PULSE.md`; **preservation test**: a seeded `COMPANY_PULSE.md` (fake private fixture, mode 600) is byte-identical after a deploy |
| `test-new-lab-project` | **PASS** | 13 asserts: rejects `Demo`, `../x`, empty, 41 chars, duplicate, `PROJECTS_ROOT=/` (creates nothing); `--no-launch` creates git work tree on `main` + `.opencode/`; stub-opencode launch exits 0 |
| `test-backup` | **PASS** | 16 asserts: `.enc` 600 + `.hmac` + `.meta` (iter 600000); verify; list; restore round-trip (tree + binary); 1-byte tamper fails verify and restore leaves the target untouched; traversal member rejected without writing; legacy iter-10000 archive refused without `--allow-legacy-archive`, restores with flag + warning; retention prunes archive + sidecars; group-readable key refused |

**Aggregate exit code:** 0.

## Privacy cross-check (live pulse vs public seed)

`/root/.config/opencode/agents/COMPANY_PULSE.md` is the operator's private live file
(gitignored). The suite reads it only when present, extracts distinctive tokens at
runtime (absolute paths, emails, IPs, backticked identifiers, and Founder /
Organization / GitHub / OpenCode home / Workspace root / Server field values),
filters a small generic-tech allowlist, and asserts none appears in
`config/agents/COMPANY_PULSE.template.md`. This run: 21 distinctive tokens, 0 leaked.
When the live file is absent the check prints a SKIP note instead of failing. No
private value is printed by the test or stored in the repo.

## Parity

`config/AGENTS.md` is byte-identical to the live file, and the 27-agent tree and the
skills tree hash-equal the live directories after the two-sided ignores (repo-only
`COMPANY_PULSE.template.md`; live-only `COMPANY_PULSE.md`). The private live pulse
stays out of the repo: `.gitignore` lists `COMPANY_PULSE.md`.

## Backport candidates

No defect was found in the live-sourced repo files: `config/AGENTS.md`, the 27 agent
markdown files and the skills tree are hash-identical to live.

One live-host configuration note (outside the repo, from the live
`/root/.config/opencode/opencode.json`): title generation is routed to
`ollama/qwen2.5-coder:7b`, but Ollama is not installed on this host (no binary, nothing
listening on `127.0.0.1:11434`). The repo template deliberately uses an available
model instead. If the owner wants titles generated on this host, the minimal diff is:

```diff
--- a/opencode.json (live)
+++ b/opencode.json (live)
   "agents": {
     "title": {
-      "model": "ollama/qwen2.5-coder:7b"
+      "model": "opencode/subq-savant-1.4-free"
     }
   }
```

(or `freellmapi/qwen3.8-flash-next`, matching the live `small_model`). Left for the
owner: the README documents that an Ollama-equipped host may intentionally route
titles locally.

## SKIPs

None in this run: live `/root/.config/opencode` exists (parity and privacy checks
executed), `systemd-analyze` is installed, and the process runs as uid 0 with a
`nobody` user (ownership check executed).

## shellcheck waiver

`shellcheck` is not installed on this host, so A-08/A-39 cannot run here. Waiver:
`bash -n` is mandatory and passes on every shell script in the repo; the scripts use
`set -euo pipefail` (the aggregator deliberately uses `set -uo pipefail` so all suites
run), quoted expansions, and no `eval`. Re-run shellcheck on a host that provides it
before release.

## Secret scan (extended patterns)

No credential-shaped hits outside the declared fake fixtures. The scan allowlists
exactly two verbatim upstream copies that *define* detection patterns:

- `config/skills/senior-security/scripts/secret_scanner.py` — regex definition lines
- `config/skills/security/security-standards.md` — quoted pattern examples

Three hits were observed, all on pattern-definition lines. Any hit in those files that
is not a pattern definition fails the suite, and any hit anywhere else fails it. No
real credential is present in the repo.

## systemd-analyze

`systemd-analyze verify` on the three rendered units (`opencode-web.service`,
`opencode-backup.service`, `opencode-backup.timer`) exits 0.

## Wave 5 pending

- **A-43:** after `gh repo create`, enable secret scanning + push protection + Dependabot alerts and assert via `gh api`.
- **A-44:** fresh remote clone re-scan, `git log -p` scan, and no `.bak*`/`.env`/`service.json`/`dev.db` in the published tree.

## Security audit (security-auditor)

- **Date** 2026-12-21; scope whole tree (`.git` excluded); **Verdict PASS**: 0 CRITICAL, 0 HIGH, 3 MEDIUM, 7 LOW; no real credentials present. This audit predates the COMPANY_PULSE/25-agent sync; re-run before release.
- **MEDIUM follow-ups:** M1 `bootstrap-server.sh:228-229` uv installer unverified checksum; M2 `deploy.sh:206` + template plugin list unpinned plugins; M3 `scripts/opencode-backup:149` HMAC key via argv (`/proc` exposure).
- **LOW notes:** L1 hardlink ` link to ` parse; L2 backup unit lacks hardening; L3 OPENCODE_HOME chmod 711 when chown; L4 dry-run temp secrets under /tmp 600 trapped; L5 test `rm -rf` at `/` guarded; L6 SERVICE_HOSTNAME overridable documented; L7 NodeSource key TLS-only.
- **PASS:** no eval/unquoted `rm -rf`/`set -x`/secret echo; path+secret validation; key 600 refusal; restore MAC-before-decrypt traversal rejection no `-p`; systemd absolute EnvironmentFile no inline secret no literal `serve --auto`; Caddy `:80` redirect-only env-only auth `tls internal`; absent service.json/opencode.env/keys/node_modules/memory/.bak/dev.db, no live workspace path.
- **Secret scan:** 13 hits all regex-definition literals (`deploy.sh`, `tests/test-config.sh` SECRET_PATTERNS, `secret_scanner.py`, `security-standards.md`); 1 entropy hit base64 injection example `threat-model.md:175`; template only `{env:}` sentinels.
- **Accepted risks:** deprecated pinned MCPs, full-autonomy permissions, untrusted remote MCPs, SERVICE_USER may be root, CBC+HMAC backups, mDNS LAN advertisement.
