#!/usr/bin/env bash
# deploy.sh — render and install the OpenCode autonomous lab configuration.
#
# Idempotent and fail-fast. Renders config/opencode.template.json into
# ${OPENCODE_HOME}/opencode.json with python3 (JSON load, string walk,
# sentinel replacement, JSON dump), writes ${OPENCODE_HOME}/opencode.env
# (mode 600) for systemd, copies AGENTS.md/agents/skills, installs the
# helper scripts and the systemd units, and best-effort installs plugins.
#
# Environment (all optional except the secrets):
#   OPENCODE_HOME     config dir          (default: $HOME/.config/opencode)
#   WORKSPACE_ROOT    project root        (default: $HOME/projects)
#   OPERATOR_HOME     operator home for the AGENTS.md render (default: $HOME)
#   KEYGEN_HOME       keygen install dir for AGENTS.md (default:
#                     /opt/vexel-keygen)
#   PREFIX            install prefix      (default: /usr/local; scripts go to
#                                          $PREFIX/bin, or to $PREFIX itself
#                                          when it already ends in /bin)
#   SYSTEMD_DIR                       (default: /etc/systemd/system)
#   SERVICE_USER                      (default: current user)
#   SERVICE_WORKDIR                   (default: WORKSPACE_ROOT)
#   SERVICE_PORT                      (default: 4096)
#   SERVICE_HOSTNAME                  (default: 127.0.0.1)
#   OPENCODE_BIN                      (default: opencode from PATH)
#   BACKUP_DIR                        (default: $HOME/.local/share/opencode-backups)
#   BACKUP_KEY_FILE                   (default: $HOME/.config/opencode-backup/backup.key)
#   BACKUP_SYNC_REPO                  (default: empty = no sync; owner/repo of a
#                                      private repo to snapshot-sync backups to)
#   SERVICE_PATH                      PATH for the web unit (default: standard
#                                      sbin/bin dirs, the service user's
#                                      ~/.local/bin and /snap/bin)
#   SKIP_SYSTEMD=1    install units but do not daemon-reload/enable
#   DRY_RUN=1         render to a temp dir and print the plan; writes nothing
#   TEST_ROOT=<dir>   redirect every output root under <dir> and imply
#                     SKIP_SYSTEMD=1 (full install path, zero host effects)
#   PLUGIN_INSTALL=1  install plugins even under TEST_ROOT
#   FREELLMAPI_API_KEY              required (env, or interactive prompt)
#   GITHUB_PERSONAL_ACCESS_TOKEN    env, else `gh auth token`, else prompt
#
# Secret values are never printed. Do not enable shell tracing for this
# script: traced expansions would leak secret variables to stderr.
#
# Migrating an existing install: if the installed opencode-backup.service or
# one of its drop-ins already sets a different BACKUP_KEY_FILE, this script
# warns instead of failing. Old archives can only be restored with the key
# they were written with, so export it before switching, e.g.:
#   BACKUP_KEY_FILE=/root/.opencode-backup.key ./deploy.sh
set -euo pipefail
set +x
umask 077

die() {
  printf 'deploy: error: %s\n' "$*" >&2
  exit 1
}

usage() {
  printf 'Usage: %s [--dry-run]\n' "$0" >&2
  printf 'See the header of this script for the full environment contract.\n' >&2
}

is_truthy() {
  case "${1:-}" in
    1|true|TRUE|yes|YES) return 0 ;;
    *) return 1 ;;
  esac
}

sha256_of() {
  sha256sum -- "$1" | awk '{print $1}'
}

strip_trailing_slash() {
  local -n _ref="$1"
  while [[ "$_ref" != "/" && "$_ref" == */ ]]; do
    _ref="${_ref%/}"
  done
}

validate_abs_path() {
  local name="$1" val="$2"
  [[ -n "$val" ]] || die "$name must not be empty"
  [[ "$val" == /* ]] || die "$name must be an absolute path"
  [[ "$val" != "/" ]] || die "$name must not be /"
  [[ "$val" != *".."* ]] || die "$name must not contain .."
  [[ "$val" != *'&'* ]] || die "$name contains a forbidden character: &"
  [[ "$val" != *'|'* ]] || die "$name contains a forbidden character: |"
  [[ "$val" != *'\'* ]] || die "$name contains a forbidden character: \\"
  [[ "$val" != *'"'* ]] || die "$name contains a forbidden character: \""
  [[ "$val" != *'$'* ]] || die "$name contains a forbidden character: \$"
  [[ "$val" != *'`'* ]] || die "$name contains a forbidden character: backtick"
  [[ "$val" != *'%'* ]] || die "$name contains a forbidden character: %"
  [[ "$val" != *' '* ]] || die "$name must not contain spaces"
  if [[ "$val" =~ [[:cntrl:]] ]]; then
    die "$name contains control characters"
  fi
}

validate_path_list() {
  local name="$1" val="$2" element
  local -a elements
  [[ -n "$val" ]] || die "$name must not be empty"
  [[ "$val" != :* && "$val" != *: ]] || die "$name must not start or end with :"
  IFS=':' read -r -a elements <<<"$val"
  for element in "${elements[@]}"; do
    [[ -n "$element" ]] || die "$name contains an empty element"
    [[ "$element" == /* ]] || die "$name element must be an absolute path: $element"
    [[ "$element" != *' '* ]] || die "$name element must not contain spaces: $element"
    if [[ "$element" =~ [[:cntrl:]] ]]; then
      die "$name contains control characters"
    fi
  done
}

validate_secret() {
  local name="$1" val="$2" lower
  [[ -n "$val" ]] || die "$name is required but empty"
  if ! [[ "$val" =~ ^[A-Za-z0-9._~+/=:@-]+$ ]]; then
    die "$name contains forbidden characters (allowed: A-Za-z0-9 . _ ~ + / = : @ -)"
  fi
  lower="$(printf '%s' "$val" | tr '[:upper:]' '[:lower:]')"
  case "$lower" in
    changeme|change-me|placeholder|replace-me|replaceme|your-api-key|your_api_key|\
    your-key|your_key|your-token|your_token|example|sample|todo|none|null|\
    xxx|xxxx|xxxxx|your-*|your_*)
      die "$name looks like a placeholder value; set a real secret"
      ;;
  esac
}

render_json() {
  local template="$1" workspace="$2" out="$3"
  python3 - "$template" "$workspace" "$out" <<'PY'
import json
import os
import re
import sys

src, workspace, dst = sys.argv[1], sys.argv[2], sys.argv[3]

with open(src, encoding="utf-8") as fh:
    data = json.load(fh)

def walk(value):
    if isinstance(value, str):
        return value.replace("@WORKSPACE_ROOT@", workspace)
    if isinstance(value, list):
        return [walk(item) for item in value]
    if isinstance(value, dict):
        return {walk(k): walk(v) for k, v in value.items()}
    return value

rendered = walk(data)
text = json.dumps(rendered, indent=2) + "\n"

if re.search(r"@[A-Z_]+@", text):
    print("deploy: error: rendered config still contains a @PLACEHOLDER@", file=sys.stderr)
    sys.exit(1)

secret_patterns = [
    r"gho_[A-Za-z0-9]{20,}",
    r"ghp_[A-Za-z0-9]{20,}",
    r"ghs_[A-Za-z0-9]{20,}",
    r"github_pat_[A-Za-z0-9_]{20,}",
    r"freellmapi-[a-f0-9]{20,}",
    r"sk-[A-Za-z0-9]{20,}",
    r"AKIA[0-9A-Z]{16}",
    r"xox[baprs]-",
    r"AIza[0-9A-Za-z_-]{35}",
    r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.",
    r"-----BEGIN [A-Z ]*PRIVATE KEY-----",
]
for pattern in secret_patterns:
    if re.search(pattern, text):
        print("deploy: error: rendered config matched a secret pattern; refusing to install", file=sys.stderr)
        sys.exit(1)

with open(dst, "w", encoding="utf-8") as fh:
    fh.write(text)
os.chmod(dst, 0o600)
PY
}

render_unit() {
  local template="$1" out="$2"
  shift 2
  python3 - "$template" "$out" "$@" <<'PY'
import os
import re
import sys

src, dst = sys.argv[1], sys.argv[2]
replacements = {}
for pair in sys.argv[3:]:
    key, _, value = pair.partition("=")
    replacements[key] = value

with open(src, encoding="utf-8") as fh:
    text = fh.read()
for key, value in replacements.items():
    text = text.replace(key, value)

if re.search(r"@[A-Z_]+@", text):
    print("deploy: error: rendered unit still contains a @PLACEHOLDER@", file=sys.stderr)
    sys.exit(1)

with open(dst, "w", encoding="utf-8") as fh:
    fh.write(text)
os.chmod(dst, 0o644)
PY
}

render_agents_md() {
  local src="$SCRIPT_DIR/config/AGENTS.md"
  local dst="$OPENCODE_HOME/AGENTS.md"
  local tmp rc=0
  tmp="$(mktemp "$OPENCODE_HOME/.AGENTS.md.XXXXXX")" \
    || die "cannot create a temp file for AGENTS.md in $OPENCODE_HOME"
  python3 - "$src" "$tmp" "$OPERATOR_HOME" "$KEYGEN_HOME" <<'PY' || rc=$?
import re
import sys

src, dst, operator_home, keygen_home = sys.argv[1:5]

with open(src, encoding="utf-8") as fh:
    text = fh.read()

text = text.replace("@WORKSPACE_ROOT@", operator_home)
text = text.replace("<KEYGEN_HOME>", keygen_home)

if re.search(r"@[A-Z_]+@|<[A-Z_]+>", text):
    print("deploy: error: rendered AGENTS.md still contains a placeholder", file=sys.stderr)
    sys.exit(1)

with open(dst, "w", encoding="utf-8") as fh:
    fh.write(text)
PY
  if (( rc != 0 )); then
    rm -f -- "$tmp"
    die "cannot render config/AGENTS.md"
  fi
  chmod 644 "$tmp"
  mv -f -- "$tmp" "$dst"
}

copy_config_assets() {
  if [[ -f "$SCRIPT_DIR/config/AGENTS.md" ]]; then
    render_agents_md
  else
    printf 'deploy: warning: config/AGENTS.md not found in repo; skipping\n' >&2
  fi
  if [[ -d "$SCRIPT_DIR/config/agents" ]]; then
    mkdir -p -- "$OPENCODE_HOME/agents"
    cp -a -- "$SCRIPT_DIR/config/agents/." "$OPENCODE_HOME/agents/"
    # Templates are repo-only seeds; never deploy them into the live agents dir.
    rm -f -- "$OPENCODE_HOME/agents/"*.template.md
  else
    printf 'deploy: warning: config/agents/ not found in repo; skipping\n' >&2
  fi
  if [[ -d "$SCRIPT_DIR/config/skills" ]]; then
    mkdir -p -- "$OPENCODE_HOME/skills"
    cp -a -- "$SCRIPT_DIR/config/skills/." "$OPENCODE_HOME/skills/"
  else
    printf 'deploy: warning: config/skills/ not found in repo; skipping\n' >&2
  fi
  # Existing memory/, dcp.jsonc and opencode-mem.jsonc under OPENCODE_HOME are
  # deliberately never touched or deleted by deploy.
}

install_plugins() {
  local pkg
  for pkg in "@dv.nghiem/flowdeck" "opencode-mem"; do
    if [[ -x "$OPENCODE_BIN" ]] && "$OPENCODE_BIN" plugin install "$pkg" >/dev/null 2>&1; then
      printf 'deploy: plugin installed: %s\n' "$pkg"
      continue
    fi
    if command -v npm >/dev/null 2>&1 \
        && npm --prefix "$OPENCODE_HOME" install --no-save "$pkg" >/dev/null 2>&1; then
      printf 'deploy: plugin installed via npm fallback: %s\n' "$pkg"
      continue
    fi
    printf 'deploy: warning: plugin %s could not be installed (offline?); continuing\n' "$pkg" >&2
  done
}

# Warn (never fail) when an already-installed unit or drop-in points the backup
# at a different key file: archives written with the old key need it to restore.
warn_if_backup_key_changes() {
  local existing="" line file
  if [[ -f "$SYSTEMD_DIR/opencode-backup.service" ]]; then
    line="$(grep -E '^Environment=BACKUP_KEY_FILE=' "$SYSTEMD_DIR/opencode-backup.service" | tail -n 1 || true)"
    if [[ -n "$line" ]]; then
      existing="${line#Environment=BACKUP_KEY_FILE=}"
    fi
  fi
  if [[ -d "$SYSTEMD_DIR/opencode-backup.service.d" ]]; then
    for file in "$SYSTEMD_DIR"/opencode-backup.service.d/*.conf; do
      [[ -f "$file" ]] || continue
      line="$(grep -E '^Environment=BACKUP_KEY_FILE=' "$file" | tail -n 1 || true)"
      if [[ -n "$line" ]]; then
        existing="${line#Environment=BACKUP_KEY_FILE=}"
      fi
    done
  fi
  case "$existing" in
    \"*\"|\'*\') existing="${existing:1:${#existing}-2}" ;;
  esac
  if [[ -n "$existing" && "$existing" != "$BACKUP_KEY_FILE" ]]; then
    printf 'deploy: warning: installed systemd config uses BACKUP_KEY_FILE=%s, now rendering %s\n' \
      "$existing" "$BACKUP_KEY_FILE" >&2
    printf 'deploy: warning: archives written with the old key can only be restored with it\n' >&2
    printf 'deploy: warning: to keep them restorable, re-run with BACKUP_KEY_FILE=%s\n' "$existing" >&2
  fi
}

maybe_chown_secret_files() {
  local target_json="$OPENCODE_HOME/opencode.json"
  local target_env="$OPENCODE_HOME/opencode.env"
  [[ -f "$target_json" && -f "$target_env" ]] || return 0
  chmod 600 "$target_json" "$target_env" || true
  if [[ "$SERVICE_USER" == "$CURRENT_USER" ]]; then
    return 0
  fi
  if ! id "$SERVICE_USER" >/dev/null 2>&1; then
    printf 'deploy: warning: SERVICE_USER %s does not exist; skipping chown\n' "$SERVICE_USER" >&2
    return 0
  fi
  if chown "$SERVICE_USER" "$target_json" "$target_env" 2>/dev/null; then
    # Let the service user traverse the config directory to reach its files.
    chmod 711 "$OPENCODE_HOME" || true
  else
    printf 'deploy: warning: could not chown config files to %s\n' "$SERVICE_USER" >&2
  fi
}

print_summary() {
  local mode_label=""
  if [[ "$DRY_RUN" -eq 1 ]]; then
    mode_label=" (dry-run)"
  elif [[ -n "$TEST_ROOT" ]]; then
    mode_label=" (test root)"
  fi
  printf 'deploy: complete%s\n' "$mode_label"
  printf '  OPENCODE_HOME=%s\n' "$OPENCODE_HOME"
  printf '  WORKSPACE_ROOT=%s\n' "$WORKSPACE_ROOT"
  printf '  SERVICE_USER=%s SERVICE_HOSTNAME=%s SERVICE_PORT=%s\n' \
    "$SERVICE_USER" "$SERVICE_HOSTNAME" "$SERVICE_PORT"
  printf '  FREELLMAPI_API_KEY=set (masked)\n'
  printf '  GITHUB_PERSONAL_ACCESS_TOKEN=set (masked)\n'
  printf '  opencode.json: %s (mode 600, sha256:%s)\n' "$JSON_STATUS" "${RENDERED_HASH:0:12}"
  printf '  opencode.env: %s (mode 600, sha256:%s)\n' "$ENV_STATUS" "${ENV_HASH:0:12}"
  printf '  scripts: %s (%s)\n' "$SCRIPT_STATUS" "$BIN_DIR"
  printf '  systemd units: %s (%s)\n' "$SYSTEMD_STATUS" "$SYSTEMD_DIR"
  printf '  plugins: %s\n' "$PLUGIN_STATUS"
}

cleanup_temps() {
  if [[ -n "${TEMP_RENDER:-}" && -e "${TEMP_RENDER:-}" ]]; then
    rm -f -- "$TEMP_RENDER"
  fi
  if [[ -n "${TEMP_ENV:-}" && -e "${TEMP_ENV:-}" ]]; then
    rm -f -- "$TEMP_ENV"
  fi
  if [[ -n "${TEMP_UNITDIR:-}" && -d "${TEMP_UNITDIR:-}" ]]; then
    rm -rf -- "$TEMP_UNITDIR"
  fi
  if [[ -n "${TEMP_PROBE_DIR:-}" && -d "${TEMP_PROBE_DIR:-}" ]]; then
    rm -rf -- "$TEMP_PROBE_DIR"
  fi
}
trap cleanup_temps EXIT
TEMP_RENDER=""
TEMP_ENV=""
TEMP_UNITDIR=""
TEMP_PROBE_DIR=""

# --- Argument parsing -----------------------------------------------------------
DRY_RUN="${DRY_RUN:-0}"
if is_truthy "$DRY_RUN"; then
  DRY_RUN=1
fi
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; die "unknown argument: $arg" ;;
  esac
done

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" \
  || die "cannot resolve script directory"

CURRENT_USER="$(id -un)"
HOME_DIR="${HOME:-}"
if [[ -z "$HOME_DIR" ]]; then
  HOME_DIR="$(getent passwd "$CURRENT_USER" 2>/dev/null | cut -d: -f6 || true)"
fi
[[ -n "$HOME_DIR" ]] || die "cannot determine home directory"

# --- Configuration defaults -------------------------------------------------------
OPENCODE_HOME="${OPENCODE_HOME:-$HOME_DIR/.config/opencode}"
WORKSPACE_ROOT="${WORKSPACE_ROOT:-$HOME_DIR/projects}"
# @WORKSPACE_ROOT@ in config/AGENTS.md denotes the operator home (the parent
# of projects/ and .vexel-secrets/), not the MCP workspace root.
OPERATOR_HOME="${OPERATOR_HOME:-$HOME_DIR}"
KEYGEN_HOME="${KEYGEN_HOME:-/opt/vexel-keygen}"
PREFIX="${PREFIX:-/usr/local}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
SERVICE_USER="${SERVICE_USER:-$CURRENT_USER}"
# Home directory of the user the units run as (falls back to the caller's).
USER_HOME="$(getent passwd "$SERVICE_USER" 2>/dev/null | cut -d: -f6 || true)"
[[ -n "$USER_HOME" ]] || USER_HOME="$HOME_DIR"
SERVICE_PATH="${SERVICE_PATH:-/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${USER_HOME}/.local/bin:/snap/bin}"
SERVICE_PORT="${SERVICE_PORT:-4096}"
SERVICE_HOSTNAME="${SERVICE_HOSTNAME:-127.0.0.1}"
BACKUP_DIR="${BACKUP_DIR:-}"
BACKUP_KEY_FILE="${BACKUP_KEY_FILE:-$HOME_DIR/.config/opencode-backup/backup.key}"
BACKUP_SYNC_REPO="${BACKUP_SYNC_REPO:-}"
TEST_ROOT="${TEST_ROOT:-}"
SKIP_SYSTEMD="${SKIP_SYSTEMD:-0}"
PLUGIN_INSTALL="${PLUGIN_INSTALL:-0}"

if [[ -n "$TEST_ROOT" ]]; then
  strip_trailing_slash TEST_ROOT
  validate_abs_path "TEST_ROOT" "$TEST_ROOT"
  OPENCODE_HOME="$TEST_ROOT/.config/opencode"
  PREFIX="$TEST_ROOT/bin"
  SYSTEMD_DIR="$TEST_ROOT/systemd"
  WORKSPACE_ROOT="$TEST_ROOT/projects"
  SKIP_SYSTEMD=1
  if [[ -z "$BACKUP_DIR" ]]; then
    BACKUP_DIR="$TEST_ROOT/backups"
  fi
fi
if [[ -z "$BACKUP_DIR" ]]; then
  BACKUP_DIR="$HOME_DIR/.local/share/opencode-backups"
fi
SERVICE_WORKDIR="${SERVICE_WORKDIR:-$WORKSPACE_ROOT}"

if [[ -n "${OPENCODE_BIN:-}" ]]; then
  if [[ "$OPENCODE_BIN" != /* ]]; then
    resolved_bin="$(command -v "$OPENCODE_BIN" || true)"
    if [[ -n "$resolved_bin" ]]; then
      OPENCODE_BIN="$resolved_bin"
    fi
  fi
else
  OPENCODE_BIN="$(command -v opencode || true)"
  [[ -n "$OPENCODE_BIN" ]] || OPENCODE_BIN="/usr/local/bin/opencode"
fi
if [[ "$OPENCODE_BIN" != /* ]]; then
  OPENCODE_BIN="$PWD/${OPENCODE_BIN#./}"
fi

strip_trailing_slash OPENCODE_HOME
strip_trailing_slash WORKSPACE_ROOT
strip_trailing_slash PREFIX
strip_trailing_slash SYSTEMD_DIR
strip_trailing_slash SERVICE_WORKDIR
strip_trailing_slash BACKUP_DIR
strip_trailing_slash OPENCODE_BIN

validate_abs_path "OPENCODE_HOME" "$OPENCODE_HOME"
validate_abs_path "WORKSPACE_ROOT" "$WORKSPACE_ROOT"
validate_abs_path "PREFIX" "$PREFIX"
validate_abs_path "SYSTEMD_DIR" "$SYSTEMD_DIR"
validate_abs_path "SERVICE_WORKDIR" "$SERVICE_WORKDIR"
validate_abs_path "BACKUP_DIR" "$BACKUP_DIR"
validate_abs_path "OPENCODE_BIN" "$OPENCODE_BIN"
validate_abs_path "BACKUP_KEY_FILE" "$BACKUP_KEY_FILE"
validate_path_list "SERVICE_PATH" "$SERVICE_PATH"
[[ "$BACKUP_SYNC_REPO" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?$ ]] \
  || die "BACKUP_SYNC_REPO must be empty or of the form owner/repo"

[[ "$SERVICE_USER" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]] \
  || die "SERVICE_USER contains forbidden characters"
[[ "$SERVICE_PORT" =~ ^[0-9]+$ ]] || die "SERVICE_PORT must be a number"
SERVICE_PORT=$((10#$SERVICE_PORT))
if (( SERVICE_PORT < 1 || SERVICE_PORT > 65535 )); then
  die "SERVICE_PORT must be between 1 and 65535"
fi
[[ "$SERVICE_HOSTNAME" =~ ^[A-Za-z0-9._:-]+$ ]] \
  || die "SERVICE_HOSTNAME contains forbidden characters"
[[ "$SERVICE_HOSTNAME" != *".."* ]] || die "SERVICE_HOSTNAME must not contain .."

if [[ "$PREFIX" == */bin ]]; then
  BIN_DIR="$PREFIX"
else
  BIN_DIR="$PREFIX/bin"
fi
BACKUP_BIN="$BIN_DIR/opencode-backup"

TEMPLATE_JSON="$SCRIPT_DIR/config/opencode.template.json"
[[ -f "$TEMPLATE_JSON" ]] || die "config template not found: $TEMPLATE_JSON"
command -v python3 >/dev/null 2>&1 || die "python3 is required but was not found in PATH"

# --- Secrets (never echoed) -------------------------------------------------------
FREELLMAPI_API_KEY="${FREELLMAPI_API_KEY:-}"
if [[ -z "$FREELLMAPI_API_KEY" && -t 0 ]]; then
  IFS= read -rs -p "FREELLMAPI_API_KEY: " FREELLMAPI_API_KEY || true
  printf '\n' >&2
fi
validate_secret "FREELLMAPI_API_KEY" "$FREELLMAPI_API_KEY"

GITHUB_PERSONAL_ACCESS_TOKEN="${GITHUB_PERSONAL_ACCESS_TOKEN:-}"
if [[ -z "$GITHUB_PERSONAL_ACCESS_TOKEN" ]] && command -v gh >/dev/null 2>&1; then
  GITHUB_PERSONAL_ACCESS_TOKEN="$(gh auth token 2>/dev/null || true)"
fi
if [[ -z "$GITHUB_PERSONAL_ACCESS_TOKEN" && -t 0 ]]; then
  IFS= read -rs -p "GITHUB_PERSONAL_ACCESS_TOKEN: " GITHUB_PERSONAL_ACCESS_TOKEN || true
  printf '\n' >&2
fi
validate_secret "GITHUB_PERSONAL_ACCESS_TOKEN" "$GITHUB_PERSONAL_ACCESS_TOKEN"

# --- --auto capability probe (capture first, anchored; review B-07) ----------
# The current opencode binary does not advertise a global --auto flag, so the
# rendered unit normally omits it; probing keeps both branches correct if a
# future binary adds it.
AUTO_FLAG=""
if [[ -x "$OPENCODE_BIN" ]]; then
  # Probe with an isolated HOME so the binary's own logging/state cannot
  # write into the caller's HOME (keeps --dry-run truly side-effect free).
  TEMP_PROBE_DIR="$(mktemp -d)"
  help_text="$(HOME="$TEMP_PROBE_DIR" XDG_CONFIG_HOME="$TEMP_PROBE_DIR/.config" XDG_DATA_HOME="$TEMP_PROBE_DIR/.local/share" "$OPENCODE_BIN" serve --help 2>&1 || true)"
  rm -rf -- "$TEMP_PROBE_DIR"
  TEMP_PROBE_DIR=""
  if grep -Eq '^[[:space:]]+--auto([[:space:]]|,|$)' <<<"$help_text"; then
    AUTO_FLAG=" --auto"
  fi
else
  printf 'deploy: warning: opencode binary not found at %s; rendering unit without optional flags\n' "$OPENCODE_BIN" >&2
fi

# --- Render into temp files -----------------------------------------------------
TEMP_UNITDIR="$(mktemp -d)"
if [[ "$DRY_RUN" -eq 1 ]]; then
  TEMP_RENDER="$(mktemp)"
  TEMP_ENV="$(mktemp)"
else
  mkdir -p -- "$OPENCODE_HOME"
  chmod 755 "$OPENCODE_HOME" || true
  TEMP_RENDER="$(mktemp "$OPENCODE_HOME/.opencode.render.XXXXXX")"
  TEMP_ENV="$(mktemp "$OPENCODE_HOME/.opencode.env.XXXXXX")"
fi

render_json "$TEMPLATE_JSON" "$WORKSPACE_ROOT" "$TEMP_RENDER"
RENDERED_HASH="$(sha256_of "$TEMP_RENDER")"

{
  printf '%s=%s\n' "FREELLMAPI_API_KEY" "$FREELLMAPI_API_KEY"
  printf '%s=%s\n' "GITHUB_PERSONAL_ACCESS_TOKEN" "$GITHUB_PERSONAL_ACCESS_TOKEN"
} > "$TEMP_ENV"
chmod 600 "$TEMP_ENV"
ENV_HASH="$(sha256_of "$TEMP_ENV")"

render_unit "$SCRIPT_DIR/systemd/opencode-web.service" "$TEMP_UNITDIR/opencode-web.service" \
  "@SERVICE_USER@=$SERVICE_USER" \
  "@OPENCODE_HOME@=$OPENCODE_HOME" \
  "@SERVICE_WORKDIR@=$SERVICE_WORKDIR" \
  "@OPENCODE_BIN@=$OPENCODE_BIN" \
  "@PORT@=$SERVICE_PORT" \
  "@HOSTNAME@=$SERVICE_HOSTNAME" \
  "@AUTO_FLAG@=$AUTO_FLAG" \
  "@PREFIX@=$PREFIX" \
  "@BACKUP_BIN@=$BACKUP_BIN" \
  "@BACKUP_DIR@=$BACKUP_DIR" \
  "@SERVICE_PATH@=$SERVICE_PATH" \
  "@BACKUP_KEY_FILE@=$BACKUP_KEY_FILE" \
  "@BACKUP_SYNC_REPO@=$BACKUP_SYNC_REPO"
render_unit "$SCRIPT_DIR/systemd/opencode-backup.service" "$TEMP_UNITDIR/opencode-backup.service" \
  "@SERVICE_USER@=$SERVICE_USER" \
  "@OPENCODE_HOME@=$OPENCODE_HOME" \
  "@SERVICE_WORKDIR@=$SERVICE_WORKDIR" \
  "@OPENCODE_BIN@=$OPENCODE_BIN" \
  "@PORT@=$SERVICE_PORT" \
  "@HOSTNAME@=$SERVICE_HOSTNAME" \
  "@AUTO_FLAG@=$AUTO_FLAG" \
  "@PREFIX@=$PREFIX" \
  "@BACKUP_BIN@=$BACKUP_BIN" \
  "@BACKUP_DIR@=$BACKUP_DIR" \
  "@SERVICE_PATH@=$SERVICE_PATH" \
  "@BACKUP_KEY_FILE@=$BACKUP_KEY_FILE" \
  "@BACKUP_SYNC_REPO@=$BACKUP_SYNC_REPO"
render_unit "$SCRIPT_DIR/systemd/opencode-backup.timer" "$TEMP_UNITDIR/opencode-backup.timer" \
  "@SERVICE_USER@=$SERVICE_USER" \
  "@OPENCODE_HOME@=$OPENCODE_HOME" \
  "@SERVICE_WORKDIR@=$SERVICE_WORKDIR" \
  "@OPENCODE_BIN@=$OPENCODE_BIN" \
  "@PORT@=$SERVICE_PORT" \
  "@HOSTNAME@=$SERVICE_HOSTNAME" \
  "@AUTO_FLAG@=$AUTO_FLAG" \
  "@PREFIX@=$PREFIX" \
  "@BACKUP_BIN@=$BACKUP_BIN" \
  "@BACKUP_DIR@=$BACKUP_DIR" \
  "@SERVICE_PATH@=$SERVICE_PATH" \
  "@BACKUP_KEY_FILE@=$BACKUP_KEY_FILE" \
  "@BACKUP_SYNC_REPO@=$BACKUP_SYNC_REPO"

warn_if_backup_key_changes

# --- Dry run: plan only, nothing written to any target -------------------------
if [[ "$DRY_RUN" -eq 1 ]]; then
  JSON_STATUS="would install"
  ENV_STATUS="would install"
  SCRIPT_STATUS="would install"
  SYSTEMD_STATUS="would install (activation skipped)"
  PLUGIN_STATUS="skipped (dry-run)"
  printf 'deploy: dry-run plan (nothing will be written)\n'
  printf '  would install: %s/opencode.json (mode 600, sha256:%s)\n' "$OPENCODE_HOME" "${RENDERED_HASH:0:12}"
  printf '  would install: %s/opencode.env (mode 600, sha256:%s)\n' "$OPENCODE_HOME" "${ENV_HASH:0:12}"
  printf '  would copy: AGENTS.md, agents/, skills/ into %s\n' "$OPENCODE_HOME"
  printf '  would install scripts: %s/new-lab-project, %s/opencode-backup (mode 755)\n' "$BIN_DIR" "$BIN_DIR"
  printf '  would install units: %s/opencode-web.service, %s/opencode-backup.service, %s/opencode-backup.timer\n' \
    "$SYSTEMD_DIR" "$SYSTEMD_DIR" "$SYSTEMD_DIR"
  if [[ -n "$AUTO_FLAG" ]]; then
    printf '  probe: serve --help advertises the global auto flag; unit would include it\n'
  else
    printf '  probe: serve --help does not advertise the global auto flag; unit would omit it\n'
  fi
  print_summary
  exit 0
fi

# --- Install rendered config ------------------------------------------------------
target_json="$OPENCODE_HOME/opencode.json"
if [[ -f "$target_json" ]]; then
  existing_hash="$(sha256_of "$target_json")"
  if [[ "$existing_hash" == "$RENDERED_HASH" ]]; then
    chmod 600 "$target_json" || true
    JSON_STATUS="unchanged"
  else
    backup_path="$target_json.bak.$(date +%Y%m%d-%H%M%S).secret"
    install -m 600 -- "$target_json" "$backup_path"
    printf 'deploy: previous opencode.json backed up (mode 600, contains secrets): %s\n' "$backup_path"
    install -m 600 -- "$TEMP_RENDER" "$target_json"
    JSON_STATUS="installed"
  fi
else
  install -m 600 -- "$TEMP_RENDER" "$target_json"
  JSON_STATUS="installed"
fi

target_env="$OPENCODE_HOME/opencode.env"
if [[ -f "$target_env" ]]; then
  existing_env_hash="$(sha256_of "$target_env")"
  if [[ "$existing_env_hash" == "$ENV_HASH" ]]; then
    chmod 600 "$target_env" || true
    ENV_STATUS="unchanged"
  else
    install -m 600 -- "$TEMP_ENV" "$target_env"
    ENV_STATUS="installed"
  fi
else
  install -m 600 -- "$TEMP_ENV" "$target_env"
  ENV_STATUS="installed"
fi

copy_config_assets
maybe_chown_secret_files

# --- Plugins (best-effort; skipped under TEST_ROOT unless requested) ----------
if is_truthy "$PLUGIN_INSTALL"; then
  install_plugins
  PLUGIN_STATUS="installed (best-effort)"
elif [[ -n "$TEST_ROOT" ]]; then
  PLUGIN_STATUS="skipped (test root; set PLUGIN_INSTALL=1 to force)"
else
  install_plugins
  PLUGIN_STATUS="installed (best-effort)"
fi

# --- Scripts ----------------------------------------------------------------------
install -d -m 755 -- "$BIN_DIR"
for script_name in new-lab-project opencode-backup; do
  [[ -f "$SCRIPT_DIR/scripts/$script_name" ]] \
    || die "repo script not found: $SCRIPT_DIR/scripts/$script_name"
  install -m 755 -- "$SCRIPT_DIR/scripts/$script_name" "$BIN_DIR/$script_name"
done
SCRIPT_STATUS="installed"

# --- Systemd units ------------------------------------------------------------------
install -d -m 755 -- "$SYSTEMD_DIR"
install -m 644 -- "$TEMP_UNITDIR/opencode-web.service" "$SYSTEMD_DIR/opencode-web.service"
install -m 644 -- "$TEMP_UNITDIR/opencode-backup.service" "$SYSTEMD_DIR/opencode-backup.service"
install -m 644 -- "$TEMP_UNITDIR/opencode-backup.timer" "$SYSTEMD_DIR/opencode-backup.timer"

if is_truthy "$SKIP_SYSTEMD"; then
  SYSTEMD_STATUS="installed (activation skipped)"
elif command -v systemctl >/dev/null 2>&1; then
  systemctl daemon-reload
  systemctl enable opencode-web.service opencode-backup.timer
  systemctl restart opencode-web.service
  SYSTEMD_STATUS="installed and enabled"
else
  SYSTEMD_STATUS="installed (systemctl not found; activation skipped)"
fi

print_summary
