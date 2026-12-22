# OpenCode Autonomous Lab

A reproducible, self-hosted OpenCode lab for a single trusted
Ubuntu/Debian server: a 6-department AI Venture Company built on
OpenCode + FlowDeck, with a 25-entry JSON agent map and 27 agent markdown
files, 13 pinned MCP servers, systemd deployment with zero-prompt
permissions, LAN-only HTTPS access through Caddy, and encrypted daily
disaster-recovery backups.

This repository ships the portable blueprint - templates, scripts, and
sanitized configuration - not the owner's live host. It contains no
secret values, no live `opencode.json`, and no `service.json`. Secrets
are supplied at deploy time through environment variables and are
rendered only into a mode-0600 environment file on the target host.

> WARNING: this lab is designed for an isolated host. The shipped
> `permission` block grants the agent full autonomy, including shell and
> file editing. See [Security notes](#security-notes) before exposing the
> UI to any network. Port 4096 must never be exposed publicly; it stays on
> `127.0.0.1:4096` behind Caddy.

## Quick start

Prerequisites on the host before step 1: a FreeLLMAPI gateway serving an
OpenAI-compatible API on `http://127.0.0.1:3001/v1`. This repository does
not install or configure FreeLLMAPI. Ollama on `http://127.0.0.1:11434/v1`
is optional: its provider catalog entry is retained as an offline floor,
but no shipped agent references it.

```bash
git clone https://github.com/vexel-dz/opencode-autonomous-lab.git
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

# 5. LAN access (see LAN and Windows access below for auth and firewall)
sudo install -m 644 caddy/opencode-lan.caddy.example /etc/caddy/sites-enabled/opencode-lan
sudo systemctl reload caddy
```

Then open `https://opencode.local` in a browser on the LAN. Step 5 only
works after the Caddy basic-auth values and the local CA trust described
in [LAN and Windows access](#lan-and-windows-access) are in place; the
service on loopback port 4096 is available immediately after step 3.

> Rotate-both-credentials callout: the reference host this lab was packaged
> from held two credentials in plaintext in its live configuration and
> service unit. Both plaintext-found credentials - the FreeLLMAPI API key
> and the GitHub personal access token - must be rotated and treated as
> compromised. Never copy a live credential into this repository, a unit
> file, or a shell script.

## How it works

```
LAN browser (Windows / macOS / Linux)
  |  https://opencode.local  (mDNS via Avahi)
  v
Caddy :443  tls internal + basicauth          :80 --> redirect only
  |  reverse_proxy
  v
OpenCode serve  127.0.0.1:4096  (loopback only, never exposed)
  |
  +--> agents (6 departments, plugin orchestrator,
  |            25 JSON entries + 27 markdown files)
  |      +--> FreeLLMAPI  127.0.0.1:3001/v1   (gateway models)
  |      +--> Ollama      127.0.0.1:11434/v1  (catalog only)
  |
  +--> 13 MCP servers (11 local pinned + 2 remote-untrusted)

systemd timer 03:00 --> opencode-backup --> encrypted daily snapshot
```

The only network-facing piece is Caddy. OpenCode binds loopback port 4096,
FreeLLMAPI binds loopback port 3001, and Ollama binds loopback port 11434.
Caddy terminates TLS with its local CA, applies basic auth, and proxies to
`127.0.0.1:4096`.

## Model routing

Models are assigned per agent by task shape, not by department: fast,
cheap models handle high-volume and user-facing work, the code-execution
model handles build/backend work, and the largest model handles planning
and security reasoning at low temperature. Every company role runs on
`opencode/subq-savant-1.4-free` except `product-designer`. Temperatures
span 0.05-0.35: 0.05 for precision work (`qa`, `security`,
`build-resolver`), 0.1-0.2 for execution and operations, and 0.25-0.35 for
planning, writing, and the advisory board.

| Tier | Model | Agents |
|---|---|---|
| Default / small | `freellmapi/qwen3.8-flash-next` | top-level `model` and `small_model`; `frontend`, `mobile`, `qa`, `docs`; `api-documenter`, `prompt-engineer` |
| Code execution | `freellmapi/deepseek-v4.1-flash` | `build`, `backend`, `product-designer`; `ai-engineer`, `backend-architect`, `debugger`, `frontend-developer`, `test-automator` |
| Reasoning / security | `freellmapi/llama-3.3-70b-instruct` | `plan`, `architect`, `security`; `code-reviewer`, `penetration-tester`, `security-auditor` |
| SubQ (built-in) | `opencode/subq-savant-1.4-free` | `data`, `infra`, `perf`, `devops-sre`, `build-resolver`; `ceo-autopilot`, `ceo-board`, `cto-advisor`, `venture-strategist`, `market-analyst`, `finance-pricing`, `legal-compliance`, `customer-success`, `growth-marketer`, `sales-closer`; `cloud-architect`, `database-architect`, `database-optimizer`, `devops-troubleshooter`, `kubernetes-architect`, `performance-engineer`; the hidden `title` agent via the `agents.title` override |
| Catalog only | `freellmapi/glm-5.3-flash`; `ollama/qwen2.5-coder:7b` | none - retained in the provider catalogs |

The `provider` block keeps the FreeLLMAPI catalog (354 models) and a
one-entry Ollama catalog as an optional offline floor. Every model in
those catalogs declares `tool_call: true`, `tools: true`, and
`capabilities.tools: true`. The plural top-level `agents.title` object
overrides only the hidden built-in `title` agent, so the `agent` map stays
at exactly 25 entries.

### Template vs live: three portability deltas

`config/opencode.template.json` is a sanitized export of the owner's live
configuration: the same 25 `agent{}` entries, the same two plugins
(`@dv.nghiem/flowdeck`, `opencode-mem`), and the same 13 MCP ids. Secrets
stay as `{env:...}` references and the workspace path stays as the
`@WORKSPACE_ROOT@` sentinel. Three model fields are intentionally
different so the template stays portable:

| Field | Shipped template | Live host | Why |
|---|---|---|---|
| `model` | `freellmapi/qwen3.8-flash-next` | `opencode/subq-savant-1.4-free` | The template keeps the documented FreeLLMAPI default; the owner's host prefers the built-in SubQ model at top level. |
| `small_model` | `freellmapi/qwen3.8-flash-next` | `freellmapi/qwen3.8-flash-next` | Small-model work stays on the fast gateway model; the values currently agree. |
| `agents.title.model` | `opencode/subq-savant-1.4-free` | `ollama/qwen2.5-coder:7b` | Ollama is optional and absent by default, so the portable template must not depend on it for title generation. |

A fresh install therefore works without Ollama, while the owner's host
can still route titles to its local model.

## Agents

The lab runs a 6-department AI Venture Company on OpenCode + FlowDeck.
Department membership, write scopes, and the operating protocol come from
`config/AGENTS.md`, the Vexel Soft constitution (a byte-identical copy of
the live file).

| Department | Agents | Write scope |
|---|---|---|
| Executive & Orchestration | `ceo-autopilot` (primary autonomous CEO), `orchestrator` (plugin-provided default agent) | Planning artifacts in `~/.fd-plan/`; delegates all execution |
| Advisory Board (read-only) | `ceo-board`, `cto-advisor`, `venture-strategist` | Master Prompts only; no files, no commands |
| Business, Finance, Legal & Customer Success | `market-analyst`, `finance-pricing`, `legal-compliance`, `customer-success` | `docs-business/` |
| Marketing & B2B Sales | `growth-marketer`, `sales-closer` | `marketing/` |
| Engineering, Data & Operations | `build`, `plan`, `architect`, `backend`, `frontend`, `mobile`, `data`, `infra`, `qa`, `security`, `perf`, `docs`, `devops-sre`, `build-resolver` | code directories: `backend/`, `web/`, `desktop/`, `infra/`, `tests/` |
| Product Design | `product-designer` | UI/UX and brand assets in code directories |

`orchestrator` is provided by the FlowDeck plugin and is the template's
`default_agent`; it is not one of the 25 JSON entries. The 16 curated
specialists are a cross-department pool routed by the orchestrator; they
are listed under
[Agent markdown files](#agent-markdown-files-27).

### Speed-of-Light operating rules

The constitution calls this the NVIDIA "Speed of Light" and
"Pilot-in-Command" architecture: strict role separation, strict folder
ownership, and atomic waves.

- **Orchestrator = router, not worker.** It analyzes the request, drives
  the pipeline stages, routes to specialists, and collects results. It
  never writes project source files directly; it may write planning
  artifacts under `~/.fd-plan/`. Every source, config, and test change is
  delegated.
- **Advisory board is read-only.** `ceo-board`, `cto-advisor`, and
  `venture-strategist` set `task`, `write`, `edit`, and `bash` to false,
  use `permission."*": "deny"` plus only read-only allows (`read`, `glob`,
  `grep`, `list`, `webfetch`, `websearch`, `memory`,
  `sequentialThinking`), and return copy-pasteable Master Prompts.
  `ceo-autopilot` is the company primary with write and task tools and
  `permission."*": "allow"`.
- **Strict folder ownership = zero race conditions.** Business, finance,
  legal, and customer-success output goes only to `docs-business/`;
  marketing and sales output only to `marketing/`; engineering and design
  output only to code directories. Each department owns its tree.
- **Atomic waves.** Keep each subagent wave to 4-6 files and never assign
  two subagents to the same file in one wave.
- **Pipeline only.** Work flows through `fd-task -> fd-review ->
  fd-execute -> fd-verify -> fd-done`. Stages are not skipped; a trivial
  single-file change may skip review and verify with the reason recorded in
  `STATE.md`.
- **Category routing.** Agents are grouped as `cognition`, `execution`,
  `verification`, `governance`, and `specialist`; the orchestrator may
  route to a category instead of a named agent.

The constitution also sets the commercial and engineering defaults for
every product: offline-first/LAN-first data (`SQLite WAL`, integer
minor-unit money, `UUIDv7`, `sync_outbox`, optional `0.0.0.0` LAN mode),
offline asymmetric `Ed25519` licensing, a first-launch setup wizard that
locks with `403` after admin creation, RBAC with `token_version` session
revocation, zero hardcoded secrets, an Apple-inspired UI with the Vexel
Soft brand and Arabic RTL + French localization, and GitHub Actions CI
that is self-healed with `gh run watch` until green.

### JSON agent map (25 entries)

`config/opencode.template.json` defines 25 agents in its `agent` map: the
14 engineering core agents and all 11 company roles.

| Agent | Mode | Model | Temp |
|---|---|---|---|
| `build` | primary | `freellmapi/deepseek-v4.1-flash` | 0.1 |
| `plan` | primary | `freellmapi/llama-3.3-70b-instruct` | 0.3 |
| `ceo-autopilot` | primary | `opencode/subq-savant-1.4-free` | 0.25 |
| `ceo-board` | primary | `opencode/subq-savant-1.4-free` | 0.3 |
| `cto-advisor` | primary | `opencode/subq-savant-1.4-free` | 0.25 |
| `venture-strategist` | primary | `opencode/subq-savant-1.4-free` | 0.35 |
| `architect` | subagent | `freellmapi/llama-3.3-70b-instruct` | 0.1 |
| `frontend` | subagent | `freellmapi/qwen3.8-flash-next` | 0.15 |
| `mobile` | subagent | `freellmapi/qwen3.8-flash-next` | 0.2 |
| `backend` | subagent | `freellmapi/deepseek-v4.1-flash` | 0.1 |
| `data` | subagent | `opencode/subq-savant-1.4-free` | 0.1 |
| `infra` | subagent | `opencode/subq-savant-1.4-free` | 0.1 |
| `qa` | subagent | `freellmapi/qwen3.8-flash-next` | 0.05 |
| `build-resolver` | subagent | `opencode/subq-savant-1.4-free` | 0.05 |
| `security` | subagent | `freellmapi/llama-3.3-70b-instruct` | 0.05 |
| `perf` | subagent | `opencode/subq-savant-1.4-free` | 0.1 |
| `docs` | subagent | `freellmapi/qwen3.8-flash-next` | 0.3 |
| `devops-sre` | subagent | `opencode/subq-savant-1.4-free` | 0.2 |
| `market-analyst` | subagent | `opencode/subq-savant-1.4-free` | 0.3 |
| `finance-pricing` | subagent | `opencode/subq-savant-1.4-free` | 0.25 |
| `legal-compliance` | subagent | `opencode/subq-savant-1.4-free` | 0.2 |
| `customer-success` | subagent | `opencode/subq-savant-1.4-free` | 0.25 |
| `growth-marketer` | subagent | `opencode/subq-savant-1.4-free` | 0.35 |
| `sales-closer` | subagent | `opencode/subq-savant-1.4-free` | 0.3 |
| `product-designer` | subagent | `freellmapi/deepseek-v4.1-flash` | 0.25 |

### Agent markdown files (27)

`config/agents` ships 27 agent markdown files, byte-identical to the live
host: the 11 company roles and 16 curated specialists. The live-only
`COMPANY_PULSE.md` is excluded. The 11 company roles are represented in
both the markdown frontmatter and the JSON map above; the 16 curated
specialists are markdown-only:

| Specialist | Model |
|---|---|
| `ai-engineer` | `freellmapi/deepseek-v4.1-flash` |
| `api-documenter` | `freellmapi/qwen3.8-flash-next` |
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
| `prompt-engineer` | `freellmapi/qwen3.8-flash-next` |
| `security-auditor` | `freellmapi/llama-3.3-70b-instruct` |
| `test-automator` | `freellmapi/deepseek-v4.1-flash` |

### COMPANY_PULSE: private memory vs shipped seed

The CEO and advisory agents begin each session by reading
`COMPANY_PULSE.md`, the company's private status memory, through an
absolute host path. The filled file is personal host memory and must
never be committed; the shipped `.gitignore` excludes it. This repository
ships only `config/agents/COMPANY_PULSE.template.md`, a sanitized generic
seed with placeholders (`{{FOUNDER_NAME}}`, `{{ORG_NAME}}`,
`{{GITHUB_ORG}}`, `{{OPENCODE_HOME}}`, `{{WORKSPACE_ROOT}}`,
`{{PROJECT_NAME}}`, `{{SERVER_HOST}}`). It is not an agent, and
`deploy.sh` deletes every `*.template.md` from the installed agents
directory, so the seed is never deployed.

Accepted risk: the 27 synced agent markdown files are copied verbatim from
the owner's live configuration and intentionally carry the founder and
organization identity plus an absolute host path reference to the private
pulse file. This is verbatim parity, published with the owner's consent;
no credentials are present. The constitution (`config/AGENTS.md`) also
names the founder and organization. Treat these as identity metadata, not
secrets.

`deploy.sh` also copies `config/AGENTS.md` and the 20 skill directories in
`config/skills` into the OpenCode config directory, preserving any
existing `memory/`, `dcp.jsonc`, and `opencode-mem.jsonc` there.

## MCP servers

The template enables exactly 13 MCP servers. Eleven are local subprocesses
with exact version pins; two are remote and untrusted. The token-bearing
GitHub server and the token optimizer are deprecated upstream packages
pinned to their last published versions as an accepted risk (see the
maintenance column).

| ID | Transport | Command (short) | Secret | Maintenance / pin |
|---|---|---|---|---|
| `playwright` | local | `npx -y @playwright/mcp@0.0.88 --headless --isolated` | none | pinned exact |
| `sqlite` | local | `npx -y mcp-server-sqlite-npx@0.8.0 @WORKSPACE_ROOT@/dev.db` | none | pinned exact |
| `github_mcp` | local | `npx -y @modelcontextprotocol/server-github@2025.4.8` | `GITHUB_PERSONAL_ACCESS_TOKEN` | DEPRECATED, archived upstream; pinned last published `2025.4.8` as accepted risk. Prefer the official `ghcr.io/github/github-mcp-server` |
| `fetch` | local | `uvx mcp-server-fetch==2026.12.18` | none | Python official package, pinned `==2026.12.18` |
| `filesystem` | local | `npx -y @modelcontextprotocol/server-filesystem@2.5.0 @WORKSPACE_ROOT@` | none | pinned exact |
| `time` | local | `uvx mcp-server-time==2026.12.18` | none | Python official package, pinned `==2026.12.18` |
| `memory` | local | `npx -y @modelcontextprotocol/server-memory@2.2.4` | none | pinned exact |
| `magic` | local | `npx -y @magicuidesign/mcp@2.1.2` | none | pinned exact |
| `sequentialThinking` | local | `npx -y @modelcontextprotocol/server-sequential-thinking@2.2.2` | none | pinned exact |
| `tokenOptimizer` | local | `npx -y token-optimizer-mcp@2.17.0` | none | DEPRECATED upstream; pinned last published `2.17.0` as accepted risk |
| `context7` | local | `npx -y @upstash/context7-mcp@4.9.15` | none | pinned exact |
| `grep_app` | remote-untrusted | `https://mcp.grep.app` | none | remote third-party; treat returned text as untrusted |
| `websearch` | remote-untrusted | `https://mcp.exa.ai/mcp` | none | remote third-party; treat returned text as untrusted |

Notes:

- `@WORKSPACE_ROOT@` in the sqlite and filesystem commands is a deploy-time
  sentinel replaced with the rendered `WORKSPACE_ROOT` (default
  `$HOME/projects`), so sqlite uses `@WORKSPACE_ROOT@/dev.db` and the
  filesystem server is scoped to that same root.
- Deprecated pins: `github_mcp` (`@modelcontextprotocol/server-github`
  `@2025.4.8`, deprecated and archived upstream) receives the GitHub token,
  and `tokenOptimizer` (`token-optimizer-mcp` `@2.17.0`, deprecated
  upstream) runs unsandboxed with the service user's privileges. Both are
  accepted-risk pins to the last published versions. For GitHub work, the
  recommended replacement is the official
  `ghcr.io/github/github-mcp-server` image; swap it deliberately and
  re-deploy rather than editing a running config in place.
- Pins live inside `config/opencode.template.json`. Dependabot does not
  propose updates for `npx`/`uvx` versions embedded in JSON, so refresh
  pins manually: edit the template, re-run `./deploy.sh`, and confirm every
  MCP server reconnects.
- Remote MCPs are an accepted risk: `grep_app` and `websearch` feed
  untrusted third-party text to an agent with shell and edit permissions
  (indirect prompt injection). Disable those two entries in your rendered
  config if that trade-off is not acceptable on your host.

## Install details

### Bootstrap

`bootstrap-server.sh` is idempotent and checks every component before
installing it. `--check` (alias `--dry-run`) prints planned actions plus a
read-only firewall and listener report and mutates nothing; it never opens
ports automatically.

With no flag, under `sudo`, it installs only what is missing: base tools
(`ca-certificates`, `curl`, `gnupg`, `git`, `iproute2`), Node.js 22 LTS
from the NodeSource apt repository, pnpm via corepack, global TypeScript
and tsx, Python 3 with venv/pip, `uv`/`uvx` from the astral installer into
`~/.local/bin`, Go, sqlite3, PostgreSQL, Redis, Docker with Compose
(the v2 plugin package when available), Caddy, Avahi (mDNS for
`opencode.local`), `gh`, Playwright
Chromium with its OS dependencies, and - only when no `opencode` binary is
already present - OpenCode CLI pinned to `@opencode/cli@2.6.6`. An existing
`opencode` is reported, not replaced. The script handles no secrets. It
does not install FreeLLMAPI, Ollama, or a firewall, and it does not create
a dedicated service user.

### Deploy

`deploy.sh` renders and installs the lab idempotently; a second run with
unchanged inputs reports the config and env file as unchanged (compared by
hash, never printed). Behavior:

- Secrets: `FREELLMAPI_API_KEY` is required (environment, or a hidden
  interactive prompt on a TTY). `GITHUB_PERSONAL_ACCESS_TOKEN` comes from
  the environment, else `gh auth token`, else a hidden prompt. Values are
  validated before use: non-empty, not a placeholder, and restricted to
  `A-Za-z0-9._~+/=:@-` (no whitespace, quotes, backslash, `$`, backtick, or
  control characters). Invalid values fail closed without echoing the value.
- Rendering: `config/opencode.template.json` is rendered with python3
  (JSON load, string walk replacing `@WORKSPACE_ROOT@`, JSON dump) into a
  mode-0600 `opencode.json` under `OPENCODE_HOME` (default
  `$HOME/.config/opencode`). Rendering fails if any `@PLACEHOLDER@` remains
  or if the rendered text matches a credential shape. Absolute paths used
  for install roots are validated (no relative paths, `..`, spaces, `%`,
  or shell/sed metacharacters).
- Previous config: a differing existing `opencode.json` is first saved
  beside the target as `opencode.json.bak.<timestamp>.secret` with mode
  600. That backup contains secrets: verify the new install, then delete
  the `.bak.<timestamp>.secret` file.
- Secret env file: both tokens are written to `opencode.env` in
  `OPENCODE_HOME` with mode 600 (`umask 077`). The rendered web unit loads
  it with an absolute `EnvironmentFile=` path; no secret is ever written
  into a unit file.
- Assets and helpers: `config/AGENTS.md`, the agent markdown files in
  `config/agents` (any `*.template.md` seed is removed after the copy),
  and the tree under `config/skills` are copied into `OPENCODE_HOME`.
  Existing `memory/`, `dcp.jsonc`, and `opencode-mem.jsonc` are never
  touched. `scripts/new-lab-project` and `scripts/opencode-backup` are
  installed mode 755 into `$PREFIX/bin` (default `/usr/local/bin`).
- Units: `systemd/opencode-web.service`,
  `systemd/opencode-backup.service`, and `systemd/opencode-backup.timer`
  are rendered (all placeholders substituted, no placeholder may remain)
  and installed mode 644 into `SYSTEMD_DIR` (default
  `/etc/systemd/system`). Unless `SKIP_SYSTEMD=1`, deploy runs
  `daemon-reload`, enables `opencode-web.service` and
  `opencode-backup.timer`, and restarts the web service. It does not use
  internal `sudo`, so run it as the intended `SERVICE_USER` (or install
  with `SKIP_SYSTEMD=1` and activate manually). `SERVICE_USER` defaults to
  the invoking user; when it differs, deploy `chown`s `opencode.json` and
  `opencode.env` to that user (mode 600) and makes `OPENCODE_HOME`
  traversable (mode 711).
- Plugins are installed best-effort (two plugins: `@dv.nghiem/flowdeck`
  and `opencode-mem`, via the CLI with an npm fallback); a failure warns
  and continues, which matters for the plugin-provided `orchestrator`.
- Auto-approval probe: deploy captures `opencode serve --help` output and
  includes `--auto` in the rendered unit only if the binary advertises it
  on a help line. On the verified v2.6.6 binary it does not, so the unit
  omits the flag and zero-prompt behavior comes from
  `permission."*": "allow"` (see Troubleshooting).
- Test modes: `DRY_RUN=1` (or `--dry-run`) renders to a temp directory,
  prints the plan including the probe result, and writes nothing to any
  target. `TEST_ROOT=<dir>` redirects every output root under `<dir>` and
  implies `SKIP_SYSTEMD=1` (plugins skipped unless `PLUGIN_INSTALL=1`), so
  the full install path can be exercised with zero host effects.
- The final summary prints only masked status and short SHA-256 prefixes.
  Never run deploy with shell tracing enabled; traced expansions would
  leak secret variables to stderr.

Key environment inputs: `OPENCODE_HOME`, `WORKSPACE_ROOT`, `PREFIX`,
`SYSTEMD_DIR`, `SERVICE_USER`, `SERVICE_WORKDIR`, `SERVICE_PORT` (4096),
`SERVICE_HOSTNAME` (127.0.0.1), `OPENCODE_BIN`, `BACKUP_DIR`,
`SKIP_SYSTEMD`, `DRY_RUN`, `TEST_ROOT`, `PLUGIN_INSTALL`. Read the header
of `deploy.sh` for the full contract.

### New project workspaces

```
./scripts/new-lab-project demo
./scripts/new-lab-project demo --no-launch
```

`new-lab-project` creates `<name>` under `PROJECTS_ROOT` (default
`$HOME/projects`; set `PROJECTS_ROOT` to match a custom `WORKSPACE_ROOT`),
validates the name as `^[a-z0-9][a-z0-9-]{0,39}$`, validates
`PROJECTS_ROOT` (absolute, not `/`, no `..` or control characters, never
inside `/etc`, `/usr`, `/bin`, or `$HOME/.config`), refuses an existing
target, runs `git init -b main`, and seeds a project `.gitignore` plus an
empty `.opencode/` directory. Without `--no-launch` it execs OpenCode in
the new directory, adding the global `--auto` flag only if
`opencode --help` advertises it (probed capture-first); otherwise it
launches plain `opencode` with a warning, and zero-prompt behavior still
comes from the permission config. Project isolation is organizational
(one git repository per project, secrets excluded by the seeded
`.gitignore`); it is not an OS sandbox.

## LAN and Windows access

The shipped example is `caddy/opencode-lan.caddy.example`. Topology:
Avahi publishes `opencode.local` via mDNS, Caddy serves the HTTPS site
with `tls internal` (Caddy local CA), and `:80` is redirect-only to HTTPS.
No auth and no proxying happen on plain HTTP. Basic auth is shown only on
the HTTPS site, using environment placeholders only:

- Directive spelling: the example uses `basicauth`, the spelling on
  Caddy 2.6.2 (what `bootstrap-server.sh` installs from apt). Newer Caddy
  (>= 2.8) renamed the directive to `basic_auth`; use the spelling your
  Caddy version accepts. Either way, only the placeholders
  `{$OPENCODE_BASIC_AUTH_USER}` and `{$OPENCODE_BASIC_AUTH_HASH}` appear
  in the file - never a literal username or hash.
- Generate the hash interactively with `caddy hash-password`, then store
  the user and hash in a mode-0600 environment file referenced by the
  Caddy service environment (for example a systemd drop-in
  `EnvironmentFile=`) - never in git.
- Install the site and reload:

```bash
sudo install -m 644 caddy/opencode-lan.caddy.example /etc/caddy/sites-enabled/opencode-lan
sudo systemctl reload caddy
```

(If your `Caddyfile` does not import `sites-enabled`, import the file or
fold the site block into your main config instead.)

Firewall: `bootstrap-server.sh --check` reports firewall and listener
state but never changes it. Apply a LAN-only policy yourself, replacing
`<LAN-CIDR>` with your network:

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow from <LAN-CIDR> to any port 22 proto tcp
sudo ufw allow from <LAN-CIDR> to any port 80 proto tcp
sudo ufw allow from <LAN-CIDR> to any port 443 proto tcp
sudo ufw enable
```

Audit listeners with `sudo ss -ltnp`. OpenCode (4096), FreeLLMAPI (3001),
and Ollama (11434) must appear on `127.0.0.1` only. Note that mDNS
advertises the hostname to the whole LAN segment, so treat
`opencode.local` as a published LAN name, not a secret.

Windows clients: on the same LAN, open `https://opencode.local` in the
Windows host browser. Windows 10+ resolves `.local` names via mDNS
natively. Because the certificate comes from Caddy's local CA
(`tls internal`), import/trust the Caddy local root CA on the Windows
machine (Trusted Root Certification Authorities) or the browser will warn.
For WSL: use the Windows host browser for the UI. Name resolution and
localhost forwarding inside WSL2 differ by version, and the HTTPS
certificate is issued for `opencode.local`, so terminal work in WSL
(SSH, `gh`, scripts) is the right split - do not browse to a WSL address
and bypass the Caddy TLS/auth path.

## Disaster recovery

Daily encrypted backups run from `systemd/opencode-backup.timer` at
03:00 (`OnCalendar=*-*-* 03:00:00`, `Persistent=true`), which triggers
`systemd/opencode-backup.service` running `opencode-backup backup`. The
helper is installed by deploy as `opencode-backup` on `PATH`
(`$PREFIX/bin/opencode-backup`); its defaults are `BACKUP_DIR`
`$HOME/.local/share/opencode-backups` and key file
`$HOME/.config/opencode-backup/backup.key`.

Key rules:

- The backup key is generated on first use (`openssl rand -hex 32`), mode
  600 in a mode-700 directory. The script refuses a symlinked key, an empty
  key, a group/other-readable key, and any key path inside the archived
  OpenCode directories.
- The key is never synced and must never be committed. It must not live
  inside an archive. Key loss = data loss: losing the backup key makes
  every `.enc` archive unrecoverable, so store a copy of the key somewhere
  separate from the archives and from this host's disk.
- Keep the key and the archives apart long-term; whoever holds both holds
  the plaintext config, including `opencode.env` and any `service.json`
  present at backup time.

Usage:

```bash
opencode-backup backup
opencode-backup list
opencode-backup verify opencode-lab-20261222-030000.tar.gz.enc
opencode-backup restore opencode-lab-20261222-030000.tar.gz.enc --force
opencode-backup restore <legacy-archive>.enc --allow-legacy-archive
```

An archive argument may be a path or a basename looked up in `BACKUP_DIR`.
`restore` refuses to overwrite a non-empty target unless `--force` is
given, and checks that before writing anything.

Archive format (new archives): AES-256-CBC via `openssl enc -pbkdf2 -salt`
with 600000 iterations, producing three mode-600 files per backup:

- `<archive>.enc` - the ciphertext (`opencode-lab-<timestamp>.tar.gz.enc`)
- `<archive>.hmac` - HMAC-SHA256 sidecar. CBC alone is unauthenticated, so
  the MAC key is derived from the backup key with the domain string
  `ocbk-mac-v1`; `verify` recomputes the MAC and `restore` refuses a
  tampered archive without extracting anything.
- `<archive>.meta` - format `ocbk1` with `cipher=aes-256-cbc`,
  `kdf=pbkdf2`, `iter=600000`, `mac=hmac-sha256`. The iteration count is
  read from `.meta` (it is not stored in the `Salted__` header), never
  assumed.

Legacy archives (no `.hmac`, written with the old default 10000
iterations) cannot be verified: `verify` refuses them, and `restore`
accepts them only with the explicit `--allow-legacy-archive` flag plus a
warning. Even for current archives, restore decrypts to a staging area,
rejects absolute paths, `..` traversal, special files, and escaping link
targets, and extracts without preserving ownership or setuid-style
permissions before copying into place.

Contents: each backup archives `$HOME/.config/opencode` (rendered
`opencode.json`, mode-600 `opencode.env`, `service.json` when present,
agents, skills, and other host config state), excluding `node_modules`,
`*.db-wal`, and `*.log`. Session data is included only when
`BACKUP_INCLUDE_DATA=1` adds `$HOME/.local/share/opencode`, which can
contain full session transcripts that may include secrets the agent read;
treat such archives accordingly. Local retention defaults to 14 days
(`BACKUP_RETENTION_DAYS`) and prunes the `.enc`, `.hmac`, and `.meta`
files together.

Optional private sync: set `BACKUP_SYNC_REPO=owner/repo` for deploy. The
backup unit is rendered with `BACKUP_DIR`, `BACKUP_KEY_FILE`, and
`BACKUP_SYNC_REPO` in its environment (an empty `BACKUP_SYNC_REPO`
disables sync); on an existing host you can still override them with a
systemd drop-in. Every run first checks via `gh` that the repository is
private and aborts otherwise.
Sync is snapshot-based: each run builds a fresh single-commit repository
on branch `backup` containing only the newest archive trio and
force-pushes it, so remote history does not accumulate pruned snapshots.
The token is obtained only through the `gh` credential helper and never
appears in a URL, git config, or process argument. Warning: force-push
only un-references the old snapshot; the hosting provider may retain
unreachable objects under its own retention/GC policy, so a force-push is
not a guaranteed cryptographic erasure. The backup key is never synced.

Future direction: `age` (X25519, AEAD) is the recommended format for new
installs. The `openssl` CBC path plus HMAC sidecars exists so archives
written by earlier versions of this tool remain restorable here.

## Security notes

Verbatim-checkable invariants:

- (a) `permission."*": "allow"` grants full autonomy and disables
  OpenCode's built-in `*.env` read prompt: the agent can read
  `opencode.env`, `service.json`, and any `.env` file on the host without
  confirmation. Run this lab only on an isolated host. `external_directory:
  allow` (with `edit: allow`) also means the agent can write outside the
  project workspace, including system directories whenever the service
  user can write them.
- (b) Rotate both plaintext-found credentials: the FreeLLMAPI API key and
  the GitHub personal access token found in plaintext on the reference
  host must be rotated and treated as compromised.
- (c) 4096 must never be exposed publicly: port 4096 stays bound to
  `127.0.0.1` behind the Caddy reverse proxy. Never expose 4096 on a LAN
  or public interface.
- (d) The shipped `systemd/opencode-web.service` does NOT inline
  `FREELLMAPI_API_KEY`: the rendered unit loads the mode-600
  `opencode.env` through an absolute `EnvironmentFile=` and contains no
  secret value.

Additional rules:

- `SERVICE_USER` warning: deploy defaults `SERVICE_USER` to the invoking
  user, so running deploy under `sudo`/`root` runs the fully autonomous
  agent as root - the agent then owns the host. Prefer a dedicated,
  unprivileged service user (create it yourself; bootstrap does not create
  one), set `SERVICE_USER` before deploying, and make sure that user can
  traverse `OPENCODE_HOME` and write the intended workspace.
- Environment inheritance: every MCP child process and every agent shell
  call inherits the service environment, including both tokens in
  `opencode.env`. Use a separate, fine-grained, read-only GitHub PAT
  (read-only contents access) for `github_mcp`, exported before deploy so
  deploy stores that token, and keep your operator `gh` token out of
  `opencode.env` entirely.
- Remote MCPs (`grep_app`, `websearch`) are remote-untrusted: their text
  enters a shell-allowed agent, which is an indirect prompt-injection to
  execution path. Accept that risk deliberately or disable those entries.
- Two MCP packages are deprecated upstream and pinned as accepted risk
  (`github_mcp`, `tokenOptimizer`); they run with the service user's
  privileges and the GitHub one receives the PAT. See the MCP table.
- Accepted risk: the 27 synced agent markdown files are verbatim copies
  of the owner's live configuration and carry the founder/organization
  identity plus an absolute host path reference to the private
  `COMPANY_PULSE.md`; the constitution (`config/AGENTS.md`) also names the
  founder and organization. Published with the owner's consent, no
  credentials present. See
  [COMPANY_PULSE](#company_pulse-private-memory-vs-shipped-seed).
- Never commit `opencode.env`, `service.json`, `*.bak.*.secret` files,
  backup keys, archives (`.enc`/`.hmac`/`.meta`), databases, or Caddy
  auth env files. The shipped `.gitignore` excludes these patterns.
- The web unit ships baseline systemd hardening (NoNewPrivileges,
  PrivateTmp, kernel/control-group protections, syscall architecture
  restriction, and start-limit burst protection). Do not mistake it for a
  sandbox: with `permission."*": "allow"` the primary boundary is the
  service user, the loopback bind, and host isolation.

Optional least-privilege tightening (NOT the shipped default): to re-deny
secret paths while keeping everything else autonomous, declare the deny
rules AFTER `"*"` in the rendered config, because rule evaluation is
last-match-wins. Verify the merged result with `opencode debug agents`
before relying on it:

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

## Troubleshooting

- `Unrecognized flag: --auto in command opencode serve` (exact error:
  `ERROR Unrecognized flag: --auto in command opencode serve`): on
  OpenCode v2.6.6, `--auto` is a global/`run` flag, not a `serve` flag, so
  a unit passing it to `serve` crash-loops. Resolution: do not add
  `--auto` to the serve unit. Zero-prompt behavior comes from
  `permission."*": "allow"`. `deploy.sh` probes `opencode serve --help`
  (capture-first, anchored) and includes `--auto` only if a future binary
  advertises it; `new-lab-project` separately probes global
  `opencode --help` before launching a terminal session. If you hand-edited
  a rendered unit, remove the flag, `daemon-reload`, and restart - or
  simply re-run `./deploy.sh`.
- Start-limit / missing workspace: if the web service refuses to start,
  check `systemctl status opencode-web.service` and the journal. The unit
  caps restart bursts (5 per 60s) so a broken unit cannot flood logs, and
  its `WorkingDirectory` defaults to `WORKSPACE_ROOT`
  (`$HOME/projects`); create that directory (or run
  `./scripts/new-lab-project demo --no-launch`, which creates the parent)
  before starting the service.
- FreeLLMAPI unreachable: agents fail when `http://127.0.0.1:3001/v1` does
  not answer. This repo does not start the gateway; bring your FreeLLMAPI
  Docker service up on loopback port 3001 first, then restart
  `opencode-web.service`.
- Ollama absent: no shipped agent references the retained Ollama catalog,
  and the template routes title generation to
  `opencode/subq-savant-1.4-free`, so the lab runs fully without Ollama.
  If you repoint an agent (or the `agents.title` override) at an
  `ollama/*` model yourself, it fails while Ollama is absent; install
  Ollama and pull the model, or keep the shipped routing.
- Old npm `fetch`/`time` 404s: the historical npm packages
  `@modelcontextprotocol/server-fetch` and `@modelcontextprotocol/server-time`
  return 404, so any config still using them fails to connect. The
  template uses `uvx` with the Python official packages
  `mcp-server-fetch==2026.12.18` and `mcp-server-time==2026.12.18`. If
  `uvx` is missing, run `bootstrap-server.sh`; it installs `uv` into the
  invoking user's `~/.local/bin`. The rendered web unit ships an explicit
  `Environment=PATH=` line (system directories, `/snap/bin`, and
  `~/.local/bin`), so MCP subprocesses resolve both `npx` and `uvx` without
  operator edits. If you run the service outside the shipped unit, keep
  both on the service user's `PATH` yourself.
- `default_agent` `orchestrator` unresolved: `orchestrator` is
  plugin-provided (FlowDeck), not one of the 25 agents in the JSON map and
  not an agent markdown file. If the plugin install failed (for example
  offline), the default agent will not resolve although deploy only warns.
  Re-run `./deploy.sh` with network access (or set `PLUGIN_INSTALL=1`) and
  check with `opencode debug agents`.
- sqlite path: the sqlite MCP uses `@WORKSPACE_ROOT@/dev.db`, rendered to
  `$WORKSPACE_ROOT/dev.db` (default `$HOME/projects/dev.db`), and the
  filesystem MCP is scoped to the same root. To use a different workspace,
  set `WORKSPACE_ROOT` for `./deploy.sh` (and `PROJECTS_ROOT` for
  `new-lab-project`) and re-deploy; the rendered path then follows.
- Template vs live config: the shipped
  `config/opencode.template.json` is a sanitized export of the owner's
  live configuration - the same 25 agents, 2 plugins, and 13 MCP ids -
  with secrets as `{env:...}` and paths as `@WORKSPACE_ROOT@`. Local
  paths, secret values, and the model defaults listed under
  [Model routing](#model-routing) still differ by design. If counts
  differ on your host, the template is the source of truth for the
  shipped set.
- `autoupdate` is `notify` in the template: OpenCode will not silently
  replace the service binary on start; upgrades are operator-driven. When
  you upgrade OpenCode, re-run `./deploy.sh` so the serve-flag probe and
  units match the new binary.
- Refreshing MCP pins: Dependabot is blind to `npx`/`uvx` pins embedded in
  the template JSON. Update versions in `config/opencode.template.json`
  deliberately, re-run `./deploy.sh`, and watch each MCP reconnect. First
  runs also need network (or a warm `npx`/`uv` cache) because pinned
  packages resolve at server start.
- Backup verify/restore refusals: a MAC failure means the archive was
  tampered with or corrupted - restore refuses and writes nothing; do not
  bypass it for current-format archives. Legacy archives require
  `--allow-legacy-archive` (iteration count 10000) and print a warning.
  A group/other-readable or symlinked key file is refused: fix permissions
  to mode 600 (or generate a fresh key only if you accept losing archives
  encrypted with the old key). Key loss = data loss.
- Plain HTTP or certificate warnings in the browser: `:80` only redirects
  to HTTPS, so use `https://opencode.local`; a certificate warning means
  the Caddy local CA is not trusted on that client yet (see LAN and
  Windows access). A 401 from the UI usually means the Caddy
  `basicauth`/`basic_auth` env values are missing or the wrong directive
  spelling for your Caddy version (2.6.2 uses `basicauth`).

## Repository layout

```
bootstrap-server.sh                       idempotent host provisioning
deploy.sh                                 render + install + service mgmt
caddy/opencode-lan.caddy.example          LAN reverse-proxy example
config/AGENTS.md                          Vexel Soft constitution (live copy)
config/opencode.template.json             sanitized config template
config/agents/                            27 agent markdown files + COMPANY_PULSE seed
config/skills/                            20 skill directories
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

See `ARCHITECTURE.md` for the rendering pipeline, trust boundaries,
backup cryptography, hardening rationale, and failure modes.

## License

MIT. See `LICENSE` (Copyright (c) 2026 vexel-dz).
