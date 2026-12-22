# OpenCode Autonomous Lab

A reproducible, self-hosted OpenCode blueprint for a **solo operator running a local software build factory** on one Debian/Ubuntu machine. The control plane is loopback-bound (`127.0.0.1`): AI drafts, structures, and compiles software; the operator alone decides what ships, who gets a license, what it costs, and how it is delivered.

The blueprint ships a 13-entry JSON agent map, 17 agent markdown files (the read-only `advisor` plus 16 curated specialists), 20 skill directories (99 files), 12 MCP entries (8 enabled, 4 disabled), two plugins, systemd deployment, and encrypted daily backups. Its operating constitution also defines the build-factory workflow: a seven-dimension project setup wizard and a loopback-only license keygen with Ed25519 offline verification. It targets offline/LAN software sold hand-to-hand, so the default deployment has no internet-facing listener and depends on no cloud service.

This repository ships the portable blueprint - templates, scripts, and sanitized configuration - not any operator's live host. It contains no secret values and no rendered live configuration. Secrets are supplied at deploy time through environment variables and are rendered only into a mode-0600 environment file on the target host.

> WARNING: this lab is designed for an isolated host. The shipped
> `permission` block grants the agent full autonomy, including shell and
> file editing. See [Security notes](#security-notes) before exposing the
> UI to any network. Port 4096 must never be exposed publicly; it stays on
> `127.0.0.1:4096`.

## Quick start

Prerequisite on the host before step 1: a FreeLLMAPI gateway serving an OpenAI-compatible API on `http://127.0.0.1:3001/v1`. This repository does not install or configure the gateway.

```bash
git clone <your-repo-url> opencode-autonomous-lab
cd opencode-autonomous-lab

# 1. Provision the host (idempotent; Debian/Ubuntu only)
sudo ./bootstrap-server.sh

# 2. Provide credentials through the environment (never commit these)
export FREELLMAPI_API_KEY='<pasted-freellmapi-key>'
export GITHUB_PERSONAL_ACCESS_TOKEN='<pasted-fine-grained-read-only-pat>'
# ...or run `gh auth login` first and omit the token export; deploy.sh
# then falls back to `gh auth token`. Prefer a separate read-only PAT
# (see Security notes) over your operator `gh` token.

# 3. Render config, install units and helpers, start the service
./deploy.sh

# 4. Create a first isolated project workspace (launches OpenCode there)
./scripts/new-lab-project demo
# Create without launching instead:
./scripts/new-lab-project demo --no-launch

# 5. Optional LAN front door (only if a browser on another machine is needed)
sudo install -m 644 caddy/opencode-lan.caddy.example /etc/caddy/sites-enabled/opencode-lan
sudo systemctl reload caddy
```

After step 3 the web UI is available on the host at `http://127.0.0.1:4096`. Step 5 is optional: it only works after the Caddy basic-auth values and the local CA trust described in [Optional LAN front door](#optional-lan-front-door) are in place.

> Credential hygiene: never copy a credential into this repository, a unit file, or a shell script. Rotate any credential that was ever stored in plaintext and treat it as compromised.

## Why loopback-only

- **The agent is the risk surface.** The shipped permission block is `permission."*": "allow"` with `bash`, `edit`, `external_directory`, and `doom_loop` allowed. Anything that can reach the OpenCode port can drive an agent with the service user's shell and file access, so the port binds `127.0.0.1` only.
- **The model gateway is loopback too.** One local OpenAI-compatible endpoint on `127.0.0.1:3001` fronts the model catalog, so upstream credentials and rate-limit handling stay behind a single local address that is never exposed to the LAN.
- **The operator works on the host.** A terminal or a local browser is the default and supported shape; there is no remote control plane.
- **If a browser on another machine is genuinely needed**, use the optional Caddy front door: it terminates TLS with a local CA, requires basic auth, and reverse-proxies to `127.0.0.1:4096`. An SSH tunnel is the other supported option. Never bind 4096 to `0.0.0.0` or a LAN address.

## How it works

```
Operator (host terminal or local browser)
  |  optional: LAN browser -> Caddy :443 (tls internal + basic auth)
  v
OpenCode serve  127.0.0.1:4096   (loopback only, never exposed)
  |
  +--> orchestrator (FlowDeck plugin, default agent)
  |      +--> agents: 13 JSON entries + 17 markdown files
  |      |      +--> FreeLLMAPI  127.0.0.1:3001/v1   (free-tier models)
  |      +--> 12 MCP entries (8 enabled, 4 disabled)
  |
  +--> opencode.env (mode 600) loaded via EnvironmentFile=

systemd timer 03:00 --> opencode-backup --> encrypted daily snapshot
```

The only optional network-facing piece is Caddy. OpenCode binds loopback port 4096 and FreeLLMAPI binds loopback port 3001. The gateway is the single model endpoint: there is no local model fallback, so a gateway outage stops model work (and must never be "fixed" by switching to a paid model).

## Roles

| Role | Defined in | Model | Responsibility |
|---|---|---|---|
| `advisor` | JSON map and `config/agents/advisor.md` | `opencode/subq-savant-1.4-free` | Read-only spec and prompt advisor: clarifies requirements, splits work into small milestones saved to disk, drafts copy-pasteable prompts. Deny-all permission except `read`, `glob`, `grep`, `list`, `memory`; no `task`, `write`, `edit`, or `bash`. |
| `orchestrator` | FlowDeck plugin | session model | The template's `default_agent`. Routes work through `fd-task -> fd-review -> fd-execute -> fd-verify -> fd-done` and collects subagent results. It does not write project source itself. |
| `build` | JSON map | `freellmapi/deepseek-v4.1-flash` | Primary execution mode: full-stack implementation and build work. |
| `plan` | JSON map | `freellmapi/llama-3.3-70b-instruct` | Primary planning mode: specifications, decomposition, and design reasoning. |
| 16 specialists | `config/agents/` | see [Agent markdown files](#agent-markdown-files-17) | Curated subagent pool the orchestrator routes to by task shape. |

## Four mandatory human gates

The AI drafts, structures, and compiles code; it makes no commercial, licensing, or delivery decisions. These four are reserved to the operator:

| # | Gate | The operator does | The AI must |
|---|---|---|---|
| 1 | **Offline release sign-off** | Tests and approves the exported offline build under `dist/` before any customer delivery. | Stop at a ready-to-test export and summarize its state. Never claim a build is approved, released, or delivered. |
| 2 | **License key issuance** | Issues each customer key manually through the Universal Keygen (`http://127.0.0.1:8095` or the `vexel-keygen` CLI at `<KEYGEN_HOME>`). | Never create, sign, guess, or embed license keys. It may only verify a key against the operator's public pem. |
| 3 | **Pricing, warranty and customizations** | Sets the price, warranty terms, and custom scope directly with the client. | Never quote a price, promise warranty, or commit to custom scope. |
| 4 | **Field delivery and replacement** | Handles physical installation, media, hardware replacement, and on-site support. | Never claim a delivery, installation, or replacement happened. |

These gates are structurally outside the agent's reach: this repository ships no license generator, no signing capability, no pricing data, and no delivery tooling. The keygen lives on the operator host at `<KEYGEN_HOME>`, and only its public verification pem is referenced by the blueprint. When a task reaches a gate, the correct behavior is to stop and hand the operator a clear summary of what is ready for a decision.

## Project setup wizard (7 dimensions + Phase 2)

For a new build idea, the orchestrator runs a mandatory setup wizard before any application code is written. It applies when the project has no wizard config yet - in this blueprint, `@WORKSPACE_ROOT@/projects/<slug>/project-wizard.json`.

**Phase 1 - initialize and ask.** Create the workspace with `new-lab-project <slug>`, inspect the installed host SDKs (`go`, `rustc`, `dotnet`, `node`, `python3`, `adb`), and present a menu with a clearly marked **Recommended** option for each of the seven numbered dimensions:

1. **Target Platforms** - Web App, Desktop App, Android App (wireless `adb`), or **All Platforms (Recommended: unified API + Web + Desktop + Android)**.
2. **Backend Language & DB** - **Go (`net/http`/`chi`) + SQLite WAL (Recommended: one fast native binary)**, Python FastAPI + SQLite/PostgreSQL, TypeScript/Node + SQLite WAL, or C# `.NET 9` Minimal API + SQLite.
3. **Frontend Language & UI** - **pure HTML5 + CSS3 + vanilla JS/TS (Recommended: zero-framework static)**, Vite + React + TypeScript + Tailwind, or native platform UI (C# WPF / Rust Slint desktop, Kotlin Jetpack Compose Android).
4. **Dynamic Multi-Device UI & Custom Branding** (one umbrella dimension) - app name, brand name (default **Vexel Soft**), primary color, logo mode (SVG generated for the idea or an uploaded file), welcome/first-launch page, and an adaptive layout for desktop wide-screen, web browser, and phone portrait with an Arabic RTL / French / English toggle.
5. **Deployment & Hosting Mode** - **offline-first + local LAN Wi-Fi sync (Recommended)**, self-hosted server (Docker/systemd behind Caddy), cloud-hosted SaaS, or hybrid (offline SQLite + `sync_outbox` background sync).
6. **Licensing Model** - Free (unlicensed, first-launch admin setup only) or **Paid/Trial (Recommended: Ed25519 offline license gate)** with trial days/quotas and clock-tamper protection.
7. **Build & Export Targets** - Linux binary, Windows `.exe`, Android `.apk` (wireless `adb`), and a clean offline handover archive under `dist/`.

**Phase 2 - save and build.** Only after the operator answers: save `project-wizard.json` and `justfile`, generate the SVG logo, welcome page, and adaptive multi-device UI shell, then build the backend and clients in 3-4 file waves and stop at **Human Gate #1 (Offline Release Sign-Off)**.

## License keygen and the Ed25519 offline gate

Licensing is operator work performed on the host through a loopback-only keygen. The keygen is installed at `<KEYGEN_HOME>` and is reached at `http://127.0.0.1:8095` or through its `vexel-keygen` CLI. It is not part of this repository and is never exposed beyond the host.

- **Operator issues keys (Gate #2).** The operator chooses the product and validity (trial days or quota), and the keygen signs the license.
- **Offline verification is public-key only.** A licensed product verifies the Ed25519 signature against the operator's public pem at `@WORKSPACE_ROOT@/.vexel-secrets/vexel-public.pem`. No network call and no secret on the client are needed.
- **Trial and tamper controls.** The Paid/Trial option can carry trial days or quotas, and the product checks for clock tampering before trusting an expiry date.
- **Agent boundary.** The AI never creates, signs, guesses, or embeds a license key and never performs the keygen's signing operations; the public pem is the only key artifact it can reference.

## $0 token and build discipline

- **Free-tier only.** Route only to the approved models in [Models](#models). Never switch to a paid model, never enable billing, and never "just try" a paid provider to get past a failure.
- **Stop on 429.** On any HTTP 429 or provider error, stop immediately and report to the operator. Do not retry in a loop and do not rotate models to dodge a rate limit.
- **Small steps, saved to disk.** Change at most 3-4 files per step and save each step to disk before starting the next. Recoverable progress beats one long unattended run.
- **Native-first.** Prefer lightweight native stacks (Go + SQLite WAL, vanilla HTML/CSS/JS, Kotlin Android, C# WPF or Rust desktop): fewer moving parts, smaller exports, and no framework tax on an offline host.
- **Clean release exports.** Never deliver from a dirty development tree. Export a clean offline package with zero development secrets, no `.env` files, and no rendered host configuration.

## Models

`config/opencode.template.json` configures a single provider - the FreeLLMAPI gateway on loopback - and routes only within the approved free-tier set:

| Model | Where it is used |
|---|---|
| `opencode/subq-savant-1.4-free` | Top-level `model`; the hidden `title` agent via `agents.title.model`; `advisor`, `qa`, `devops-sre`, `docs`, `build-resolver`, `data`, `infra`; 8 specialists |
| `freellmapi/deepseek-v4.1-flash` | `small_model`; `build`, `backend`, `frontend`; 5 specialists |
| `freellmapi/llama-3.3-70b-instruct` | `plan`, `architect`, `security`; 3 specialists |

The gateway catalog may list many more model IDs. The catalog is not an approval list: only the three models above may be routed to, and no configuration in this repository points at a paid provider. Temperatures span 0.05-0.3: 0.05 for precision work (`security`, `qa`, `build-resolver`), 0.1-0.2 for execution and operations, and 0.25-0.3 for advice, planning, and writing.

## Agents

### JSON agent map (13 entries)

`config/opencode.template.json` defines 13 agents in its `agent` map, plus the hidden built-in `title` agent overridden through the plural `agents.title` key:

| Agent | Mode | Model | Temp |
|---|---|---|---|
| `advisor` | primary | `opencode/subq-savant-1.4-free` | 0.25 |
| `build` | primary | `freellmapi/deepseek-v4.1-flash` | 0.1 |
| `plan` | primary | `freellmapi/llama-3.3-70b-instruct` | 0.3 |
| `architect` | subagent | `freellmapi/llama-3.3-70b-instruct` | 0.1 |
| `backend` | subagent | `freellmapi/deepseek-v4.1-flash` | 0.1 |
| `frontend` | subagent | `freellmapi/deepseek-v4.1-flash` | 0.15 |
| `security` | subagent | `freellmapi/llama-3.3-70b-instruct` | 0.05 |
| `qa` | subagent | `opencode/subq-savant-1.4-free` | 0.05 |
| `devops-sre` | subagent | `opencode/subq-savant-1.4-free` | 0.2 |
| `docs` | subagent | `opencode/subq-savant-1.4-free` | 0.3 |
| `build-resolver` | subagent | `opencode/subq-savant-1.4-free` | 0.05 |
| `data` | subagent | `opencode/subq-savant-1.4-free` | 0.1 |
| `infra` | subagent | `opencode/subq-savant-1.4-free` | 0.1 |

### Agent markdown files (17)

`config/agents/` ships 17 agent markdown files: `advisor.md` plus 16 curated specialists. The specialists are markdown-only (they are not in the JSON map):

| Specialist | Model |
|---|---|
| `ai-engineer` | `freellmapi/deepseek-v4.1-flash` |
| `api-documenter` | `opencode/subq-savant-1.4-free` |
| `backend-architect` | `freellmapi/deepseek-v4.1-flash` |
| `cloud-architect` | `opencode/subq-savant-1.4-free` |
| `code-reviewer` | `freellmapi/llama-3.3-70b-instruct` |
| `database-architect` | `opencode/subq-savant-1.4-free` |
| `database-optimizer` | `opencode/subq-savant-1.4-free` |
| `debugger` | `freellmapi/deepseek-v4.1-flash` |
| `devops-troubleshooter` | `opencode/subq-savant-1.4-free` |
| `frontend-developer` | `freellmapi/deepseek-v4.1-flash` |
| `kubernetes-architect` | `opencode/subq-savant-1.4-free` |
| `penetration-tester` | `freellmapi/llama-3.3-70b-instruct` |
| `performance-engineer` | `opencode/subq-savant-1.4-free` |
| `prompt-engineer` | `opencode/subq-savant-1.4-free` |
| `security-auditor` | `freellmapi/llama-3.3-70b-instruct` |
| `test-automator` | `freellmapi/deepseek-v4.1-flash` |

`orchestrator` is provided by the FlowDeck plugin and is the template's `default_agent`; it is not one of the 13 JSON entries and not one of the 17 markdown files.

### Pipeline and routing

- **Orchestrator = router, not worker.** It analyzes the request, drives the pipeline stages, routes to specialists, and collects results. It never writes project source files directly; it may write planning artifacts under `~/.fd-plan/`. Every source, config, and test change is delegated.
- **Pipeline only.** Work flows through `fd-task -> fd-review -> fd-execute -> fd-verify -> fd-done`. Stages are not skipped; a trivial single-file change may skip review and verify with the reason recorded in `STATE.md`.
- **Atomic waves.** Keep each subagent wave to 3-4 files and never assign two subagents to the same file in one wave.
- **Category routing.** Agents are grouped as `cognition`, `execution`, `verification`, `governance`, and `specialist`; the orchestrator may route to a category instead of a named agent.
- **Constitution.** `config/AGENTS.md` is the operating constitution, kept as a sanitized copy with two portable placeholders (`@WORKSPACE_ROOT@` for the operator home and `<KEYGEN_HOME>` for the keygen install); `deploy.sh` renders them when installing the file into `OPENCODE_HOME`. It defines role separation, the four human gates, the $0 discipline, the seven-dimension project setup wizard, the loopback keygen and Ed25519 offline license gate, and the engineering defaults for offline/LAN products.

## MCP servers

The template defines exactly 12 MCP ids: 8 enabled and 4 disabled. Ten are local servers and two are remote third-party services. Local servers are pinned exactly - `npx`/`uvx` package versions, or a Docker image digest for `github_mcp`.

| ID | Transport | Command (short) | Enabled | Secret / notes |
|---|---|---|---|---|
| `playwright` | local | `npx -y @playwright/mcp@0.0.88 --headless --isolated` | yes | none; pinned exact |
| `sqlite` | local | `npx -y mcp-server-sqlite-npx@0.8.0 @WORKSPACE_ROOT@/dev.db` | yes | none; workspace-scoped |
| `github_mcp` | local | `docker run -i --rm -e GITHUB_PERSONAL_ACCESS_TOKEN ghcr.io/github/github-mcp-server@sha256:7eae7f2c66ead4304e5695676cdcb17469fbf3eaa557c1fcb664adb934af7bf6` | yes | `GITHUB_PERSONAL_ACCESS_TOKEN` via `-e` (inherited from the MCP child environment, never in argv) |
| `fetch` | local | `uvx mcp-server-fetch==2026.12.18` | **no** | none; network fetch surface |
| `filesystem` | local | `npx -y @modelcontextprotocol/server-filesystem@2.5.0 @WORKSPACE_ROOT@` | yes | none; workspace-scoped |
| `time` | local | `uvx mcp-server-time==2026.12.18` | yes | none; pinned exact |
| `memory` | local | `npx -y @modelcontextprotocol/server-memory@2.2.4` | yes | none; pinned exact |
| `magic` | local | `npx -y @magicuidesign/mcp@2.1.2` | **no** | none; runtime-disabled by the unit |
| `sequentialThinking` | local | `npx -y @modelcontextprotocol/server-sequential-thinking@2.2.2` | yes | none; pinned exact |
| `context7` | local | `npx -y @upstash/context7-mcp@4.9.15` | yes | none; pinned exact |
| `grep_app` | remote | `https://mcp.grep.app` | **no** | none; third-party, runtime-disabled |
| `websearch` | remote | `https://mcp.exa.ai/mcp` | **no** | none; third-party, runtime-disabled |

### Disabled by default

- `fetch` - general-purpose URL fetching. On a loopback build factory it adds an outbound network path and pulls arbitrary remote text into a shell-capable agent for no routine benefit. Enable it deliberately only when a task needs it.
- `magic` - third-party UI component generator. It is not needed for backend, infrastructure, or offline/LAN work, and it is one more third-party npm surface.
- `grep_app` - remote third-party code search. Returned text is untrusted input to an agent that can run shell commands and edit files: an indirect prompt-injection path.
- `websearch` - remote third-party web search with the same trust problem.

`systemd/opencode-web.service` exports `FLOWDECK_DISABLE_MCP=websearch,grep_app,magic`, so those three stay disabled at runtime even if a future template edit enables them. `fetch` has no runtime override; leave its `enabled` flag false unless you have decided to accept the surface.

Other MCP notes:

- `@WORKSPACE_ROOT@` in the sqlite and filesystem commands is the MCP workspace root, rendered at deploy time from `WORKSPACE_ROOT` (default `$HOME/projects`). sqlite uses `@WORKSPACE_ROOT@/dev.db` and the filesystem server is scoped to that same root. In `config/AGENTS.md` the same token means the operator home instead - see [Template placeholders](#template-placeholders).
- `github_mcp` is the official `github/github-mcp-server` image pinned by digest; `tokenOptimizer` is no longer shipped in the blueprint. A host that still has the old rendered config may show `tokenOptimizer` as a literal entry in the live `opencode.json` until the next `./deploy.sh` re-renders it from the template - it is not injected by a plugin (the live plugins are only FlowDeck and `opencode-mem`).
- Pins live inside `config/opencode.template.json`. Dependabot does not propose updates for `npx`/`uvx` versions or the Docker digest embedded in JSON, so refresh pins manually: edit the template, re-run `./deploy.sh`, and confirm every MCP server reconnects.
- If you enable `grep_app` or `websearch`, treat them as remote-untrusted: their text enters an agent with shell and edit permissions. Remove the id from `FLOWDECK_DISABLE_MCP` and flip `enabled` only if that trade-off is acceptable on your host.

Docker prerequisites for `github_mcp`:

- The OpenCode service user needs Docker socket access (root-equivalent) or the service must run as root. Socket access is effectively host control - keep it on the isolated lab host.
- Pre-pull or load the digest-pinned image (`docker pull ghcr.io/github/github-mcp-server@sha256:7eae7f2c66ead4304e5695676cdcb17469fbf3eaa557c1fcb664adb934af7bf6`) so offline starts work; a host with no network and no local image cannot start the container.
- `GITHUB_PERSONAL_ACCESS_TOKEN` must be present in the runtime environment for `-e GITHUB_PERSONAL_ACCESS_TOKEN` to resolve. The value is inherited from the MCP child's environment, never placed in argv (where any local user could read it from the process list).
- Verify MCP state with `opencode mcp` (list/status) rather than assuming a config reload restarts containers: the container is a child process with its own lifecycle.

## Install details

### Bootstrap

`bootstrap-server.sh` is idempotent and checks every component before installing it. `--check` (alias `--dry-run`) prints planned actions plus a read-only firewall and listener report and mutates nothing; it never opens ports automatically.

With no flag, under `sudo`, it installs only what is missing: base tools (`ca-certificates`, `curl`, `gnupg`, `git`, `iproute2`), Node.js 22 LTS from the NodeSource apt repository, pnpm via corepack, global TypeScript and tsx, Python 3 with venv/pip, `uv`/`uvx` from the astral installer into `~/.local/bin`, Go, sqlite3, PostgreSQL, Redis, Docker with Compose (the v2 plugin package when available), Caddy, Avahi (mDNS for `opencode.local`), `gh`, Playwright Chromium with its OS dependencies, and - only when no `opencode` binary is already present - OpenCode CLI pinned to `@opencode/cli@2.6.6`. An existing `opencode` is reported, not replaced. The script handles no secrets. It does not install FreeLLMAPI, a model runtime, or a firewall, and it does not create a dedicated service user.

### Deploy

`deploy.sh` renders and installs the lab idempotently; a second run with unchanged inputs reports the config and env file as unchanged (compared by hash, never printed). Behavior:

- Secrets: `FREELLMAPI_API_KEY` is required (environment, or a hidden interactive prompt on a TTY). `GITHUB_PERSONAL_ACCESS_TOKEN` comes from the environment, else `gh auth token`, else a hidden prompt. Values are validated before use: non-empty, not a placeholder, and restricted to `A-Za-z0-9._~+/=:@-` (no whitespace, quotes, backslash, `$`, backtick, or control characters). Invalid values fail closed without echoing the value.
- Rendering: `config/opencode.template.json` is rendered with python3 (JSON load, string walk replacing `@WORKSPACE_ROOT@`, JSON dump) into a mode-0600 `opencode.json` under `OPENCODE_HOME` (default `$HOME/.config/opencode`). Rendering fails if any `@PLACEHOLDER@` remains or if the rendered text matches a credential shape. Absolute paths used for install roots are validated (no relative paths, `..`, spaces, `%`, or shell/sed metacharacters).
- Previous config: a differing existing `opencode.json` is first saved beside the target as `opencode.json.bak.<timestamp>.secret` with mode 600. That backup contains secrets: verify the new install, then delete the `.bak.<timestamp>.secret` file.
- Secret env file: both tokens are written to `opencode.env` in `OPENCODE_HOME` with mode 600 (`umask 077`). The rendered web unit loads it with an absolute `EnvironmentFile=` path; no secret is ever written into a unit file.
- Assets and helpers: `config/AGENTS.md` is rendered (placeholders substituted, mode 644, atomic install), the agent markdown files in `config/agents` and the tree under `config/skills` are copied into `OPENCODE_HOME`. Existing `memory/`, `dcp.jsonc`, and `opencode-mem.jsonc` are never touched. `scripts/new-lab-project` and `scripts/opencode-backup` are installed mode 755 into `$PREFIX/bin` (default `/usr/local/bin`).
- Units: `systemd/opencode-web.service`, `systemd/opencode-backup.service`, and `systemd/opencode-backup.timer` are rendered (all placeholders substituted, no placeholder may remain) and installed mode 644 into `SYSTEMD_DIR` (default `/etc/systemd/system`). Unless `SKIP_SYSTEMD=1`, deploy runs `daemon-reload`, enables `opencode-web.service` and `opencode-backup.timer`, and restarts the web service. It does not use internal `sudo`, so run it as the intended `SERVICE_USER` (or install with `SKIP_SYSTEMD=1` and activate manually). `SERVICE_USER` defaults to the invoking user; when it differs, deploy `chown`s `opencode.json` and `opencode.env` to that user (mode 600) and makes `OPENCODE_HOME` traversable (mode 711).
- Plugins are installed best-effort (two plugins: `@dv.nghiem/flowdeck` and `opencode-mem`, via the CLI with an npm fallback); a failure warns and continues, which matters for the plugin-provided `orchestrator`.
- Auto-approval probe: deploy captures `opencode serve --help` output and includes `--auto` in the rendered unit only if the binary advertises it on a help line. On the verified v2.6.6 binary it does not, so the unit omits the flag and zero-prompt behavior comes from `permission."*": "allow"` (see Troubleshooting).
- Test modes: `DRY_RUN=1` (or `--dry-run`) renders to a temp directory, prints the plan including the probe result, and writes nothing to any target. `TEST_ROOT=<dir>` redirects every output root under `<dir>` and implies `SKIP_SYSTEMD=1` (plugins skipped unless `PLUGIN_INSTALL=1`), so the full install path can be exercised with zero host effects.
- The final summary prints only masked status and short SHA-256 prefixes. Never run deploy with shell tracing enabled; traced expansions would leak secret variables to stderr.

Key environment inputs: `OPENCODE_HOME`, `WORKSPACE_ROOT`, `OPERATOR_HOME`, `KEYGEN_HOME`, `PREFIX`, `SYSTEMD_DIR`, `SERVICE_USER`, `SERVICE_WORKDIR`, `SERVICE_PORT` (4096), `SERVICE_HOSTNAME` (127.0.0.1), `OPENCODE_BIN`, `BACKUP_DIR`, `SKIP_SYSTEMD`, `DRY_RUN`, `TEST_ROOT`, `PLUGIN_INSTALL`. `OPERATOR_HOME` defaults to `$HOME` and `KEYGEN_HOME` to the operator host's keygen install directory; both feed the `config/AGENTS.md` render only. Read the header of `deploy.sh` for the full contract.

### Template placeholders

Two portable placeholders stand in for operator-host paths; neither ever expands to a committed literal. `@WORKSPACE_ROOT@` has a different meaning per file because two render paths consume it:

- In `config/opencode.template.json` (MCP arguments), `@WORKSPACE_ROOT@` is the MCP workspace root and renders from `WORKSPACE_ROOT` (default `$HOME/projects`). `sqlite` uses `@WORKSPACE_ROOT@/dev.db` and `filesystem` is scoped to the same root.
- In `config/AGENTS.md` (the wizard and licensing paths, such as `@WORKSPACE_ROOT@/projects/<slug>/...` and `@WORKSPACE_ROOT@/.vexel-secrets/...`), the same placeholder denotes the **operator home** and renders from `OPERATOR_HOME` (default `$HOME`), because `projects/` and `.vexel-secrets/` are home-relative.
- `<KEYGEN_HOME>` - the keygen install directory on the operator host (loopback keygen at `http://127.0.0.1:8095` or the `vexel-keygen` CLI). It appears only in `config/AGENTS.md` and renders from `KEYGEN_HOME` (default: the keygen install directory on the operator host); it is never a repository path or a template-JSON value.

`deploy.sh` renders both files at install time and fails closed if any placeholder remains. The public license-verification pem is referenced in the constitution as `@WORKSPACE_ROOT@/.vexel-secrets/vexel-public.pem`, which resolves to `$OPERATOR_HOME/.vexel-secrets/vexel-public.pem`.

### New project workspaces

```
./scripts/new-lab-project demo
./scripts/new-lab-project demo --no-launch
```

`new-lab-project` creates `<name>` under `PROJECTS_ROOT` (default `$HOME/projects`; set `PROJECTS_ROOT` to match a custom `WORKSPACE_ROOT`), validates the name as `^[a-z0-9][a-z0-9-]{0,39}$`, validates `PROJECTS_ROOT` (absolute, not `/`, no `..` or control characters, never inside `/etc`, `/usr`, `/bin`, or `$HOME/.config`), refuses an existing target, runs `git init -b main`, and seeds a project `.gitignore` plus an empty `.opencode/` directory. Without `--no-launch` it execs OpenCode in the new directory, adding the global `--auto` flag only if `opencode --help` advertises it (probed capture-first); otherwise it launches plain `opencode` with a warning, and zero-prompt behavior still comes from the permission config. On a new build idea, the orchestrator then runs the [project setup wizard](#project-setup-wizard-7-dimensions--phase-2) in that workspace and saves `project-wizard.json` plus `justfile` before writing application code. Project isolation is organizational (one git repository per project, secrets excluded by the seeded `.gitignore`); it is not an OS sandbox.

### Optional LAN front door

Loopback is the default and supported deployment. The shipped example is `caddy/opencode-lan.caddy.example`, for the case where a browser on another machine must reach the UI. Topology: Avahi publishes `opencode.local` via mDNS, Caddy serves the HTTPS site with `tls internal` (Caddy local CA), and `:80` is redirect-only to HTTPS. No auth and no proxying happen on plain HTTP. Basic auth is shown only on the HTTPS site, using environment placeholders only:

- Directive spelling: the example uses `basicauth`, the spelling on Caddy 2.6.2 (what `bootstrap-server.sh` installs from apt). Newer Caddy (>= 2.8) renamed the directive to `basic_auth`; use the spelling your Caddy version accepts. Either way, only the placeholders `{$OPENCODE_BASIC_AUTH_USER}` and `{$OPENCODE_BASIC_AUTH_HASH}` appear in the file - never a literal username or hash.
- Generate the hash interactively with `caddy hash-password`, then store the user and hash in a mode-0600 environment file referenced by the Caddy service environment (for example a systemd drop-in `EnvironmentFile=`) - never in git.
- Install the site and reload:

```bash
sudo install -m 644 caddy/opencode-lan.caddy.example /etc/caddy/sites-enabled/opencode-lan
sudo systemctl reload caddy
```

(If your `Caddyfile` does not import `sites-enabled`, import the file or fold the site block into your main config instead.)

Firewall: `bootstrap-server.sh --check` reports firewall and listener state but never changes it. Apply a LAN-only policy yourself, replacing `<LAN-CIDR>` with your network:

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from <LAN-CIDR> to any port 22 proto tcp
sudo ufw allow from <LAN-CIDR> to any port 80 proto tcp
sudo ufw allow from <LAN-CIDR> to any port 443 proto tcp
sudo ufw enable
```

Audit listeners with `sudo ss -ltnp`. OpenCode (4096) and FreeLLMAPI (3001) must appear on `127.0.0.1` only. mDNS advertises the hostname to the whole LAN segment, so treat `opencode.local` as a published LAN name, not a secret.

Windows clients: on the same LAN, open `https://opencode.local` in the Windows host browser (Windows 10+ resolves `.local` names via mDNS natively). Because the certificate comes from Caddy's local CA (`tls internal`), import and trust the Caddy local root CA on that machine (Trusted Root Certification Authorities) or the browser warns. Under WSL, use the Windows host browser for the UI and keep WSL for terminal work (SSH, `gh`, scripts); do not browse to a WSL address and bypass the Caddy TLS/auth path.

## Permissions

The shipped template grants full autonomy:

```jsonc
"permission": {
  "*": "allow",
  "bash": "allow",
  "edit": "allow",
  "external_directory": "allow",
  "doom_loop": "allow"
}
```

Consequences:

- The agent can run shell commands, edit files, and write outside the project workspace (including system directories the service user can write), and the `*.env` read prompt is disabled, so it can read `opencode.env` and any `.env` file without confirmation.
- The `advisor` is the exception: its own permission map is `"*": "deny"` with only `read`, `glob`, `grep`, `list`, and `memory` allowed, and `task`, `write`, `edit`, `bash` set to false.
- The primary boundary is the service user, the loopback bind, and host isolation - not the permission block.

Optional least-privilege tightening (NOT the shipped default): to re-deny secret paths while keeping everything else autonomous, declare the deny rules AFTER `"*"` in the rendered config, because rule evaluation is last-match-wins. Verify the merged result with `opencode debug agents` before relying on it:

```jsonc
"permission": {
  "*": "allow",
  "bash": "allow",
  "edit": "allow",
  "external_directory": "allow",
  "doom_loop": "allow",
  "read": {
    "**/.env": "deny",
    "**/*.env": "deny",
    "**/*.env.*": "deny",
    "**/service.json": "deny",
    "**/opencode.env": "deny",
    "**/.ssh/**": "deny"
  }
}
```

## Backup and disaster recovery

Daily encrypted backups run from `systemd/opencode-backup.timer` at 03:00 (`OnCalendar=*-*-* 03:00:00`, `Persistent=true`), which triggers `systemd/opencode-backup.service` running `opencode-backup backup`. The helper is installed by deploy as `opencode-backup` on `PATH` (`$PREFIX/bin/opencode-backup`); its defaults are `BACKUP_DIR` `$HOME/.local/share/opencode-backups` and key file `$HOME/.config/opencode-backup/backup.key`.

Key rules:

- The backup key is generated on first use (`openssl rand -hex 32`), mode 600 in a mode-700 directory. The script refuses a symlinked key, an empty key, a group/other-readable key, and any key path inside the archived OpenCode directories.
- The key is never synced and must never be committed. It must not live inside an archive. Key loss = data loss: losing the backup key makes every `.enc` archive unrecoverable, so store a copy of the key somewhere separate from the archives and from this host's disk.
- Keep the key and the archives apart long-term; whoever holds both holds the plaintext config, including `opencode.env` and any `service.json` present at backup time.

Usage:

```bash
opencode-backup backup
opencode-backup list
opencode-backup verify opencode-lab-20261222-030000.tar.gz.enc
opencode-backup restore opencode-lab-20261222-030000.tar.gz.enc --force
opencode-backup restore <legacy-archive>.enc --allow-legacy-archive
```

An archive argument may be a path or a basename looked up in `BACKUP_DIR`. `restore` refuses to overwrite a non-empty target unless `--force` is given, and checks that before writing anything.

Archive format (new archives): AES-256-CBC via `openssl enc -pbkdf2 -salt` with 600000 iterations, producing three mode-600 files per backup:

- `<archive>.enc` - the ciphertext (`opencode-lab-<timestamp>.tar.gz.enc`)
- `<archive>.hmac` - HMAC-SHA256 sidecar. CBC alone is unauthenticated, so the MAC key is derived from the backup key with the domain string `ocbk-mac-v1`; `verify` recomputes the MAC and `restore` refuses a tampered archive without extracting anything.
- `<archive>.meta` - format `ocbk1` with `cipher=aes-256-cbc`, `kdf=pbkdf2`, `iter=600000`, `mac=hmac-sha256`. The iteration count is read from `.meta` (it is not stored in the `Salted__` header), never assumed.

Legacy archives (no `.hmac`, written with the old default 10000 iterations) cannot be verified: `verify` refuses them, and `restore` accepts them only with the explicit `--allow-legacy-archive` flag plus a warning. Even for current archives, restore decrypts to a staging area, rejects absolute paths, `..` traversal, special files, and escaping link targets, and extracts without preserving ownership or setuid-style permissions before copying into place.

Contents: each backup archives `$HOME/.config/opencode` (rendered `opencode.json`, mode-600 `opencode.env`, `service.json` when present, agents, skills, and other host config state), excluding `node_modules`, `*.db-wal`, and `*.log`. Session data is included only when `BACKUP_INCLUDE_DATA=1` adds `$HOME/.local/share/opencode`, which can contain full session transcripts that may include secrets the agent read; treat such archives accordingly. Local retention defaults to 14 days (`BACKUP_RETENTION_DAYS`) and prunes the `.enc`, `.hmac`, and `.meta` files together.

Optional private sync: set `BACKUP_SYNC_REPO=owner/repo` for deploy. The backup unit is rendered with `BACKUP_DIR`, `BACKUP_KEY_FILE`, and `BACKUP_SYNC_REPO` in its environment (an empty `BACKUP_SYNC_REPO` disables sync); on an existing host you can still override them with a systemd drop-in. Every run first checks via `gh` that the repository is private and aborts otherwise. Sync is snapshot-based: each run builds a fresh single-commit repository on branch `backup` containing only the newest archive trio and force-pushes it, so remote history does not accumulate pruned snapshots. The token is obtained only through the `gh` credential helper and never appears in a URL, git config, or process argument. Warning: force-push only un-references the old snapshot; the hosting provider may retain unreachable objects under its own retention/GC policy, so a force-push is not a guaranteed cryptographic erasure. The backup key is never synced.

Future direction: `age` (X25519, AEAD) is the recommended format for new installs. The `openssl` CBC path plus HMAC sidecars exists so archives written by earlier versions of this tool remain restorable here.

## Security notes

Checkable invariants:

- (a) `permission."*": "allow"` grants full autonomy and disables OpenCode's built-in `*.env` read prompt: the agent can read `opencode.env`, `service.json`, and any `.env` file on the host without confirmation. Run this lab only on an isolated host. `external_directory: allow` (with `edit: allow`) also means the agent can write outside the project workspace, including system directories whenever the service user can write them.
- (b) Rotate any credential that was ever stored in plaintext (in a live config or a unit file) and treat it as compromised. Never copy a live credential into this repository, a unit file, or a shell script.
- (c) 4096 must never be exposed publicly: port 4096 stays bound to `127.0.0.1`. Never expose it on a LAN or public interface; use the Caddy front door or an SSH tunnel instead.
- (d) The shipped `systemd/opencode-web.service` does NOT inline `FREELLMAPI_API_KEY`: the rendered unit loads the mode-600 `opencode.env` through an absolute `EnvironmentFile=` and contains no secret value.

Additional rules:

- `SERVICE_USER` warning: deploy defaults `SERVICE_USER` to the invoking user, so running deploy under `sudo`/`root` runs the fully autonomous agent as root - the agent then owns the host. Prefer a dedicated, unprivileged service user (create it yourself; bootstrap does not create one), set `SERVICE_USER` before deploying, and make sure that user can traverse `OPENCODE_HOME` and write the intended workspace.
- Environment inheritance: every MCP child process and every agent shell call inherits the service environment, including both tokens in `opencode.env`. Use a separate, fine-grained, read-only GitHub PAT (read-only contents access) for `github_mcp`, exported before deploy so deploy stores that token, and keep your operator `gh` token out of `opencode.env` entirely.
- Remote MCPs (`grep_app`, `websearch`) are shipped disabled. If you enable them, their text enters a shell-allowed agent - an indirect prompt-injection to execution path. Accept that risk deliberately.
- `github_mcp` runs the official `github/github-mcp-server` image pinned by digest, as a Docker container. Docker socket access is root-equivalent: the service user (or root) that can reach the socket can control the host. The GitHub token reaches the container only through `-e` inheritance from the service environment, never argv. See the MCP table.
- Never commit `opencode.env`, `service.json`, `*.bak.*.secret` files, backup keys, archives (`.enc`/`.hmac`/`.meta`), databases, or Caddy auth env files. The shipped `.gitignore` excludes these patterns.
- The web unit ships baseline systemd hardening (NoNewPrivileges, PrivateTmp, kernel/control-group protections, syscall architecture restriction, and start-limit burst protection). Do not mistake it for a sandbox: with `permission."*": "allow"` the primary boundary is the service user, the loopback bind, and host isolation.
- `FLOWDECK_DISABLE_MCP=websearch,grep_app,magic` in the unit is a runtime floor, not a full MCP policy: the other enabled servers still run with the service user's privileges.

## Troubleshooting

- `Unrecognized flag: --auto in command opencode serve` (exact error: `ERROR Unrecognized flag: --auto in command opencode serve`): on OpenCode v2.6.6, `--auto` is a global/`run` flag, not a `serve` flag, so a unit passing it to `serve` crash-loops. Resolution: do not add `--auto` to the serve unit. Zero-prompt behavior comes from `permission."*": "allow"`. `deploy.sh` probes `opencode serve --help` (capture-first, anchored) and includes `--auto` only if a future binary advertises it; `new-lab-project` separately probes global `opencode --help` before launching a terminal session. If you hand-edited a rendered unit, remove the flag, `daemon-reload`, and restart - or simply re-run `./deploy.sh`.
- Start-limit / missing workspace: if the web service refuses to start, check `systemctl status opencode-web.service` and the journal. The unit caps restart bursts (5 per 60s) so a broken unit cannot flood logs, and its `WorkingDirectory` defaults to `WORKSPACE_ROOT` (`$HOME/projects`); create that directory (or run `./scripts/new-lab-project demo --no-launch`, which creates the parent) before starting the service.
- FreeLLMAPI unreachable: agents fail when `http://127.0.0.1:3001/v1` does not answer. This repo does not start the gateway; bring your FreeLLMAPI service up on loopback port 3001 first, then restart `opencode-web.service`. There is no local model fallback.
- HTTP 429 or provider error: this is the $0 stop condition. Do not retry in a loop and do not switch to a paid model. Wait for the free-tier limit to reset or adjust the gateway, then report to the operator.
- Old npm `fetch`/`time` 404s: the historical npm packages `@modelcontextprotocol/server-fetch` and `@modelcontextprotocol/server-time` return 404, so any config still using them fails to connect. The template uses `uvx` with the Python official packages `mcp-server-fetch==2026.12.18` and `mcp-server-time==2026.12.18`. If `uvx` is missing, run `bootstrap-server.sh`; it installs `uv` into the invoking user's `~/.local/bin`. The rendered web unit ships an explicit `Environment=PATH=` line (system directories, `/snap/bin`, and `~/.local/bin`), so MCP subprocesses resolve both `npx` and `uvx` without operator edits. If you run the service outside the shipped unit, keep both on the service user's `PATH` yourself.
- `default_agent` `orchestrator` unresolved: `orchestrator` is plugin-provided (FlowDeck), not one of the 13 agents in the JSON map and not an agent markdown file. If the plugin install failed (for example, offline), the default agent will not resolve although deploy only warns. Re-run `./deploy.sh` with network access (or set `PLUGIN_INSTALL=1`) and check with `opencode debug agents`.
- sqlite path: the sqlite MCP uses `@WORKSPACE_ROOT@/dev.db`, rendered to `$WORKSPACE_ROOT/dev.db` (default `$HOME/projects/dev.db`), and the filesystem MCP is scoped to the same root. To use a different workspace, set `WORKSPACE_ROOT` for `./deploy.sh` (and `PROJECTS_ROOT` for `new-lab-project`) and re-deploy; the rendered path then follows.
- An MCP server is configured but its tools are missing: check the `enabled` flag in `config/opencode.template.json` and the unit's `FLOWDECK_DISABLE_MCP`. `fetch`, `magic`, `grep_app`, and `websearch` are disabled by default; enabling one is a deliberate trust decision (see [MCP servers](#mcp-servers)).
- Template vs rendered config: `config/opencode.template.json` is the source of truth. The rendered `opencode.json` is disposable output - do not edit it in place; change the template and re-run `./deploy.sh`.
- `autoupdate` is `notify` in the template: OpenCode will not silently replace the service binary on start; upgrades are operator-driven. When you upgrade OpenCode, re-run `./deploy.sh` so the serve-flag probe and units match the new binary.
- Refreshing MCP pins: Dependabot is blind to `npx`/`uvx` pins and the Docker digest embedded in the template JSON. Update versions and the digest in `config/opencode.template.json` deliberately, re-run `./deploy.sh`, and watch each MCP reconnect. First runs also need network (or a warm `npx`/`uv` cache or a pre-loaded image) because pinned packages and images resolve at server start.
- `github_mcp` container fails to start: check that the service user can reach the Docker socket (`docker ps` as that user), that the digest-pinned image is already pulled or loadable, and that `GITHUB_PERSONAL_ACCESS_TOKEN` is set in the service environment. A config reload does not restart existing containers - check `opencode mcp` list/status and restart `opencode-web.service`.
- Backup verify/restore refusals: a MAC failure means the archive was tampered with or corrupted - restore refuses and writes nothing; do not bypass it for current-format archives. Legacy archives require `--allow-legacy-archive` (iteration count 10000) and print a warning. A group/other-readable or symlinked key file is refused: fix permissions to mode 600 (or generate a fresh key only if you accept losing archives encrypted with the old key). Key loss = data loss.
- Plain HTTP or certificate warnings in the browser: `:80` only redirects to HTTPS, so use `https://opencode.local`; a certificate warning means the Caddy local CA is not trusted on that client yet (see [Optional LAN front door](#optional-lan-front-door)). A 401 from the UI usually means the Caddy `basicauth`/`basic_auth` env values are missing or the wrong directive spelling for your Caddy version (2.6.2 uses `basicauth`).

## Repository layout

```
bootstrap-server.sh                       idempotent host provisioning
deploy.sh                                 render + install + service mgmt
caddy/opencode-lan.caddy.example           optional LAN reverse-proxy example
config/AGENTS.md                          operating constitution (deployed copy)
config/opencode.template.json             sanitized config template
config/agents/                            17 agent markdown files (advisor + 16 specialists)
config/skills/                            20 skill directories (99 files)
scripts/new-lab-project                   per-project workspace helper
scripts/opencode-backup                   encrypted backup helper
systemd/opencode-web.service              web UI service (template)
systemd/opencode-backup.service           backup oneshot (template)
systemd/opencode-backup.timer             daily 03:00 timer
tests/                                     test suites and QA report
README.md                                 this file
ARCHITECTURE.md                           design and threat model
LICENSE                                   MIT
.gitignore                                secret/backup exclusions
```

See `ARCHITECTURE.md` for the rendering pipeline, topology, trust boundaries, backup cryptography, hardening rationale, and failure modes.

## License

MIT. See `LICENSE`.
