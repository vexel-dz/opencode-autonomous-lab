#!/usr/bin/env bash
# run-tests.sh — aggregate test harness for the OpenCode autonomous lab.
#
# Runs bash -n over every shell script in the repo, then each tests/test-*.sh
# suite, prints an aggregate summary, and exits non-zero if anything failed
# (bash -n or any suite). All scratch work happens under one mktemp -d tree.
#
# Preflight (before any suite runs): aborts if an inherited output-root
# variable points outside the temp area, or at the live systemd directory.
# Stub PATH entries are never set here; suites that stub binaries do so only
# inside their own subshells. Inherited deploy/backup variables are cleared
# after preflight so the suites are hermetic; each suite sets its own
# per-command environment pointing into its mktemp tree.
#
# Shell tracing is never enabled in these harnesses (traced expansions would
# leak the labelled fake fixture credentials to stderr).
set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" \
  || { printf 'run-tests: cannot resolve script directory\n' >&2; exit 1; }
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)" \
  || { printf 'run-tests: cannot resolve repo root\n' >&2; exit 1; }

TMP="$(mktemp -d)" || { printf 'run-tests: mktemp failed\n' >&2; exit 1; }
cleanup_tmp() {
  if [[ -n "${TMP:-}" && -d "${TMP:-}" ]]; then
    rm -rf -- "$TMP"
  fi
}
trap cleanup_tmp EXIT

TEMP_BASE="${TMPDIR:-/tmp}"

under_tmp() {
  local candidate="$1"
  case "$candidate" in
    "$TMP"/*|"$TEMP_BASE"/*) return 0 ;;
    *) return 1 ;;
  esac
}

# --- Preflight ------------------------------------------------------------------
# Guard the live systemd directory explicitly (review A-41), then require every
# inherited output root to stay inside the temp area.
if [[ "${SYSTEMD_DIR:-}" == "/etc/systemd/system" ]]; then
  printf 'run-tests: preflight abort: SYSTEMD_DIR points at the live systemd directory\n' >&2
  exit 1
fi
for var_name in TEST_ROOT OPENCODE_HOME WORKSPACE_ROOT PREFIX SYSTEMD_DIR \
                SERVICE_WORKDIR BACKUP_DIR PROJECTS_ROOT BACKUP_KEY_FILE; do
  var_value="${!var_name:-}"
  [[ -n "$var_value" ]] || continue
  if [[ "$var_value" != /* || "$var_value" == "/" || "$var_value" == *".."* ]] \
      || ! under_tmp "$var_value"; then
    printf 'run-tests: preflight abort: %s=%s escapes the temp area\n' \
      "$var_name" "$var_value" >&2
    exit 1
  fi
done

# Hermetic suites: clear inherited roots/flags; suites set their own per command.
unset TEST_ROOT OPENCODE_HOME WORKSPACE_ROOT PREFIX SYSTEMD_DIR SERVICE_USER \
      SERVICE_WORKDIR SERVICE_PORT SERVICE_HOSTNAME OPENCODE_BIN BACKUP_DIR \
      SKIP_SYSTEMD PLUGIN_INSTALL DRY_RUN PROJECTS_ROOT BACKUP_KEY_FILE \
      BACKUP_RETENTION_DAYS BACKUP_INCLUDE_DATA BACKUP_SYNC_REPO \
      FREELLMAPI_API_KEY GITHUB_PERSONAL_ACCESS_TOKEN

FAILURES=0

# --- bash -n over every repo shell script ---------------------------------------
printf '=== bash -n ===\n'
SH_FILES=()
while IFS= read -r -d '' script_file; do
  SH_FILES+=("$script_file")
done < <(find "$REPO_ROOT" \( -path "$REPO_ROOT/.git" -prune \) -o -type f \
  \( -name '*.sh' -o -path "$REPO_ROOT/scripts/*" \) -print0)

if [[ "${#SH_FILES[@]}" -eq 0 ]]; then
  printf 'FAIL: bash -n: no shell scripts found under %s\n' "$REPO_ROOT" >&2
  FAILURES=$((FAILURES + 1))
fi
for script_file in "${SH_FILES[@]}"; do
  if bash -n -- "$script_file" 2>"$TMP/bashn.err"; then
    printf 'ok - bash -n %s\n' "${script_file#"$REPO_ROOT"/}"
  else
    printf 'FAIL - bash -n %s\n' "${script_file#"$REPO_ROOT"/}" >&2
    sed 's/^/    /' "$TMP/bashn.err" >&2
    FAILURES=$((FAILURES + 1))
  fi
done

# --- Suites ---------------------------------------------------------------------
mkdir -p -- "$TMP/logs"
SUITE_NAMES=(test-config test-deploy test-new-lab-project test-backup)
RESULTS=()
for suite_name in "${SUITE_NAMES[@]}"; do
  suite_script="$REPO_ROOT/tests/$suite_name.sh"
  suite_log="$TMP/logs/$suite_name.log"
  printf '\n=== %s ===\n' "$suite_name"
  if [[ ! -f "$suite_script" ]]; then
    printf 'FAIL: %s (missing suite script)\n' "$suite_name" >&2
    RESULTS+=("FAIL $suite_name (missing)")
    FAILURES=$((FAILURES + 1))
    continue
  fi
  bash "$suite_script" >"$suite_log" 2>&1
  suite_rc=$?
  sed 's/^/  | /' "$suite_log"
  if [[ "$suite_rc" -eq 0 ]]; then
    printf 'PASS: %s\n' "$suite_name"
    RESULTS+=("PASS $suite_name")
  else
    printf 'FAIL: %s (exit %d)\n' "$suite_name" "$suite_rc" >&2
    RESULTS+=("FAIL $suite_name (exit $suite_rc)")
    FAILURES=$((FAILURES + 1))
  fi
done

# --- Aggregate summary ------------------------------------------------------------
printf '\n=== summary ===\n'
for result_line in "${RESULTS[@]}"; do
  printf '  %s\n' "$result_line"
done
if [[ "$FAILURES" -eq 0 ]]; then
  printf 'RESULT: PASS (bash -n clean, %d/%d suites passed)\n' \
    "${#SUITE_NAMES[@]}" "${#SUITE_NAMES[@]}"
  exit 0
fi
printf 'RESULT: FAIL (%d failing check group(s))\n' "$FAILURES" >&2
exit 1
