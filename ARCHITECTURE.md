# Architecture - OpenCode Autonomous Lab

This document describes the shipped lab: what the repository contains, how
configuration is rendered, where the trust boundaries are, how encrypted
backups protect (and fail to protect) the host, and how the known failure
modes behave. Operator instructions, agent/MCP tables, and troubleshooting
steps live in `README.md`; this file is the deeper design record.

## 1. Scope: shipped vs operator-provided

Shipped by this repository:

- Sanitized configuration template with 25 `agent{}` entries (14
  engineering core agents + 11 company roles), 2 plugins, and 13 enabled
  MCP servers.
- Verbatim governance and specialist assets: `config/AGENTS.md` (the
  Vexel Soft constitution), 27 agent markdown files under `config/agents`
  (11 company roles + 16 curated specialists), the sanitized
  `COMPANY_PULSE.template.md` seed, and 20 skill directories under
  `config/skills`.
- Idempotent provisioning (`bootstrap-server.sh`) and deployment
  (`deploy.sh`), two helper scripts under `scripts/`, three systemd units
  under `systemd/`, one Caddy example under `caddy/`, and the test suites
  under `tests/`.

Operator-provided on the target host (not installed by this repository):

- A FreeLLMAPI gateway answering at `http://127.0.0.1:3001/v1`.
- Optionally, Ollama at `http://127.0.0.1:11434/v1`: the provider catalog
  entry is retained as an offline floor, but no shipped agent references
  it, so the lab runs fully without Ollama (the reference host had none).
- Secret values (`FREELLMAPI_API_KEY`, `GITHUB_PERSONAL_ACCESS_TOKEN`),
  supplied through the deploy operator's environment.
- Firewall policy (`ufw`), Caddy basic-auth values, and trust in the Caddy
  local CA on each client.
- A private GitHub repository, only if optional backup sync is enabled.

Bootstrap installs platform dependencies only. It does not create a
dedicated service user, does not install or configure a firewall, and does
not replace an existing OpenCode binary (it installs the pinned
`@opencode/cli@2.6.6` only when no binary is present).

## 2. Origin facts from the reference host

The lab was packaged from a live Ubuntu 24.04.5 LTS host. The design
decisions below trace directly to observed facts on that host:

- Ubuntu 24.04 with Caddy 2.6.2 from apt, OpenCode v2.6.6, Docker, and
  `gh` were already present. Apt Caddy 2.6.2 spells the auth directive
  `basicauth`; newer Caddy renamed it to `basic_auth`, so the shipped
  example uses the 2.6.2 spelling and documents the rename.
- FreeLLMAPI ran as a Docker container bound only to `127.0.0.1:3001`.
  Rationale for keeping that shape: one loopback OpenAI-compatible gateway
  fronts the whole model catalog, so upstream credentials, rate-limit
  handling, and per-upstream tool-calling quirks stay behind a single
  local endpoint, while every catalog model declares uniform
  `tool_call: true` / `tools: true` flags that agent routing can rely on.
  The gateway never listens on a LAN interface. This repository
  deliberately does not ship a gateway container definition.
- The live web unit passed `--auto` to `opencode serve` and crash-looped
  with `ERROR Unrecognized flag: --auto in command opencode serve`.
  On v2.6.6 `--auto` is a global/`run` flag, not a `serve` flag, so the
  shipped unit omits it unless a capability probe sees a future binary
  advertising it. Zero-prompt behavior instead comes from the rendered
  `permission` block.
- The live unit also inlined the gateway key in `Environment=`. The
  shipped design inverts that: secrets live only in a mode-0600 env file
  loaded through an absolute `EnvironmentFile=`.
- The live Ollama provider URL was truncated (`http://127.0.0`) and
  Ollama itself was absent (no binary, no unit, port 11434 closed), even
  though `build-resolver` was routed to it. The template fixes the URL to
  `http://127.0.0.1:11434/v1` and documents the absence as a failure mode
  rather than hiding it.
- MCP narration drifted from disk at packaging time: the then-live JSON
  defined 8 MCP entries (6 enabled, 2 disabled), the old npm `fetch`/`time`
  packages returned 404, and running servers were partly plugin-injected.
  The template therefore fixes a canonical set of 13 enabled MCPs,
  replaces fetch/time with pinned Python packages run via `uvx`, and pins
  every local package to an exact version.
- Two credentials existed in plaintext on the reference host (in the live
  config and the live unit). They are treated as compromised: they must be
  rotated, and the template references them only as `{env:...}`
  placeholders.
- Backups already ran daily at 03:00 with `openssl enc -aes-256-cbc
  -pbkdf2 -salt`. The shipped backup keeps that cipher for compatibility
  with earlier archives but adds domain-separated HMAC sidecars, explicit
  iteration metadata at 600000, tamper refusal, and hardened restore
  extraction (see section 6).
- Verbatim assets carry verbatim quirks: `config/skills` contains 99
  regular files across 20 top-level directories, including five skill
  directories whose `SKILL.md` is a symbolic link retained from the
  reference host. Naive credential-pattern greps also hit the security
  skills' own scanner definitions; those are false positives in copied
  reference material, not shipped service credentials.
- Agent markdown is verbatim too: all 27 files under `config/agents` are
  byte-identical to the live host, which holds 28 files including the
  private `COMPANY_PULSE.md`. The repo excludes the pulse and ships a
  placeholder seed (`COMPANY_PULSE.template.md`) instead. The agent files
  intentionally carry the founder and organization identity and an
  absolute host path reference to the pulse file; this is accepted
  verbatim parity, published with consent, and contains no credentials.
  The Vexel Soft constitution (`config/AGENTS.md`) also names the founder
  and organization.

### Template vs live host

`config/opencode.template.json` is a sanitized export of the owner's live
configuration: the same 25 `agent{}` entries (14 engineering core + 11
company roles), the same two plugins (`@dv.nghiem/flowdeck`,
`opencode-mem`), and the same 13 MCP ids. Secrets remain `{env:...}`
references and the workspace path remains the `@WORKSPACE_ROOT@` sentinel.
Three model fields are intentionally different so the template stays
portable:

| Field | Template | Live host | Reason |
|---|---|---|---|
| `model` | `freellmapi/qwen3.8-flash-next` | `opencode/subq-savant-1.4-free` | Template keeps the documented gateway default; the host prefers the built-in model. |
| `small_model` | `freellmapi/qwen3.8-flash-next` | `freellmapi/qwen3.8-flash-next` | Fast small-model work; the values currently agree. |
| `agents.title.model` | `opencode/subq-savant-1.4-free` | `ollama/qwen2.5-coder:7b` | Ollama is optional and absent by default, so the template must not depend on it. |

## 3. Component diagram and trust zones

```
                         LAN segment (mDNS: opencode.local)
  Browser (Windows/macOS/Linux)                |
    |  HTTPS :443, basic auth, local CA        |
    v                                          v
 +-------------------------------------------------------------+
 | Zone 1: edge                                              |
 | Caddy (tls internal, basicauth/basic_auth)                |
 | :80 redirect-only ------------------------------------+   |
 +------------------------------+--------------------------+   |
                              | reverse_proxy 127.0.0.1:4096  |
 +------------------------------v--------------------------+   |
 | Zone 2: control plane (loopback only)                   |   |
 | OpenCode serve 127.0.0.1:4096                         |   |
 | permission."*": "allow" -- full autonomy boundary     |   |
 |   |                                                  |   |
 |   +--> FreeLLMAPI 127.0.0.1:3001/v1 (Zone 2/3)       |   |
 |   +--> Ollama 127.0.0.1:11434/v1 (Zone 2/3)           |   |
 |   +--> 11 local MCP subprocesses (pinned)             |   |
 |   +--> 2 remote MCPs (Zone 4: untrusted text)         |   |
 +------------------------------+--------------------------+   |
                              | daily 03:00 timer             |
 +------------------------------v--------------------------+   |
 | Zone 3: host state                                      |   |
 | rendered config 0600, opencode.env 0600, backup key   |   |
 | 0600 (never archived, never synced), archives 0600    |   |
 +-------------------------------------------------------------+

Zone 4: the internet / third-party services (remote MCP text,
        npx/uv package registries at first start, optional private
        backup-sync repository)
```

Trust zones:

- Zone 1 (edge): Caddy is the only listener reachable from the LAN.
  TLS comes from Caddy's local CA, authentication is HTTP basic auth
  against an env-supplied bcrypt hash, and `:80` redirects to HTTPS.
  mDNS advertises the hostname to the whole L2 segment, so zone 1 must be
  treated as published to the LAN.
- Zone 2 (control plane): loopback-only OpenCode. Anything that can reach
  `127.0.0.1:4096` can drive a shell-allowed agent as the service user;
  that is why 4096 is never bound to a LAN or public interface. Models sit
  behind loopback endpoints (3001, 11434) for the same reason.
- Zone 3 (host state): rendered config, env file, backup key, and
  archives. All secret-bearing files are mode 600 and owned correctly for
  the service user.
- Zone 4 (untrusted): remote MCP responses, third-party package code
  fetched at runtime, and the optional sync remote. Nothing in zone 4 is
  trusted merely because it connected successfully.

## 4. Rendering pipeline: sentinel -> python -> 600

Nothing operator-specific is committed. Deployment is a one-way rendering
pipeline from template to host files:

1. Validate inputs. `deploy.sh` requires absolute install paths and
   rejects relative paths, `/`, `..`, spaces, `%`, control characters, and
   shell/sed metacharacters (`& | \ " $` and backtick). Secrets are
   validated against `[A-Za-z0-9._~+/=:@-]` and a placeholder denylist;
   failures exit without echoing any value. No tracing is ever enabled.
2. Probe capability. The deploy captures `opencode serve --help` (with an
   isolated HOME so the probe writes no state) and enables `--auto` in the
   unit only when an anchored help line advertises it.
3. Render the JSON with python3, not sed: load
   `config/opencode.template.json`, walk every string replacing the single
   sentinel `@WORKSPACE_ROOT@`, dump preserving loaded key order with
   two-space indent. The render fails if any `@PLACEHOLDER@`
   remains or if the output matches a credential shape. Template secrets
   stay as `{env:FREELLMAPI_API_KEY}` and
   `{env:GITHUB_PERSONAL_ACCESS_TOKEN}` references; values never enter the
   JSON.
4. Write `opencode.env` from a temp file under `umask 077` using
   `printf '%s=%s\n'` (never shell expansion into a heredoc), chmod 600.
5. Render the three systemd templates with the same python approach:
   substitute user, home, workdir, binary path, port/hostname, backup
   paths, and the probed auto flag; fail on any remaining placeholder.
6. Install with explicit modes: rendered JSON and env file 600 (and
   `chown`ed to `SERVICE_USER` when it differs from the invoking user,
   with `OPENCODE_HOME` made traversable at 711), helper scripts 755,
   units 644. A differing previous `opencode.json` is preserved first as a
   mode-600 `.bak.<timestamp>.secret` file; identical renders are detected
   by SHA-256 and reported unchanged, which is what makes deploy
   idempotent.

`DRY_RUN=1` runs steps 1-5 into temp files and prints the plan (including
the probe outcome) while writing nothing. `TEST_ROOT=<dir>` redirects
every output root under one directory and implies `SKIP_SYSTEMD=1`, so the
full pipeline is exercisable without host effects. The rendered web unit
binds `--hostname 127.0.0.1 --port 4096` and loads secrets only through
the absolute `EnvironmentFile=` above.

## 5. Routing, agents, and MCP trust

Routing is per agent by task shape: flash-class models for
default/small-model and UI/QA/docs work, a code-execution model for
build/backend and the coding specialists, the large catalog reasoning
model for planning, architecture, and security review at low temperature,
and the built-in `opencode/subq-savant-1.4-free` model for data/operations
work, build fixing, the company roles except `product-designer`, and six
curated specialists (no `provider{}` entry is needed for a built-in
model). Temperatures span 0.05-0.35 and mirror that intent (0.05
precision roles, 0.25-0.35 planning, writing, and advisory roles). The
hidden built-in `title` agent is overridden through the plural
`agents.title` key, so the `agent` map stays at 25 entries; section 2 has
the three portability deltas.

The company topology is six departments under the constitution's NVIDIA
"Speed of Light" and "Pilot-in-Command" rules. Executive and
orchestration:
`ceo-autopilot` (autonomous CEO) plus the plugin-provided `orchestrator`
default agent that drives `fd-task -> fd-review -> fd-execute ->
fd-verify -> fd-done`. Advisory board: `ceo-board`, `cto-advisor`,
`venture-strategist` are read-only primaries (no task/write/edit/bash,
`permission."*": "deny"` with read-only allows) that only produce Master
Prompts. Business, finance, legal, and customer success write only
`docs-business/`; marketing and sales write only `marketing/`;
engineering, data, operations, and product design write only code
directories. Each department owns its tree, waves stay at 4-6 files, and
no two subagents edit one file in a wave. The Ollama catalog entry is an
optional offline floor that no shipped agent references. Full department
and per-agent tables are in `README.md`.

MCP trust properties that shape operations:

- 11 local servers are subprocesses launched by the service with exact
  version pins (`npx -y <pkg>@<version>`, `uvx <pkg>==<version>`). Pins
  make starts reproducible but runtime resolution still downloads code on
  first start, so a cold cache needs network (or a pre-warmed cache), and
  Dependabot cannot see versions embedded in the template JSON - refresh
  them manually and re-deploy.
- Two local pins are deprecated upstream and retained as accepted risk:
  `github_mcp` (`@modelcontextprotocol/server-github@2025.4.8`, archived;
  it receives the GitHub token) and `tokenOptimizer`
  (`token-optimizer-mcp@2.17.0`, unsupported). The documented replacement
  path for GitHub is the official `ghcr.io/github/github-mcp-server`.
- `fetch`/`time` use the Python official packages
  (`mcp-server-fetch`, `mcp-server-time`, both `==2026.12.18`) via `uvx`
  because the old npm names return 404. Bootstrap installs `uv` into the
  invoking user's `~/.local/bin`; the rendered web unit ships an explicit
  `Environment=PATH=` line, so `uvx` (and `npx`) resolve for MCP
  subprocesses without operator edits.
- All MCP children and agent shells inherit the service environment,
  including both tokens. There is no per-server env filtering in the
  template, which is why the GitHub token should be a separate,
  fine-grained, read-only PAT and the operator `gh` token must stay out of
  `opencode.env`.
- `grep_app` and `websearch` are remote-untrusted: their returned text is
  untrusted input to a `bash: allow`, `edit: allow` agent. Treat them as
  an indirect prompt-injection surface, not as neutral search tools.
- `filesystem` and `sqlite` are scoped by the rendered sentinel:
  filesystem root and `@WORKSPACE_ROOT@/dev.db` follow the deployed
  `WORKSPACE_ROOT`, not the template text.

## 6. Backup cryptography and threat model

Goal: a host-loss event must be recoverable from an off-host encrypted
snapshot, and tampering with a snapshot must be detected before its
contents are written back as a fully trusted config tree.

Format per backup (three mode-600 files):

- `.enc`: tar.gz of `$HOME/.config/opencode` (plus optional session data),
  excluding `node_modules`, `*.db-wal`, and `*.log`, encrypted with
  AES-256-CBC via `openssl enc -aes-256-cbc -pbkdf2 -salt -iter 600000`
  under a random
  256-bit hex key (`openssl rand -hex 32`, key file mode 600).
- `.hmac`: HMAC-SHA256 over the ciphertext, keyed with a domain-separated
  MAC key derived as `HMAC-SHA256(key, "ocbk-mac-v1")`. AES-CBC alone is
  unauthenticated and malleable; `openssl enc` cannot do AEAD, so the
  sidecar is what makes tamper detection possible without breaking
  restores of earlier archives.
- `.meta`: `format=ocbk1`, cipher, KDF, `iter=600000`, and MAC algorithm.
  The PBKDF2 iteration count is not stored in the `Salted__` header, so
  restore reads it from `.meta` and never assumes a default.

Lifecycle properties:

- `verify` requires both sidecars, recomputes the MAC, decrypts with the
  recorded iteration count, and lists the tar. `restore` refuses on MAC
  failure before extracting anything.
- Legacy archives have no `.hmac` and were written with the old default
  10000 iterations. They cannot be verified; restore accepts them only
  with explicit `--allow-legacy-archive` and a warning.
- Restore hardens extraction: members are validated (no absolute paths,
  no `..` traversal, no special-file members, no escaping link targets),
  extraction goes to a staging directory with
  `--no-same-owner --no-overwrite-dir --no-same-permissions` (no `-p`, so
  archived ownership/setuid bits are not honored), targets are checked
  non-empty before any write, and `--force` is required to overwrite.
- The key file must be mode 600 (group/other access is refused), must not
  be a symlink, and must live outside the archived directories. It is
  never included in a backup and never synced. Key loss = data loss.
  Session data, when included via `BACKUP_INCLUDE_DATA=1`, can contain
  transcripts with secrets the agent read; the archive is only as safe as
  its key custody.
- Retention prunes local `.enc`/`.hmac`/`.meta` triples older than the
  retention window (default 14 days). Optional sync to a private GitHub
  repository is snapshot-based: preflight requires the repo to be private,
  each run force-pushes a fresh single-commit `backup` branch containing
  only the newest trio, and credentials flow only through the `gh`
  credential helper. Force-push un-references old snapshots but the
  provider may retain unreachable objects under its own GC policy; do not
  treat a force-push as cryptographic erasure.
- Future direction: `age` (X25519 with AEAD) is the recommended format
  for new installs because it removes the CBC-plus-sidecar construction
  entirely. The shipped format favors restoring archives produced by
  earlier tooling on the reference host.

## 7. systemd hardening rationale

The shipped `systemd/opencode-web.service` (template) carries a baseline
hardening set that does not break agent workflows:

- `EnvironmentFile=` on the mode-600 env file (secrets never inline),
  `NoNewPrivileges`, `PrivateTmp`, `ProtectKernelTunables`,
  `ProtectKernelModules`, `ProtectControlGroups`, `RestrictSUIDSGID`,
  `LockPersonality`, and `SystemCallArchitectures=native`. These reduce
  kernel/privilege-escalation surface without restricting the filesystem
  access the agent legitimately needs.
- `StartLimitIntervalSec=60` with `StartLimitBurst=5` and `RestartSec=5`:
  the reference host's broken unit restart-looped thousands of times and
  flooded logs; the burst cap fails loudly instead of spinning.
- Deliberately absent: `ProtectHome` / `ProtectSystem=strict`. The shipped
  permission model (`external_directory: allow`, project workspaces under
  the service home) would break under those directives, so they are left
  as operator options for locked-down deployments, not defaults.

The backup service and timer are minimal templates: a
oneshot running `opencode-backup backup` as the service user with
`BACKUP_DIR`, `BACKUP_KEY_FILE`, and `BACKUP_SYNC_REPO` rendered into its
environment by deploy (an empty `BACKUP_SYNC_REPO` disables sync).
`BACKUP_INCLUDE_DATA` and `BACKUP_RETENTION_DAYS` still come from the
service environment; set them through a systemd drop-in if needed, and
test a restore before relying on new hardening. On hosts installed before
this change the same variables may still arrive through a drop-in; the
rendered unit is now sufficient.

The dominant control remains `SERVICE_USER`. Hardening flags do not
contain a root-running agent whose config allows arbitrary shell and
edits; a dedicated unprivileged user, the loopback bind, and an isolated
host do. Deploy defaults `SERVICE_USER` to the invoking user, so a
`sudo` deploy produces a root service unless overridden - see the
warning in `README.md`.

## 8. Project isolation

`scripts/new-lab-project` is an organizational boundary, not a sandbox:

- Names are restricted to `^[a-z0-9][a-z0-9-]{0,39}$`; existing targets
  are refused. `PROJECTS_ROOT` must be absolute, not `/`, free of `..`
  and control characters, and never inside `/etc`, `/usr`, `/bin`, or the
  OpenCode config directory.
- Each project is its own `git init -b main` repository with a seeded
  `.gitignore` (env files, keys, archives, databases, `node_modules`,
  `.opencode/`) and launches OpenCode inside that directory, probing the
  global `--auto` flag capture-first before exec.
- The global agent still runs with `permission."*": "allow"` and the
  MCP filesystem/sqlite scopes follow the deployed `WORKSPACE_ROOT`
  (rendered from `@WORKSPACE_ROOT@`), so projects under that root share
  one trust domain. Isolation keeps workspaces, git history, and stray
  secret files tidy; it must not be relied on as a security boundary
  between mutually distrustful users.

## 9. Configuration and LAN trust boundaries

- Rendered `opencode.json` references secrets as `{env:...}`; the only
  secret-bearing file deploy writes is `opencode.env` (mode 600, loaded
  via absolute `EnvironmentFile=`). A previous rendered config is kept
  only as a mode-600 `.bak.<timestamp>.secret`; delete it after verifying
  the new install.
- `permission."*": "allow"` grants full autonomy AND disables the
  built-in `*.env` read prompt (last-match-wins rule evaluation), so the
  agent can read `opencode.env`, `service.json`, and any `.env` unprompted.
  The optional deny block in `README.md` must be declared after `"*"` and
  verified with `opencode debug agents`; it is not the shipped default.
- Environment inheritance means MCP subprocesses and agent shells share
  the service tokens. Least privilege therefore comes from token scoping
  (separate fine-grained read-only GitHub PAT; operator `gh` token kept
  out of `opencode.env`) rather than process separation.
- LAN exposure is exactly one path: browser -> Caddy `tls internal` +
  basic auth (env placeholders `{$OPENCODE_BASIC_AUTH_USER}` /
  `{$OPENCODE_BASIC_AUTH_HASH}` only, directive spelled `basicauth` on
  Caddy 2.6.2 and `basic_auth` on newer Caddy) -> `127.0.0.1:4096`.
  Port 80 only redirects. The hash lives in a mode-600 Caddy service env
  file, never in git. Firewall policy (default-deny inbound, LAN CIDR
  only for 22/80/443) is operator-owned; bootstrap `--check` reports but
  never applies it. Audit listeners regularly: 4096, 3001, and 11434 must
  stay loopback-only.

## 10. Failure modes

| Failure | Effect | Shipped mitigation / operator action |
|---|---|---|
| Unit passes `--auto` to `serve` on v2.6.6 | `ERROR Unrecognized flag: --auto in command opencode serve`; crash loop | Capability probe omits the flag unless advertised; autonomy comes from `permission."*": "allow"`; start-limit burst caps loops |
| Ollama absent | No shipped agent is affected: the catalog entry is unused. Only a manually repointed `ollama/*` agent would fail | Keep the shipped `opencode/subq-savant-1.4-free` routing, or install Ollama and pull the model |
| FreeLLMAPI down or not on 3001 | All gateway-tier agents fail | Operator starts the loopback gateway before the service; repo ships no gateway |
| `uvx`/`npx` missing or not on service `PATH` | `fetch`/`time` and npx-based MCPs fail to start | The rendered web unit ships an explicit `Environment=PATH=` line; bootstrap installs `uv` for the invoking user. Keep the shipped unit, or add the paths yourself if you run the service another way |
| Old npm fetch/time configs | npm 404 on connect | Template pins Python official packages via `uvx ...==2026.12.18` |
| Offline first start | `npx`/`uvx` pins cannot resolve; plugin install warns and continues | Pre-warm caches or deploy with network; check `opencode debug agents` for the plugin-provided `orchestrator` |
| `default_agent` unresolved | Default sessions have no orchestrator | Re-run deploy plugin installation (`PLUGIN_INSTALL=1`) with network; `orchestrator` is plugin-provided (FlowDeck), not one of the 25 agents in the JSON map |
| Wrong `WORKSPACE_ROOT` render | sqlite/filesystem MCPs point at the wrong tree (`@WORKSPACE_ROOT@/dev.db`) | Re-deploy with the intended `WORKSPACE_ROOT`; sentinel rendering is validated and placeholder-free |
| Working directory missing | Web service start can fail when changing into `WorkingDirectory` | Create `WORKSPACE_ROOT` before starting; `new-lab-project` creates its parent |
| Secret value fails charset/placeholder validation | Deploy exits before writing, value never echoed | Use a real token with allowed characters; re-export and re-run |
| Tampered or corrupt backup | MAC verification fails; restore refuses and writes nothing | Re-take a backup; investigate custody of key and archives |
| Legacy archive (no MAC, iter 10000) | `verify` refuses; `restore` requires `--allow-legacy-archive` | Explicit flag plus warning; integrity cannot be checked |
| Backup key lost or over-permissive | Lost key = unrecoverable archives; permissive key is refused at runtime | Store the key separately from archives; keep mode 600 |
| Caddy auth env missing/wrong spelling | UI auth fails or site will not validate | Use `{$OPENCODE_BASIC_AUTH_USER}` / `{$OPENCODE_BASIC_AUTH_HASH}` from a 600 env file; `basicauth` on 2.6.2, `basic_auth` on newer Caddy |
| Browser certificate warning | Caddy local CA not trusted on that client | Trust the local root CA on the client; use `https://opencode.local`, never plain HTTP for the UI |

Maintenance notes: `autoupdate` is `notify` in the template, so binary
upgrades are deliberate; after upgrading OpenCode, re-run `deploy.sh` so
the serve-flag probe re-evaluates. MCP pins inside
`config/opencode.template.json` are invisible to Dependabot and must be
refreshed manually. Verbatim copied skills may trip naive secret scanners
with their own detection patterns; judge hits in `config/skills` by
whether a value is a live credential, not by pattern alone. The shipped
`.gitignore` excludes env files, keys, archives and sidecars, databases,
`*.bak.*` backups, `service.json`, and build output.

## 11. Platforms

Reference platform: Ubuntu 24.04.5 LTS, OpenCode v2.6.6, Caddy 2.6.2
(apt spelling `basicauth`), Docker-hosted FreeLLMAPI on loopback 3001.
`bootstrap-server.sh` targets Debian/Ubuntu and exits clearly on other
operating systems in real runs. Windows use is client-only: open
`https://opencode.local` from a Windows host browser with the Caddy local
CA trusted; WSL is for terminal/SSH work, with the UI served through the
same Caddy path rather than any WSL-local shortcut.
