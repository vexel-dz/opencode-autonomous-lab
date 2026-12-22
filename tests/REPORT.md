# tests/REPORT.md — QA verification report

- **Date:** 2026-12-22 (solo-operator factory / 17-agent model, 12 MCP ids)
- **Repo:** `opencode-autonomous-lab`
- **Harness:** `tests/run-tests.sh`
- **Aggregate result:** **PASS** — `RESULT: PASS (bash -n clean, 4/4 suites passed)`, exit code 0.
- **Assert total:** 359 across the four suites (test-config 263, test-deploy 67, test-new-lab-project 13, test-backup 16).

## Environment / tool versions

| Tool | Version / status |
|---|---|
| OS | Linux (Ubuntu, kernel 6.8.0-155-generic) |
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
# YAML frontmatter of all 17 agent markdown files (yaml.safe_load per block)
python3 - <<'PY'
from pathlib import Path
import yaml
for path in sorted(Path("config/agents").glob("*.md")):
    text = path.read_text().splitlines()
    end = next(i for i in range(1, len(text)) if text[i].strip() == "---")
    assert isinstance(yaml.safe_load("\n".join(text[1:end])), dict), path
PY
# full suite
bash tests/run-tests.sh
```

Result: `bash -n` clean on 9 scripts; JSON valid; 17/17 agent frontmatters parse as YAML mappings; `RESULT: PASS (bash -n clean, 4/4 suites passed)`, exit code 0.

## Per-suite results

| Check group | Result | Notes |
|---|---|---|
| `bash -n` (every repo shell script) | **PASS** | 9 scripts: `tests/*.sh` (5), `bootstrap-server.sh`, `deploy.sh`, `scripts/new-lab-project`, `scripts/opencode-backup` |
| `test-config` | **PASS** | 263 asserts. Template: `model == agents.title.model == opencode/subq-savant-1.4-free`, `small_model == freellmapi/deepseek-v4.1-flash`; **model allowlist** (approved set `{freellmapi/deepseek-v4.1-flash, freellmapi/llama-3.3-70b-instruct, opencode/subq-savant-1.4-free}`) asserted on `model`, `small_model`, every `agent{}.model` and `agents.title.model` only — never on the provider catalog; `provider` has no `ollama`; **13 `agent{}` entries with the exact roster** (`advisor`, `build`, `plan`, `architect`, `backend`, `frontend`, `security`, `qa`, `devops-sre`, `docs`, `build-resolver`, `data`, `infra`), `title` not in `agent{}`; **12 MCP ids** with `enabled: false` for `fetch`/`magic`/`grep_app`/`websearch` and `true` for the other 8, `tokenOptimizer` absent, every local command pinned (`@x.y.z`, `==x.y.z` or `@sha256:<64 hex>`), `github_mcp` argv asserted by exact list equality with the full digest and `-e GITHUB_PERSONAL_ACCESS_TOKEN` (no token value), no deprecated-pin fixtures; 2 plugins; freellmapi sentinel apiKey + loopback baseURL and every `apiKey` is an `{env:...}` sentinel; `$schema`/`autoupdate`/permission block; `@WORKSPACE_ROOT@` sentinel; whole-repo secret scan (3 allowlisted pattern-definition hits only) and no live workspace path; **17 agents exactly** (expected file set, no `*.template.md`, no retired company agents, no `COMPANY_PULSE*`/`CTO_MEMORY*` files); every markdown `model:` in the approved set; **advisor read-only primary** (`mode: primary`, `permission "*": deny` plus exactly read/glob/grep/list/memory allow, no write/edit/bash/task; tools write/edit/bash/task false and read/glob/grep/list/memory true); **advisor JSON↔md consistency** (`mode`, `model`, `temperature`, permission map); docs (English-only, four human gates, `$0`, `127.0.0.1`, no retired company terms, every referenced path exists); unit template (no `--auto`, loopback binding, `EnvironmentFile=`, `FLOWDECK_DISABLE_MCP=websearch,grep_app,magic`, no inline KEY/TOKEN/SECRET, hardening, one `ExecStart`); **parity**: `config/AGENTS.md` sanitized copy normalized and equal to live (`@WORKSPACE_ROOT@` ×4 → `$HOME`, `<KEYGEN_HOME>` ×2 → keygen home), placeholder counts, trailing newline and line count asserted; `config/agents` equals live via `diff -r -x '*.bak.*'`, skills tree hash-equal (104 entries) |
| `test-deploy` | **PASS** | 67 asserts in temp TEST_ROOTs only. Rendered JSON (600, no sentinel), `{env:...}` preserved and fake values absent from files and combined output (incl. 12-char prefixes), `opencode.env` 600, idempotent rerun (byte-identical JSON and AGENTS.md, identical env hash), `.bak.*.secret` 600 with previous content, `--auto` probe both branches with stubbed opencode, secret rejections (newline, `$`, placeholder, `WORKSPACE_ROOT` `&`/`%`/`|`), `SERVICE_USER=nobody` ownership/mode, rendered units verified with `systemd-analyze`; **deployed agents count 17 including `advisor.md`**, every retired company agent excluded, `COMPANY_PULSE.template.md` excluded and no `COMPANY_PULSE.md` in a fresh root; **deployed `AGENTS.md`** exists at mode 644 with its trailing newline, contains the rendered `$OPERATOR_HOME/projects` and `$KEYGEN_HOME` (both pointed into the temp tree), contains neither `@WORKSPACE_ROOT@` nor `<KEYGEN_HOME>` |
| `test-new-lab-project` | **PASS** | 13 asserts: rejects `Demo`, `../x`, empty, 41 chars, duplicate, `PROJECTS_ROOT=/` (creates nothing); `--no-launch` creates git work tree on `main` + `.opencode/`; stub-opencode launch exits 0 |
| `test-backup` | **PASS** | 16 asserts: `.enc` 600 + `.hmac` + `.meta` (iter 600000); verify; list; restore round-trip (tree + binary); 1-byte tamper fails verify and restore leaves the target untouched; traversal member rejected without writing; legacy iter-10000 archive refused without `--allow-legacy-archive`, restores with flag + warning; retention prunes archive + sidecars; group-readable key refused |

**Aggregate exit code:** 0.

## Changes in this pass (docs + tests)

- **`README.md` / `ARCHITECTURE.md` corrections.** The constitution is now
  described as the sanitized copy with two portable placeholders
  (`@WORKSPACE_ROOT@`, `<KEYGEN_HOME>`) that `deploy.sh` renders at install
  time (mode 644, atomic, fails closed) - not as byte-identical to the deployed
  file. Placeholder semantics are explicit and non-contradictory: in
  `config/opencode.template.json` the sentinel is the MCP workspace root
  rendered from `WORKSPACE_ROOT`; in `config/AGENTS.md` the same token denotes
  the **operator home** and renders from `OPERATOR_HOME` (default `$HOME`),
  because `projects/` and `.vexel-secrets/` are home-relative; `<KEYGEN_HOME>`
  renders from `KEYGEN_HOME`. `OPERATOR_HOME` and `KEYGEN_HOME` were added to
  the documented deploy environment contract. The literal keygen default path
  is not written in the docs because the repo's host-path denylist forbids
  committed `/root` or `/opt` literals; it is documented as "the keygen install
  directory on the operator host".
- **`tests/test-deploy.sh`.** Eight asserts were added to the existing
  TEST_ROOT run, keeping every existing test intact. The deploy invocation
  (and its idempotency rerun) sets `OPERATOR_HOME="$TMP/op-home"` and
  `KEYGEN_HOME="$TMP/keygen-home"` - deliberately different from the
  TEST_ROOT-forced `WORKSPACE_ROOT` - then asserts the deployed `AGENTS.md`:
  exists, mode 644, trailing newline preserved, contains
  `$OPERATOR_HOME/projects` and `$KEYGEN_HOME`, contains no `@WORKSPACE_ROOT@`
  and no `<KEYGEN_HOME>`, and is byte-identical after a second deploy.
- **`tests/test-config.sh`** needed no change in this pass; its normalized
  parity, placeholder-count, trailing-newline, docs and host-path denylist
  asserts remain and still pass.

## Parity

`config/AGENTS.md` is the sanitized copy: expanding `@WORKSPACE_ROOT@` (4x) to
`$HOME` and `<KEYGEN_HOME>` (2x) to the keygen home reproduces the live file
exactly (31 lines, trailing newline), and no other live path literal appears in
`config/**`, `README.md` or `ARCHITECTURE.md`. `config/agents` equals the
live directory (17 agents) with `diff -r -x '*.bak.*'` (two timestamped live
`*.bak.*` files excluded by pattern). The skills tree hash-equals the live
directory (104 entries). The template `provider` block intentionally lists many
more model ids than the approved routing set; only routing fields are
allowlisted. The live `opencode.json` is a rendered deployment, not compared
file-for-file: it keeps `mcp.tokenOptimizer` during the transition (intentional)
and otherwise matches the template's MCP entries (same github digest argv, same
`{env:...}` token sentinel).

## Backport candidates

**None.** No live-sourced permission, model, or syntax defect was found.

Operator-facing wording note (not a backport): `AGENTS.md` keeps the
"Interactive 8-Step Project Setup Wizard" name while enumerating seven
dimensions. The name is the operator's and the seven dimensions are correct;
this is prose, not a permission/model/syntax issue.

Not defects (explicitly checked):

- The sanitization placeholders are intentional: `@WORKSPACE_ROOT@` (4x) and
  `<KEYGEN_HOME>` (2x) are the only difference from live, and normalized parity
  is exact.
- All 17 agent markdown files (`diff -r -x '*.bak.*'` clean) and the skills
  tree (hash-equal) match live.
- The live `mcp.tokenOptimizer` entry (`/root/.config/opencode/opencode.json`) is
  the documented **intentional** transitional asymmetry while the host drains
  it; it is not a defect and must not be removed by a backport.
- The live `github_mcp` command is already the same digest-pinned Docker argv
  with `-e GITHUB_PERSONAL_ACCESS_TOKEN`, and its environment value is the
  `{env:GITHUB_PERSONAL_ACCESS_TOKEN}` sentinel (no literal secret).

## Non-backport findings

- **Resolved:** `deploy.sh` now renders `config/AGENTS.md` into
  `$OPENCODE_HOME/AGENTS.md` (mode 644, atomic, fails closed on a remaining
  placeholder); `README.md` no longer claims byte-identity and no longer says
  the wizard paths follow `WORKSPACE_ROOT`.
- **Remaining, outside this pass's file ownership:** the `deploy.sh` header
  environment list does not mention `OPERATOR_HOME` or `KEYGEN_HOME`, while
  `README.md` says the header is the full contract. Not a
  permission/model/syntax issue, so not a backport.

## SKIPs

None in this run: live `/root/.config/opencode` exists (parity executed),
`systemd-analyze` is installed, and the process runs as uid 0 with a `nobody`
user (ownership check executed).

## shellcheck waiver

`shellcheck` is not installed on this host, so it cannot run here. Waiver:
`bash -n` is mandatory and passes on every shell script in the repo; the scripts
use `set -euo pipefail` (the aggregator deliberately uses `set -uo pipefail` so
all suites run), quoted expansions, and no `eval`. Re-run shellcheck on a host
that provides it before release.

## Secret scan

No credential-shaped hits outside the declared fake fixtures. The scan
allowlists exactly two verbatim upstream copies that *define* detection patterns:

- `config/skills/senior-security/scripts/secret_scanner.py` — regex definition lines
- `config/skills/security/security-standards.md` — quoted pattern examples

Three hits were observed, all on pattern-definition lines. Any hit in those
files that is not a pattern definition fails the suite, and any hit anywhere
else fails it. No real credential is present in the repo.

## Carried-over follow-ups

- The previous whole-tree security audit predates the 17-agent solo-operator
  model; re-run it before release.
- **A-43:** after `gh repo create`, enable secret scanning + push protection +
  Dependabot alerts and assert via `gh api`.
- **A-44:** fresh remote clone re-scan, `git log -p` scan, and no
  `.bak*`/`.env`/`service.json`/`dev.db` in the published tree.
