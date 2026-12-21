#!/usr/bin/env bash
# bootstrap-server.sh — provision a Debian/Ubuntu host for the OpenCode
# autonomous lab. Idempotent: every component is checked before install.
#
# Usage:
#   sudo ./bootstrap-server.sh            # install everything (idempotent)
#   ./bootstrap-server.sh --check         # print planned actions + read-only
#                                         # firewall/listener report; mutate nothing
#   ./bootstrap-server.sh --dry-run       # same as --check
#
# Safety: never enable `set -x` in this script — it must never print secrets.
# No secrets are handled here at all.
set -euo pipefail

DRY_RUN=0
case "${1:-}" in
  --check|--dry-run) DRY_RUN=1 ;;
  -h|--help)
    echo "Usage: sudo $0 [--check|--dry-run]"
    echo "  (no flag)   install all components idempotently"
    echo "  --check     print planned actions + ufw/ss report, mutate nothing"
    echo "  --dry-run   alias for --check"
    exit 0
    ;;
  "") ;;
  *)
    echo "ERROR: unknown argument: $1" >&2
    echo "Usage: sudo $0 [--check|--dry-run]" >&2
    exit 2
    ;;
esac

log()  { printf '%s\n' "$*"; }
warn() { printf 'WARN: %s\n' "$*" >&2; }

ain() { printf '%s' "$1"; }

# run_cmd CMD... — execute, or in dry-run mode only print the planned command.
run_cmd() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '[dry-run] would run:'
    printf ' %q' "$@"
    printf '\n'
  else
    log "==> $*"
    "$@"
  fi
}

# ---------------------------------------------------------------------------
# OS + privilege guards
# ---------------------------------------------------------------------------
# shellcheck disable=SC1091
. /etc/os-release 2>/dev/null || true
OS_ID="${ID:-unknown}"
OS_PRETTY="${PRETTY_NAME:-unknown}"
case "$OS_ID" in
  debian|ubuntu) ;;
  *)
    if [ "$DRY_RUN" -eq 1 ]; then
      warn "unsupported OS '$OS_PRETTY' (ID=$OS_ID): this script targets Debian/Ubuntu only"
    else
      echo "ERROR: unsupported OS '$OS_PRETTY' (ID=$OS_ID)." >&2
      echo "This bootstrap supports Debian/Ubuntu only. Install the listed" >&2
      echo "packages with your distro's package manager, then re-run." >&2
      exit 1
    fi
    ;;
esac
log "OS: $OS_PRETTY (ID=$OS_ID)"

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
    log "Not running as root; using sudo for privileged steps."
  elif [ "$DRY_RUN" -eq 1 ]; then
    warn "not root and sudo unavailable; --check/--dry-run is read-only and continues"
  else
    echo "ERROR: must run as root or with sudo available." >&2
    exit 1
  fi
fi

# ---------------------------------------------------------------------------
# Read-only report (--check / --dry-run): firewall + listeners, never mutates
# ---------------------------------------------------------------------------
report_firewall_and_listeners() {
  log ""
  log "--- Firewall report (read-only) ---"
  if command -v ufw >/dev/null 2>&1; then
    ufw status verbose || warn "ufw status failed (may need root)"
  else
    log "ufw: not installed. Recommended LAN-only policy:"
    log "  sudo ufw default deny incoming"
    log "  sudo ufw default allow outgoing"
    log "  sudo ufw allow from <LAN-CIDR> to any port 22 proto tcp"
    log "  sudo ufw allow from <LAN-CIDR> to any port 443 proto tcp"
    log "  sudo ufw allow from <LAN-CIDR> to any port 80 proto tcp"
    log "  sudo ufw enable"
  fi
  log ""
  log "--- Listening sockets (read-only: ss -ltnp) ---"
  if command -v ss >/dev/null 2>&1; then
    ss -ltnp 2>/dev/null || ss -ltn || warn "ss failed"
  else
    log "ss: not installed (install iproute2)"
  fi
  log ""
  log "Audit note: OpenCode serve must stay on 127.0.0.1:4096 behind the"
  log "Caddy LAN proxy. Never expose 4096 on a public interface."
}

if [ "$DRY_RUN" -eq 1 ]; then
  report_firewall_and_listeners
  log ""
  log "--- Planned actions (dry-run: nothing will be mutated) ---"
fi

# ---------------------------------------------------------------------------
# apt helpers (idempotent; apt-get update runs at most once, never in dry-run)
# ---------------------------------------------------------------------------
APT_UPDATED=0
apt_update_once() {
  if [ "$APT_UPDATED" -eq 1 ]; then
    return 0
  fi
  APT_UPDATED=1
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would run: apt-get update"
  else
    $SUDO apt-get update
  fi
}

# apt_install PKG... — install only packages not already present.
apt_install() {
  local missing=() pkg status
  for pkg in "$@"; do
    status="$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)"
    case "$status" in
      *"install ok installed"*) log "present (apt): $pkg" ;;
      *) missing+=("$pkg") ;;
    esac
  done
  if [ "${#missing[@]}" -eq 0 ]; then
    return 0
  fi
  apt_update_once
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would run: apt-get install -y ${missing[*]}"
  else
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y "${missing[@]}"
  fi
}

enable_service() {
  local unit="$1"
  if ! command -v systemctl >/dev/null 2>&1; then
    warn "systemctl unavailable; skipping enable for $unit"
    return 0
  fi
  run_cmd $SUDO systemctl enable --now "$unit"
}

# ---------------------------------------------------------------------------
# Base packages
# ---------------------------------------------------------------------------
apt_install ca-certificates curl gnupg git iproute2

# ---------------------------------------------------------------------------
# Node.js 22 LTS (NodeSource apt repository, signed-by keyring)
# ---------------------------------------------------------------------------
node_major() {
  command -v node >/dev/null 2>&1 && node -v 2>/dev/null | sed -n 's/^v\([0-9][0-9]*\)\..*/\1/p' || true
}
if [ "$(node_major)" = "22" ]; then
  log "present: Node.js $(node -v)"
else
  log "installing Node.js 22 LTS via NodeSource repository"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would add NodeSource apt repo (node_22.x, signed-by keyring) and: apt-get install -y nodejs"
  else
    $SUDO install -d -m 0755 /etc/apt/keyrings
    curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
      | $SUDO gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg
    echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" \
      | $SUDO tee /etc/apt/sources.list.d/nodesource.list >/dev/null
    APT_UPDATED=0
    apt_update_once
    DEBIAN_FRONTEND=noninteractive $SUDO apt-get install -y nodejs
  fi
fi

# ---------------------------------------------------------------------------
# pnpm (via corepack), TypeScript + tsx (global npm)
# ---------------------------------------------------------------------------
if command -v pnpm >/dev/null 2>&1; then
  log "present: pnpm ($(pnpm --version 2>/dev/null || ain '?'))"
else
  run_cmd corepack enable
  run_cmd corepack prepare pnpm@latest --activate
fi

if command -v tsc >/dev/null 2>&1 && command -v tsx >/dev/null 2>&1; then
  log "present: typescript + tsx"
else
  run_cmd npm install -g typescript tsx
fi

# ---------------------------------------------------------------------------
# Python 3 + venv/pip, and uv/uvx (astral installer; provides uvx for the
# fetch/time MCP servers). The uv installer is the official astral.sh
# installer; it is skipped entirely when uv is already present.
# ---------------------------------------------------------------------------
apt_install python3 python3-venv python3-pip

if command -v uv >/dev/null 2>&1 && command -v uvx >/dev/null 2>&1; then
  log "present: uv ($(uv --version 2>/dev/null || ain '?')), uvx"
else
  log "installing uv (astral installer) for uvx support"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would run: curl -LsSf https://astral.sh/uv/install.sh | sh  (installs ~/.local/bin/uv, ~/.local/bin/uvx)"
  else
    tmp_uv_installer="$(mktemp)"
    # shellcheck disable=SC2064
    trap 'rm -f "$tmp_uv_installer"' EXIT
    curl -LsSf https://astral.sh/uv/install.sh -o "$tmp_uv_installer"
    sh "$tmp_uv_installer"
    rm -f "$tmp_uv_installer"
    trap - EXIT
    log "uv installed to ~/.local/bin — ensure it is on PATH for the opencode service"
  fi
fi

# ---------------------------------------------------------------------------
# Go, sqlite3, PostgreSQL, Redis
# ---------------------------------------------------------------------------
apt_install golang-go
apt_install sqlite3
apt_install postgresql
enable_service postgresql
apt_install redis-server
enable_service redis-server

# ---------------------------------------------------------------------------
# Docker + Compose plugin
# ---------------------------------------------------------------------------
apt_install docker.io
if [ "$DRY_RUN" -eq 1 ]; then
  log "[dry-run] would ensure Docker Compose v2 plugin (docker compose version check, then package install if missing)"
else
  if ! docker compose version >/dev/null 2>&1; then
    if apt-cache show docker-compose-v2 >/dev/null 2>&1; then
      apt_install docker-compose-v2
    elif apt-cache show docker-compose-plugin >/dev/null 2>&1; then
      apt_install docker-compose-plugin
    else
      apt_install docker-compose
    fi
  else
    log "present: docker compose ($(docker compose version --short 2>/dev/null || ain '?'))"
  fi
fi
enable_service docker

# ---------------------------------------------------------------------------
# Caddy, Avahi (mDNS for opencode.local), GitHub CLI
# ---------------------------------------------------------------------------
apt_install caddy
enable_service caddy
apt_install avahi-daemon
enable_service avahi-daemon
apt_install gh

# ---------------------------------------------------------------------------
# OpenCode CLI (global npm). Pinned to 2.6.6: that is the version verified on
# the reference host, where `opencode serve --auto` is rejected (serve has no
# --auto flag; zero-prompt comes from permission config, not the CLI flag).
# ---------------------------------------------------------------------------
if command -v opencode >/dev/null 2>&1; then
  log "present: opencode ($(opencode --version 2>/dev/null || ain '?'))"
else
  run_cmd npm install -g @opencode/cli@2.6.6
fi

# ---------------------------------------------------------------------------
# Playwright Chromium + OS dependencies (browser for the playwright MCP).
# `playwright install --with-deps chromium` is idempotent: it downloads the
# browser only when absent and installs any missing OS libraries.
# ---------------------------------------------------------------------------
if command -v playwright >/dev/null 2>&1; then
  log "present: playwright CLI ($(playwright --version 2>/dev/null || ain '?'))"
  run_cmd playwright install --with-deps chromium
else
  run_cmd npm install -g playwright
  run_cmd playwright install --with-deps chromium
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
log ""
if [ "$DRY_RUN" -eq 1 ]; then
  log "Dry-run complete: no files, packages, or services were changed."
else
  log "Bootstrap complete. Next: export FREELLMAPI_API_KEY (and optionally"
  log "GITHUB_PERSONAL_ACCESS_TOKEN), then run ./deploy.sh."
  log "Reminder: keep 4096 on 127.0.0.1 behind Caddy; firewall LAN-only (ufw)."
fi
