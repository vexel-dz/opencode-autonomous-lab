#!/usr/bin/env bash
# test-new-lab-project.sh — scripts/new-lab-project validation + creation
# (task A-12, review R-13). Everything runs under one mktemp tree with
# PROJECTS_ROOT redirected; the stub opencode lives on PATH only inside the
# launch subshell. Shell tracing is never enabled in this harness.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
NL="$REPO_ROOT/scripts/new-lab-project"

TMP="$(mktemp -d)"
cleanup_tmp() {
  if [[ -n "${TMP:-}" && -d "${TMP:-}" ]]; then
    rm -rf -- "$TMP"
  fi
}
trap cleanup_tmp EXIT

HOME_T="$TMP/home"
PROOT="$TMP/projects"
mkdir -p -- "$HOME_T" "$PROOT"

FAILURES=0
record_fail() {
  printf 'FAIL: %s\n' "$*" >&2
  FAILURES=$((FAILURES + 1))
}

# Runs new-lab-project in a subshell with redirected HOME/PROJECTS_ROOT.
invoke_nl() {
  local proot="$1"; shift
  (
    export HOME="$HOME_T"
    export PROJECTS_ROOT="$proot"
    bash "$NL" "$@" >"$TMP/nl.log" 2>&1
  )
}

expect_reject_name() {
  local label="$1"; shift
  if invoke_nl "$PROOT" "$@"; then
    record_fail "$label: new-lab-project unexpectedly succeeded"
  else
    printf 'ok - %s rejected (nonzero)\n' "$label"
  fi
}

# --- Invalid names ---------------------------------------------------------------
expect_reject_name "uppercase name" Demo
expect_reject_name "parent-traversal name" '../x'
expect_reject_name "empty name" ''
LONG_NAME="$(printf 'a%.0s' $(seq 1 41))"
expect_reject_name "41-char name" "$LONG_NAME"

# PROJECTS_ROOT=/ must be refused and must create nothing at the fs root.
ROOT_PROBE_NAME='rootcase1'
if invoke_nl "/" "$ROOT_PROBE_NAME"; then
  record_fail "PROJECTS_ROOT=/ unexpectedly succeeded"
else
  printf 'ok - PROJECTS_ROOT=/ rejected (nonzero)\n'
fi
if [[ -e "/$ROOT_PROBE_NAME" ]]; then
  record_fail "PROJECTS_ROOT=/ created /$ROOT_PROBE_NAME"
  rm -rf -- "/$ROOT_PROBE_NAME"
else
  printf 'ok - PROJECTS_ROOT=/ created nothing\n'
fi

# --- Valid creation with --no-launch ------------------------------------------------
if invoke_nl "$PROOT" demo1 --no-launch; then
  printf 'ok - valid --no-launch creation exits 0\n'
else
  record_fail "valid --no-launch creation exits 0"
  sed 's/^/    /' "$TMP/nl.log" >&2
fi
if [[ -d "$PROOT/demo1/.opencode" ]]; then
  printf 'ok - valid project has .opencode directory\n'
else
  record_fail "valid project has .opencode directory"
fi
if [[ -d "$PROOT/demo1/.git" ]] \
    && [[ "$(git -C "$PROOT/demo1" rev-parse --is-inside-work-tree 2>/dev/null)" == "true" ]]; then
  printf 'ok - valid project is a git work tree\n'
else
  record_fail "valid project is a git work tree"
fi
if [[ "$(git -C "$PROOT/demo1" symbolic-ref --short HEAD 2>/dev/null)" == "main" ]]; then
  printf 'ok - valid project branch is main\n'
else
  record_fail "valid project branch is main"
fi

# --- Duplicate rejection --------------------------------------------------------------
expect_reject_name "duplicate name" demo1 --no-launch

# --- Stub-opencode launch path exits 0 --------------------------------------------------
STUB_DIR="$TMP/stub-bin"
mkdir -p -- "$STUB_DIR"
cat >"$STUB_DIR/opencode" <<'EOS'
#!/usr/bin/env bash
# Stub opencode: --help prints usage without the global auto flag; any
# launch invocation exits 0. Placed on PATH only inside the test subshell.
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  printf '%s\n' 'Usage: opencode [options] [command]' '  --port   port number'
  exit 0
fi
exit 0
EOS
chmod 755 "$STUB_DIR/opencode"
if (
  export HOME="$HOME_T"
  export PROJECTS_ROOT="$PROOT"
  export PATH="$STUB_DIR:$PATH"
  bash "$NL" demo2 >"$TMP/nl-launch.log" 2>&1
); then
  printf 'ok - stub-opencode launch exits 0\n'
else
  record_fail "stub-opencode launch exits 0"
  sed 's/^/    /' "$TMP/nl-launch.log" >&2
fi
if [[ -d "$PROOT/demo2/.opencode" ]]; then
  printf 'ok - launched project has .opencode directory\n'
else
  record_fail "launched project has .opencode directory"
fi

if [[ "$FAILURES" -gt 0 ]]; then
  printf 'FAIL: test-new-lab-project (%d failure(s))\n' "$FAILURES" >&2
  exit 1
fi
printf 'PASS: test-new-lab-project\n'
