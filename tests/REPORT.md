# tests/REPORT.md — QA verification report

- **Date:** 2026-12-21 (final re-run after the README.md / ARCHITECTURE.md updates)
- **Repo:** `opencode-autonomous-lab`
- **Harness:** `tests/run-tests.sh`
- **Aggregate result:** **PASS** — exit code 0 (4/4 suites: `test-config`, `test-deploy`, `test-new-lab-project`, `test-backup`; `bash -n` clean)

## Environment / tool versions

| Tool | Version / status |
|---|---|
| OS | Linux 6.8.0-155-generic (Ubuntu) |
| bash | 5.2.21(1)-release |
| python3 | 3.12.3 |
| openssl | 3.0.13 |
| git | 2.43.0 |
| systemd-analyze | systemd 255 (255.4-1ubuntu8.18) — present |
| shellcheck | **not installed** → documented waiver (below) |

## Per-suite results

| Check group | Result | Notes |
|---|---|---|
| `bash -n` (every repo shell script) | **PASS** | 9 scripts: `tests/*.sh` (5), `bootstrap-server.sh`, `deploy.sh`, `scripts/new-lab-project`, `scripts/opencode-backup` |
| `test-config` | **PASS** | JSON validity; 14 `agent{}` models/temps; `agents.title.model` (and not in `agent{}`); routing-scoped negative (no `agent{}`/`agents.title` model on `ollama/` or `glm`; provider catalog entries allowed); `small_model`; 13 MCP ids with pinned local commands; 2 plugins; provider keys/URLs; no `betelgeuse`; `tool_call:true`; `$schema`/`autoupdate`; no live workspace path; parity vs live config; extended secret scan; docs; unit template (`Environment=PATH=@SERVICE_PATH@`, no `--auto`, backup `@BACKUP_KEY_FILE@`/`@BACKUP_SYNC_REPO@`) |
| `test-deploy` | **PASS** | First run exposed a product bug: `DRY_RUN=1` was ignored because `deploy.sh` assigned `DRY_RUN=0` before reading it, so a fresh `TEST_ROOT` received a full install (187 files) while `--dry-run` correctly wrote zero. Fixed minimally as `DRY_RUN="${DRY_RUN:-0}"` (argument `--dry-run` still forces 1); re-verified: `DRY_RUN=1` now writes zero files. Full assertions pass: rendered JSON (600, no sentinel), `{env:...}` present and dummy values absent from files and combined output (incl. 12-char prefixes), `opencode.env` 600, idempotent rerun (byte-identical JSON, identical env hash), `.bak.*.secret` 600, `--auto` probe both branches, secret rejections (newline, `$`, placeholder, `WORKSPACE_ROOT` `&`/`%`/`|`), `SERVICE_USER=nobody` ownership, rendered-unit verify; rendered web unit has an absolute `Environment=PATH=` with no `@SERVICE_PATH@`; rendered backup unit `BACKUP_KEY_FILE` is absolute and `BACKUP_SYNC_REPO` is empty or `owner/repo` (web-only `Environment=` KEY/TOKEN/SECRET scan kept scoped) |
| `test-new-lab-project` | **PASS** | Rejects `Demo`, `../x`, empty, 41 chars, duplicate, `PROJECTS_ROOT=/` (creates nothing); `--no-launch` creates git work tree on `main` + `.opencode/`; stub-opencode launch exits 0 |
| `test-backup` | **PASS** | `.enc` 600 + `.hmac` + `.meta` (iter 600000); verify; list; restore round-trip (tree + binary); 1-byte tamper fails verify and restore leaves the target untouched; traversal member rejected without writing; legacy iter-10000 archive refused without `--allow-legacy-archive`, restores with flag + warning; retention prunes archive + sidecars; group-readable key refused |

**Aggregate exit code:** 0.

## SKIPs

None in this run: live `/root/.config/opencode` exists (parity checks executed), `systemd-analyze` is installed, and the process runs as uid 0 with a `nobody` user (ownership check executed).

## shellcheck waiver

`shellcheck` is not installed on this host, so A-08/A-39 cannot run here. Waiver: `bash -n` is mandatory and passes on every shell script in the repo; the scripts use `set -euo pipefail` (the aggregator deliberately uses `set -uo pipefail` so all suites run), quoted expansions, and no `eval`. Re-run shellcheck on a host that provides it before release.

## Secret scan (extended patterns)

No credential-shaped hits outside the declared fake fixtures. The scan allowlists exactly two verbatim upstream copies that *define* detection patterns:

- `config/skills/senior-security/scripts/secret_scanner.py` — regex definition lines
- `config/skills/security/security-standards.md` — quoted pattern examples

Three hits were observed, all on pattern-definition lines. Any hit in those files that is not a pattern definition fails the suite, and any hit anywhere else fails it. No real credential is present in the repo.

## systemd-analyze

`systemd-analyze verify` on the three rendered units (`opencode-web.service`, `opencode-backup.service`, `opencode-backup.timer`) exits 0.

## Wave 5 pending

- **A-43:** after `gh repo create`, enable secret scanning + push protection + Dependabot alerts and assert via `gh api`.
- **A-44:** fresh remote clone re-scan, `git log -p` scan, and no `.bak*`/`.env`/`service.json`/`dev.db` in the published tree.

## Security audit (security-auditor)

- **Date** 2026-12-21; scope whole tree (`.git` excluded); **Verdict PASS**: 0 CRITICAL, 0 HIGH, 3 MEDIUM, 7 LOW; no real credentials present.
- **MEDIUM follow-ups:** M1 `bootstrap-server.sh:228-229` uv installer unverified checksum; M2 `deploy.sh:206` + template plugin list unpinned plugins; M3 `scripts/opencode-backup:149` HMAC key via argv (`/proc` exposure).
- **LOW notes:** L1 hardlink ` link to ` parse; L2 backup unit lacks hardening; L3 OPENCODE_HOME chmod711 when chown; L4 dry-run temp secrets under /tmp 600 trapped; L5 test `rm -rf` at `/` guarded; L6 SERVICE_HOSTNAME overridable documented; L7 NodeSource key TLS-only.
- **PASS:** no eval/unquoted `rm -rf`/`set -x`/secret echo; path+secret validation; key 600 refusal; restore MAC-before-decrypt traversal rejection no `-p`; systemd absolute EnvironmentFile no inline secret no literal `serve --auto`; Caddy `:80` redirect-only env-only auth `tls internal`; absent service.json/opencode.env/keys/node_modules/memory/.bak/dev.db, no live workspace path.
- **Secret scan:** 13 hits all regex-definition literals (`deploy.sh:130-133`, `tests/test-config.sh:187-190`, `secret_scanner.py:166-193`, `security-standards.md:45`); 1 entropy hit base64 injection example `threat-model.md:175`; template only `{env:}` sentinels.
- **Accepted risks:** deprecated pinned MCPs, full-autonomy permissions, untrusted remote MCPs, SERVICE_USER may be root, CBC+HMAC backups, mDNS LAN advertisement.
