# Architecture - OpenCode Autonomous Lab

This document describes the shipped lab: what the repository contains, how configuration is rendered, where the trust boundaries are, how work is routed through a flat agent roster, how the project setup wizard and license gate sit behind human gates, how encrypted backups protect (and fail to protect) the host, and how the known failure modes behave. Operator instructions, agent/MCP tables, and troubleshooting steps live in `README.md`; this file is the deeper design record.

## 1. Scope: shipped vs operator-provided

Shipped by this repository:

- Sanitized configuration template with 13 `agent{}` entries, 2 plugins (`@dv.nghiem/flowdeck`, `opencode-mem`), and 12 MCP ids (8 enabled, 4 disabled).
- Governance and specialist assets: `config/AGENTS.md` (the operating constitution, byte-identical to the deployed copy), 17 agent markdown files under `config/agents` (the read-only `advisor` plus 16 curated specialists), and 20 skill directories (99 files) under `config/skills`.
- Idempotent provisioning (`bootstrap-server.sh`) and deployment (`deploy.sh`), two helper scripts under `scripts/`, three systemd units under `systemd/`, one optional Caddy example under `caddy/`, and the test suites under `tests/`.

Operator-provided on the target host (not installed by this repository):

- A FreeLLMAPI gateway answering at `http://127.0.0.1:3001/v1`.
- Secret values (`FREELLMAPI_API_KEY`, `GITHUB_PERSONAL_ACCESS_TOKEN`), supplied through the deploy operator's environment.
- Firewall policy (`ufw`), Caddy basic-auth values, and trust in the Caddy local CA on each client, if the optional LAN front door is used.
- A private GitHub repository, only if optional backup sync is enabled.

Bootstrap installs platform dependencies only. It does not create a dedicated service user, does not install or configure a firewall, and does not replace an existing OpenCode binary (it installs the pinned `@opencode/cli@2.6.6` only when no binary is present).

## 2. Topology and trust zones

The topology is deliberately flat: one operator, one loopback control plane, a router agent, and a pool of specialists.

```
Operator (host terminal or local browser)
  |  optional: LAN browser -> Caddy :443 (tls internal + basic auth)
  v
systemd opencode-web.service
  OpenCode serve 127.0.0.1:4096            <- control plane, loopback only
  |
  +-- orchestrator (FlowDeck plugin, default_agent)
  |     +-- 13 JSON agents + 17 markdown agents (flat specialist pool)
  |     |     +-- FreeLLMAPI 127.0.0.1:3001/v1   (free-tier models)
  |     +-- MCP subprocesses (8 enabled, 4 disabled)
  |
  +-- opencode.env (mode 600) loaded via EnvironmentFile=

systemd timer 03:00 -> opencode-backup -> encrypted snapshot
                                          (optional off-host sync)
```

The Universal Keygen is a separate operator service on the same loopback boundary (`127.0.0.1:8095`, installed at `<KEYGEN_HOME>`): it is not shipped in this repository, and only its public verification pem is referenced by the blueprint.

There is no organizational layer between the operator and the specialist pool. The orchestrator is a router, not an authority: it can assign work to agents, but it cannot approve a release, issue a license, set a price, or claim a delivery. Those decisions are reserved to the operator (section 6). The roster is engineering-only: the `advisor` is read-only, and every other agent is an engineering, data, or operations specialist.

Trust zones:

- **Zone 0 - operator (human).** Holds the four mandatory gates. Nothing the agent produces is final until the operator acts.
- **Zone 1 - control plane (loopback).** OpenCode on `127.0.0.1:4096` and the FreeLLMAPI gateway on `127.0.0.1:3001`. Anything that can reach 4096 can drive a shell-allowed agent as the service user; anything that can reach 3001 can spend the operator's upstream quota.
- **Zone 2 - host state.** Rendered config, env file, backup key, and archives. All secret-bearing files are mode 600 and owned correctly for the service user.
- **Zone 3 - untrusted inputs.** Remote MCP responses (if enabled), third-party package code fetched at runtime, model output, and the optional sync remote. Nothing here is trusted merely because it connected successfully.
- **Optional edge - Caddy.** When the LAN front door is deployed, Caddy is the only LAN-reachable listener: TLS from a local CA, HTTP basic auth against an env-supplied bcrypt hash, `:80` redirect-only, reverse proxy to `127.0.0.1:4096`. mDNS advertises the hostname to the whole L2 segment, so this zone is published to the LAN by design.

## 3. Configuration layers

| Layer | Source | Materialized as | Changed by |
|---|---|---|---|
| Blueprint | this repository | `config/opencode.template.json`, scripts, units, Caddy example | repository edits, then deploy |
| Rendered host config | `deploy.sh` | `opencode.json` (600), `opencode.env` (600), rendered units (644) | re-running deploy |
| Governance | `config/AGENTS.md` | copy in `OPENCODE_HOME` | deploy |
| Agent definitions | JSON `agent{}` map and markdown files in `config/agents` | merged agent configuration | deploy |
| Runtime environment | systemd unit | `EnvironmentFile=`, `FLOWDECK_DISABLE_MCP`, `PATH`, bind address/port | deploy / unit edits |
| Operator environment | external | FreeLLMAPI gateway, Caddy, firewall, backup key custody | operator |

Rules that follow from the layering:

- The template is the source of truth. A rendered `opencode.json` is disposable output: edit the template and re-deploy instead of editing the rendered file in place.
- Secrets exist only in the rendered env file (and its mode-600 `.bak.*.secret` predecessor). They never appear in the template, a unit file, or a commit.
- `FLOWDECK_DISABLE_MCP=websearch,grep_app,magic` is a runtime layer below the JSON `enabled` flags: those three servers stay off even if a future template edit turns them on. Enabling one deliberately means changing both layers.
- The operator environment is not managed by this repository. A gateway outage or a firewall mistake is an operator-side failure, not a rendering bug.

## 4. Rendering pipeline: sentinel -> python -> 600

Nothing operator-specific is committed. Deployment is a one-way rendering pipeline from template to host files:

1. Validate inputs. `deploy.sh` requires absolute install paths and rejects relative paths, `/`, `..`, spaces, `%`, control characters, and shell/sed metacharacters (`& | \ " $` and backtick). Secrets are validated against `[A-Za-z0-9._~+/=:@-]` and a placeholder denylist; failures exit without echoing any value. No tracing is ever enabled.
2. Probe capability. Deploy captures `opencode serve --help` (with an isolated HOME so the probe writes no state) and enables `--auto` in the unit only when an anchored help line advertises it.
3. Render the JSON with python3, not sed: load `config/opencode.template.json`, walk every string replacing the sentinel `@WORKSPACE_ROOT@` (in this template, the MCP workspace root, rendered from `WORKSPACE_ROOT`, default `$HOME/projects`), dump preserving loaded key order with two-space indent. The render fails if any `@PLACEHOLDER@` remains or if the output matches a credential shape. Template secrets stay as `{env:FREELLMAPI_API_KEY}` and `{env:GITHUB_PERSONAL_ACCESS_TOKEN}` references; values never enter the JSON.
4. Write `opencode.env` from a temp file under `umask 077` using `printf '%s=%s\n'` (never shell expansion into a heredoc), chmod 600.
5. Render the three systemd templates with the same python approach: substitute user, home, workdir, binary path, port/hostname, backup paths, and the probed auto flag; fail on any remaining placeholder.
6. Install with explicit modes: rendered JSON and env file 600 (and `chown`ed to `SERVICE_USER` when it differs from the invoking user, with `OPENCODE_HOME` made traversable at 711), helper scripts 755, units 644. A differing previous `opencode.json` is preserved first as a mode-600 `.bak.<timestamp>.secret` file; identical renders are detected by SHA-256 and reported unchanged, which is what makes deploy idempotent.

`config/AGENTS.md` is rendered separately with the same python approach: `@WORKSPACE_ROOT@` becomes `OPERATOR_HOME` (default `$HOME`) and `<KEYGEN_HOME>` becomes `KEYGEN_HOME` (default: the keygen install directory on the operator host), because the wizard and licensing paths in the constitution are home-relative (`projects/`, `.vexel-secrets/`). The rendered file is installed atomically at mode 644, and a remaining placeholder fails the deploy. The JSON template keeps its own meaning: there `@WORKSPACE_ROOT@` is the MCP workspace root rendered from `WORKSPACE_ROOT`.

`DRY_RUN=1` runs steps 1-5 into temp files and prints the plan (including the probe outcome) while writing nothing. `TEST_ROOT=<dir>` redirects every output root under one directory and implies `SKIP_SYSTEMD=1`, so the full pipeline is exercisable without host effects. The rendered web unit binds `--hostname 127.0.0.1 --port 4096` and loads secrets only through the absolute `EnvironmentFile=`.

## 5. Agent routing and MCP trust

Routing is by task shape, not by rank. The approved free-tier set is exactly three models:

- `opencode/subq-savant-1.4-free` - top-level `model`, hidden `title` agent (`agents.title.model`), `advisor`, `qa`, `devops-sre`, `docs`, `build-resolver`, `data`, `infra`, and 8 specialists.
- `freellmapi/deepseek-v4.1-flash` - `small_model`, `build`, `backend`, `frontend`, and 5 specialists.
- `freellmapi/llama-3.3-70b-instruct` - `plan`, `architect`, `security`, and 3 specialists.

Temperatures mirror the intent: 0.05 for precision work (`security`, `qa`, `build-resolver`), 0.1-0.2 for execution and operations, 0.25-0.3 for advice, planning, and writing. The hidden built-in `title` agent is overridden through the plural `agents.title` key, so the `agent` map stays at 13 entries. The gateway catalog may advertise more model IDs, but the catalog is not an approval list; no configuration points at a paid provider.

The roster has three behavioral layers:

- **`advisor` (read-only primary).** Deny-all permission except `read`, `glob`, `grep`, `list`, `memory`; `task`, `write`, `edit`, and `bash` are false. It turns an idea into a clarified spec, a small milestone plan saved to disk, and a copy-pasteable prompt. It cannot execute, so it cannot cross a human gate by accident.
- **`orchestrator` (plugin-provided default agent).** Drives `fd-task -> fd-review -> fd-execute -> fd-verify -> fd-done`, routes to named agents or categories (`cognition`, `execution`, `verification`, `governance`, `specialist`), and collects results. It is not in the JSON map and not a markdown agent. It delegates source changes instead of writing them.
- **Execution agents.** `build` and `plan` are the primary modes; `architect`, `backend`, `frontend`, `security`, `qa`, `devops-sre`, `docs`, `build-resolver`, `data`, `infra`, and the 16 markdown specialists are subagents. Waves stay at 3-4 files, and no two subagents edit one file in the same wave.

The operating constitution (`config/AGENTS.md`, rendered into `OPENCODE_HOME` by deploy) codifies the same split: role separation, the four human gates, the $0 rules, the seven-dimension project setup wizard, and the keygen/Ed25519 licensing model. It is the behavioral contract; this document is the design record behind it.

MCP trust properties that shape operations:

- 10 local servers run as subprocesses of the service. Nine launch through `npx -y <pkg>@<version>` or `uvx <pkg>==<version>` with exact version pins; `github_mcp` runs the official `github/github-mcp-server` Docker image pinned by digest. Pins make starts reproducible, but `npx`/`uvx` still resolve packages at first start, so a cold cache needs network (or a pre-warmed cache), and Dependabot cannot see versions or digests embedded in the template JSON - refresh them manually and re-deploy.
- `github_mcp` is the official `github/github-mcp-server` image pinned by digest; `tokenOptimizer` is no longer shipped in the blueprint. Running `github_mcp` as a container adds host prerequisites: the service user needs Docker socket access (root-equivalent) or the service must run as root; the image must be pre-pulled or loaded for offline starts; and `GITHUB_PERSONAL_ACCESS_TOKEN` must exist in the runtime environment for `-e GITHUB_PERSONAL_ACCESS_TOKEN` to resolve (inherited from the MCP child environment, never in argv). A config reload does not necessarily restart the container - verify with `opencode mcp` list/status.
- `fetch`/`time` use the Python official packages (`mcp-server-fetch`, `mcp-server-time`, both `==2026.12.18`) via `uvx` because the old npm names return 404. Bootstrap installs `uv` into the invoking user's `~/.local/bin`; the rendered web unit ships an explicit `Environment=PATH=` line, so `uvx` (and `npx`) resolve for MCP subprocesses without operator edits.
- All MCP children and agent shells inherit the service environment, including both tokens. There is no per-server env filtering in the template, which is why the GitHub token should be a separate, fine-grained, read-only PAT and the operator `gh` token must stay out of `opencode.env`.
- `grep_app`, `websearch`, `magic`, and `fetch` are disabled in the template, and the first three are additionally blocked at runtime by the unit. If enabled, the remote two feed untrusted third-party text to a `bash: allow`, `edit: allow` agent: an indirect prompt-injection surface, not a neutral search tool.
- `filesystem` and `sqlite` are scoped by the rendered sentinel: the filesystem root and `@WORKSPACE_ROOT@/dev.db` follow the deployed `WORKSPACE_ROOT`, not the template text.

## 6. Human gates and the $0 controls

The agent can write code and run commands, but it has no authority over the operator's commercial, licensing, or delivery position. The four gates are architectural, not policy prose:

| # | Gate | Operator action | Why the agent cannot cross it |
|---|---|---|---|
| 1 | Offline release sign-off | Tests and approves the exported offline build before delivery | The repository ships no release-signing or delivery mechanism; the agent can only produce a candidate export and summarize it |
| 2 | License key issuance | Issues customer keys through the loopback Universal Keygen (`http://127.0.0.1:8095` or `vexel-keygen` at `<KEYGEN_HOME>`) | No license generator or signing capability is shipped or reachable from the agent's config; only the public pem is referenced |
| 3 | Pricing, warranty, customizations | Sets price, warranty, and scope with the client | No pricing data or client terms exist in the repository or the agent context |
| 4 | Field delivery and replacement | Installs on site, handles media and hardware, supports the customer | Delivery is physical; no agent tool can perform or truthfully claim it |

When a task reaches a gate, the correct behavior is to stop and hand the operator a summary of what is ready for a decision. The read-only `advisor` reinforces the boundary at the front of the workflow, and the orchestrator's pipeline (`fd-verify`, `fd-done`) is where a task is parked for operator review rather than self-approved.

### License keygen and the Ed25519 offline gate

The keygen is an operator tool installed at `<KEYGEN_HOME>` and bound to loopback (`http://127.0.0.1:8095`), with a `vexel-keygen` CLI equivalent. It is not part of this repository and is never exposed beyond the host.

- **Issuance (Gate 2).** The operator chooses the product and validity (trial days or quota), and the keygen signs the license. The agent never creates, signs, guesses, or embeds a key.
- **Verification.** A licensed product checks the Ed25519 signature offline against the public pem at `@WORKSPACE_ROOT@/.vexel-secrets/vexel-public.pem`. No network call and no secret on the client are needed.
- **Trial and tamper controls.** Trial days or quotas are part of the license, and clock-tamper detection runs before an expiry date is trusted.
- **Boundary.** Only the public pem is referenced by the blueprint; the keygen's signing operations stay on the operator host and out of the repository and the agent context.

The $0 controls in the architecture:

- **Approved model set only.** Three free-tier models, one loopback provider, no paid provider configured. A model id in the gateway catalog is not an approval.
- **Stop on 429 or provider error.** No retry loop, no model rotation to dodge a limit, no paid fallback. Free-tier work waits; it never bills.
- **Small incremental steps.** 3-4 files per step, saved to disk, so a rate limit or crash loses at most one step.
- **Native-first stacks.** The setup wizard defaults to lightweight native choices (Go + SQLite WAL, vanilla web UI, Kotlin Android, C# WPF or Rust desktop): fewer dependencies, smaller offline exports, and no framework tax on a disconnected host.
- **Clean release exports.** Delivery packages are built from a clean export with no `.env` files, no rendered host config, and no development secrets.
- **Operator-driven upgrades.** `autoupdate` is `notify`; binary upgrades are deliberate, and deploy is re-run afterward so the serve-flag probe matches the new binary.

## 7. Backup cryptography and threat model

Goal: a host-loss event must be recoverable from an off-host encrypted snapshot, and tampering with a snapshot must be detected before its contents are written back as a fully trusted config tree.

Format per backup (three mode-600 files):

- `.enc`: tar.gz of `$HOME/.config/opencode` (plus optional session data), excluding `node_modules`, `*.db-wal`, and `*.log`, encrypted with AES-256-CBC via `openssl enc -aes-256-cbc -pbkdf2 -salt -iter 600000` under a random 256-bit hex key (`openssl rand -hex 32`, key file mode 600).
- `.hmac`: HMAC-SHA256 over the ciphertext, keyed with a domain-separated MAC key derived as `HMAC-SHA256(key, "ocbk-mac-v1")`. AES-CBC alone is unauthenticated and malleable; `openssl enc` cannot do AEAD, so the sidecar is what makes tamper detection possible without breaking restores of earlier archives.
- `.meta`: `format=ocbk1`, cipher, KDF, `iter=600000`, and MAC algorithm. The PBKDF2 iteration count is not stored in the `Salted__` header, so restore reads it from `.meta` and never assumes a default.

Lifecycle properties:

- `verify` requires both sidecars, recomputes the MAC, decrypts with the recorded iteration count, and lists the tar. `restore` refuses on MAC failure before extracting anything.
- Legacy archives have no `.hmac` and were written with the old default 10000 iterations. They cannot be verified; restore accepts them only with explicit `--allow-legacy-archive` and a warning.
- Restore hardens extraction: members are validated (no absolute paths, no `..` traversal, no special-file members, no escaping link targets), extraction goes to a staging directory with `--no-same-owner --no-overwrite-dir --no-same-permissions` (no `-p`, so archived ownership/setuid bits are not honored), targets are checked non-empty before any write, and `--force` is required to overwrite.
- The key file must be mode 600 (group/other access is refused), must not be a symlink, and must live outside the archived directories. It is never included in a backup and never synced. Key loss = data loss. Session data, when included via `BACKUP_INCLUDE_DATA=1`, can contain transcripts with secrets the agent read; the archive is only as safe as its key custody.
- Retention prunes local `.enc`/`.hmac`/`.meta` triples older than the retention window (default 14 days). Optional sync to a private GitHub repository is snapshot-based: preflight requires the repo to be private, each run force-pushes a fresh single-commit `backup` branch containing only the newest trio, and credentials flow only through the `gh` credential helper. Force-push un-references old snapshots but the provider may retain unreachable objects under its own GC policy; do not treat a force-push as cryptographic erasure.
- Future direction: `age` (X25519 with AEAD) is the recommended format for new installs because it removes the CBC-plus-sidecar construction entirely. The shipped format favors restoring archives produced by earlier tooling.

## 8. systemd hardening rationale

The shipped `systemd/opencode-web.service` (template) carries a baseline hardening set that does not break agent workflows:

- `EnvironmentFile=` on the mode-600 env file (secrets never inline), `NoNewPrivileges`, `PrivateTmp`, `ProtectKernelTunables`, `ProtectKernelModules`, `ProtectControlGroups`, `RestrictSUIDSGID`, `LockPersonality`, and `SystemCallArchitectures=native`. These reduce kernel/privilege-escalation surface without restricting the filesystem access the agent legitimately needs.
- `Environment=FLOWDECK_DISABLE_MCP=websearch,grep_app,magic`: a runtime deny list for the two remote search services and the UI generator, none of which the offline/LAN workflow needs. It is defense in depth over the JSON `enabled` flags, not a substitute for them.
- `StartLimitIntervalSec=60` with `StartLimitBurst=5` and `RestartSec=5`: a broken unit fails loudly instead of restart-looping and flooding logs.
- Deliberately absent: `ProtectHome` / `ProtectSystem=strict`. The shipped permission model (`external_directory: allow`, project workspaces under the service home) would break under those directives, so they are left as operator options for locked-down deployments, not defaults.

The backup service and timer are minimal templates: a oneshot running `opencode-backup backup` as the service user with `BACKUP_DIR`, `BACKUP_KEY_FILE`, and `BACKUP_SYNC_REPO` rendered into its environment by deploy (an empty `BACKUP_SYNC_REPO` disables sync). `BACKUP_INCLUDE_DATA` and `BACKUP_RETENTION_DAYS` still come from the service environment; set them through a systemd drop-in if needed, and test a restore before relying on new hardening.

The dominant control remains `SERVICE_USER`. Hardening flags do not contain a root-running agent whose config allows arbitrary shell and edits; a dedicated unprivileged user, the loopback bind, and an isolated host do. Deploy defaults `SERVICE_USER` to the invoking user, so a `sudo` deploy produces a root service unless overridden - see the warning in `README.md`.

## 9. Project isolation

`scripts/new-lab-project` is an organizational boundary, not a sandbox:

- Names are restricted to `^[a-z0-9][a-z0-9-]{0,39}$`; existing targets are refused. `PROJECTS_ROOT` must be absolute, not `/`, free of `..` and control characters, and never inside `/etc`, `/usr`, `/bin`, or the OpenCode config directory.
- Each project is its own `git init -b main` repository with a seeded `.gitignore` (env files, keys, archives, databases, `node_modules`, `.opencode/`) and launches OpenCode inside that directory, probing the global `--auto` flag capture-first before exec.
- The global agent still runs with `permission."*": "allow"` and the MCP filesystem/sqlite scopes follow the deployed `WORKSPACE_ROOT` (rendered from `@WORKSPACE_ROOT@`), so projects under that root share one trust domain. Isolation keeps workspaces, git history, and stray secret files tidy; it must not be relied on as a security boundary between mutually distrustful users.
- On a new build idea, the orchestrator runs the setup wizard in the new workspace: it presents the seven numbered dimensions, saves `project-wizard.json` plus `justfile`, and only then writes application code. Section 10 documents the dimensions and the license gate.

## 10. Build factory operating model: setup wizard and license gate

The operating constitution (`config/AGENTS.md`) defines how a new product is shaped before code is written and how it is licensed after it is built. Both flows are operator-gated and both are recorded on disk.

### Project setup wizard

For a new build idea where no wizard config exists yet (`@WORKSPACE_ROOT@/projects/<slug>/project-wizard.json`), Phase 1 runs before any application code: create the workspace with `new-lab-project <slug>`, inspect the installed host SDKs (`go`, `rustc`, `dotnet`, `node`, `python3`, `adb`), and present exactly seven numbered dimensions, each with a clearly marked Recommended option:

1. **Target Platforms** - Web, Desktop, Android (wireless `adb`), or **All Platforms (Recommended: unified API + Web + Desktop + Android)**.
2. **Backend Language & DB** - **Go (`net/http`/`chi`) + SQLite WAL (Recommended)**, Python FastAPI + SQLite/PostgreSQL, TypeScript/Node + SQLite WAL, or C# `.NET 9` Minimal API + SQLite.
3. **Frontend Language & UI** - **vanilla HTML5/CSS3/JS (Recommended)**, Vite + React + TypeScript + Tailwind, or native platform UI (C# WPF / Rust Slint desktop, Kotlin Jetpack Compose Android).
4. **Dynamic Multi-Device UI & Custom Branding** (one umbrella dimension) - app name, brand name (default Vexel Soft), primary color, logo mode (generated SVG or uploaded file), welcome/first-launch page, and an adaptive layout for desktop wide-screen, web browser, and phone portrait with an Arabic RTL / French / English toggle.
5. **Deployment & Hosting Mode** - **offline-first + local LAN Wi-Fi sync (Recommended)**, self-hosted server (Docker/systemd behind Caddy), cloud-hosted SaaS, or hybrid (offline SQLite + `sync_outbox` background sync).
6. **Licensing Model** - Free (unlicensed, first-launch admin setup only) or **Paid/Trial (Recommended: Ed25519 offline license gate)** with trial days/quotas and clock-tamper protection.
7. **Build & Export Targets** - Linux binary, Windows `.exe`, Android `.apk` (wireless `adb`), and a clean offline handover archive under `dist/`.

Phase 2 begins only after the operator answers: save `project-wizard.json` and `justfile`, generate the SVG logo, welcome page, and adaptive multi-device UI shell, build the backend and clients in 3-4 file waves, and stop at Human Gate #1.

### License keygen and the Ed25519 gate

The keygen is an operator tool installed at `<KEYGEN_HOME>` and bound to loopback (`http://127.0.0.1:8095`), with a `vexel-keygen` CLI equivalent. It is not shipped in this repository and is never exposed beyond the host.

- The operator issues every customer key manually (Gate 2), choosing the product and validity (trial days or quota).
- Licensed products verify offline with Ed25519 against the public pem at `@WORKSPACE_ROOT@/.vexel-secrets/vexel-public.pem`; verification needs no network and no secret on the client.
- Trial limits and clock-tamper checks make an expired license or a rolled-back clock fail closed.
- The agent never creates, signs, guesses, or embeds a key, and the keygen's signing operations never enter the repository or the agent context; the public pem is the only key artifact referenced.

## 11. Failure modes

| Failure | Effect | Shipped mitigation / operator action |
|---|---|---|
| Unit passes `--auto` to `serve` on v2.6.6 | `ERROR Unrecognized flag: --auto in command opencode serve`; crash loop | Capability probe omits the flag unless advertised; autonomy comes from `permission."*": "allow"`; start-limit burst caps loops |
| FreeLLMAPI down or not on 3001 | All model-backed agents fail; there is no local fallback | Operator starts the loopback gateway before the service; never switch to a paid model to work around it |
| HTTP 429 or provider error | Requests throttle or fail | Stop and report; no retry loop, no model rotation to dodge the limit |
| `uvx`/`npx` missing or not on service `PATH` | `fetch`/`time` and npx-based MCPs fail to start | The rendered web unit ships an explicit `Environment=PATH=` line; bootstrap installs `uv` for the invoking user. Keep the shipped unit, or add the paths yourself if you run the service another way |
| Old npm fetch/time configs | npm 404 on connect | Template pins Python official packages via `uvx ...==2026.12.18` |
| Offline first start | `npx`/`uvx` pins cannot resolve or the `github_mcp` image is not loaded; plugin install warns and continues | Pre-warm caches or pre-pull the pinned image, or deploy with network; check `opencode debug agents` for the plugin-provided `orchestrator` |
| Docker socket inaccessible to the service user | `github_mcp` container fails to start | Grant socket access (root-equivalent) or run the service as root; pre-load the image; verify with `opencode mcp` list/status |
| `default_agent` unresolved | Default sessions have no orchestrator | Re-run deploy plugin installation (`PLUGIN_INSTALL=1`) with network; `orchestrator` is plugin-provided (FlowDeck), not one of the 13 JSON agents |
| Wrong `WORKSPACE_ROOT` render | sqlite/filesystem MCPs point at the wrong tree (`@WORKSPACE_ROOT@/dev.db`) | Re-deploy with the intended `WORKSPACE_ROOT`; sentinel rendering is validated and placeholder-free |
| Working directory missing | Web service start can fail when changing into `WorkingDirectory` | Create `WORKSPACE_ROOT` before starting; `new-lab-project` creates its parent |
| Secret value fails charset/placeholder validation | Deploy exits before writing, value never echoed | Use a real token with allowed characters; re-export and re-run |
| MCP configured but tools missing | A disabled entry (or runtime deny) hides the server | Check `enabled` in the template and `FLOWDECK_DISABLE_MCP` in the unit; enable deliberately in both layers |
| Tampered or corrupt backup | MAC verification fails; restore refuses and writes nothing | Re-take a backup; investigate custody of key and archives |
| Legacy archive (no MAC, iter 10000) | `verify` refuses; `restore` requires `--allow-legacy-archive` | Explicit flag plus warning; integrity cannot be checked |
| Backup key lost or over-permissive | Lost key = unrecoverable archives; permissive key is refused at runtime | Store the key separately from archives; keep mode 600 |
| Caddy auth env missing/wrong spelling | UI auth fails or site will not validate | Use `{$OPENCODE_BASIC_AUTH_USER}` / `{$OPENCODE_BASIC_AUTH_HASH}` from a 600 env file; `basicauth` on 2.6.2, `basic_auth` on newer Caddy |
| Browser certificate warning | Caddy local CA not trusted on that client | Trust the local root CA on the client; use `https://opencode.local`, never plain HTTP for the UI |

Maintenance notes: `autoupdate` is `notify` in the template, so binary upgrades are deliberate; after upgrading OpenCode, re-run `deploy.sh` so the serve-flag probe re-evaluates. MCP pins (npx/uvx versions and the `github_mcp` image digest) inside `config/opencode.template.json` are invisible to Dependabot and must be refreshed manually. Copied skills may trip naive secret scanners with their own detection patterns; judge hits in `config/skills` by whether a value is a live credential, not by pattern alone. The shipped `.gitignore` excludes env files, keys, archives and sidecars, databases, `*.bak.*` backups, `service.json`, and build output.

## 12. Platforms

Target platform: Debian/Ubuntu on a single trusted host, OpenCode v2.6.6, Caddy 2.6.2 from apt (directive spelling `basicauth`; newer Caddy uses `basic_auth`), FreeLLMAPI on loopback port 3001. `bootstrap-server.sh` targets Debian/Ubuntu and exits clearly on other operating systems in real runs. Windows use is client-only for the optional LAN front door: open `https://opencode.local` from a Windows host browser with the Caddy local CA trusted; WSL is for terminal/SSH work, with the UI served through the same Caddy path rather than any WSL-local shortcut. The default supported deployment remains loopback on the host itself.
