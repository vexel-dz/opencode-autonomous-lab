#!/usr/bin/env bash
# test-deploy.sh — deploy.sh behaviour in temp TEST_ROOTs only (task A-09,
# A-09b, A-10, A-11, A-14, A-22..A-30).
#
# Every run uses TEST_ROOT (or fully redirected OPENCODE_HOME/PREFIX/
# SYSTEMD_DIR) under one mktemp tree, SKIP_SYSTEMD semantics via TEST_ROOT,
# and stub opencode binaries only inside per-command environments. Nothing
# writes to the live OpenCode home, /etc/systemd, or any bin directory.
# Fixture credentials below are labelled fakes (charset-valid, not real).
# Shell tracing is never enabled in this harness.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
DEPLOY="$REPO_ROOT/deploy.sh"

TMP="$(mktemp -d)"
cleanup_tmp() {
  if [[ -n "${TMP:-}" && -d "${TMP:-}" ]]; then
    rm -rf -- "$TMP"
  fi
}
trap cleanup_tmp EXIT

# Preflight: refuse to run against live roots (review A-41).
[[ "${SYSTEMD_DIR:-}" != "/etc/systemd/system" ]] \
  || { printf 'FAIL: SYSTEMD_DIR points at the live systemd directory; refusing\n' >&2; exit 1; }

FAILURES=0
record_fail() {
  printf 'FAIL: %s\n' "$*" >&2
  FAILURES=$((FAILURES + 1))
}
fail_now() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
check() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then
    printf 'ok - %s\n' "$label"
  else
    record_fail "$label"
  fi
}
check_absent() {
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then
    record_fail "$label"
  else
    printf 'ok - %s\n' "$label"
  fi
}
mode_of() { stat -c %a -- "$1"; }
owner_of() { stat -c %U -- "$1"; }

# Fake fixture credentials (NOT real secrets; labelled for scanners/humans).
FREE_DUMMY='dummy-key-for-test-0001'
GH_DUMMY='dummy-gh-token-0002'

HOME_T="$TMP/home"
mkdir -p -- "$HOME_T"
# Distinct from the TEST_ROOT-forced WORKSPACE_ROOT ($ROOT1/projects): the
# constitution's @WORKSPACE_ROOT@ denotes the operator home, not the MCP root.
OP_HOME_T="$TMP/op-home"
KEYGEN_T="$TMP/keygen-home"
ROOT1="$TMP/root1"
OC1="$ROOT1/.config/opencode"
JSON1="$OC1/opencode.json"
ENV1="$OC1/opencode.env"
AGENTS1="$OC1/AGENTS.md"
UNIT1="$ROOT1/systemd/opencode-web.service"

# --- Success run into TEST_ROOT ---------------------------------------------------
if ! env HOME="$HOME_T" TEST_ROOT="$ROOT1" \
      OPERATOR_HOME="$OP_HOME_T" KEYGEN_HOME="$KEYGEN_T" \
      FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
      bash "$DEPLOY" >"$TMP/deploy1.out" 2>"$TMP/deploy1.err"; then
  cat "$TMP/deploy1.out" "$TMP/deploy1.err" >&2
  fail_now "initial TEST_ROOT deploy failed"
fi
printf 'ok - initial TEST_ROOT deploy exits 0\n'
[[ -f "$JSON1" ]] || fail_now "rendered opencode.json missing after deploy"
[[ -f "$ENV1" ]] || fail_now "opencode.env missing after deploy"
[[ -f "$UNIT1" ]] || fail_now "rendered opencode-web.service missing after deploy"
check "deployed agents include advisor.md" test -f "$OC1/agents/advisor.md"
deployed_agent_count="$(find "$OC1/agents" -maxdepth 1 -type f -name '*.md' | wc -l)"
if [[ "$deployed_agent_count" -eq 17 ]]; then
  printf 'ok - deployed agents count is 17\n'
else
  record_fail "deployed agents count is 17 (got $deployed_agent_count)"
fi
for retired_agent in ceo-autopilot ceo-board cto-advisor venture-strategist \
    market-analyst finance-pricing legal-compliance product-designer \
    growth-marketer sales-closer customer-success; do
  check_absent "deployed agents exclude retired $retired_agent.md" \
    test -e "$OC1/agents/$retired_agent.md"
done
check_absent "deployed agents exclude COMPANY_PULSE.template.md" test -e "$OC1/agents/COMPANY_PULSE.template.md"
check_absent "fresh root has no COMPANY_PULSE.md" test -e "$OC1/agents/COMPANY_PULSE.md"

check "deployed AGENTS.md exists" test -f "$AGENTS1"
check "deployed AGENTS.md mode 644" test "$(mode_of "$AGENTS1")" = 644
check "deployed AGENTS.md preserves the trailing newline" \
  test "$(tail -c 1 -- "$AGENTS1" | od -An -t u1 | tr -d ' \n')" = 10
check "deployed AGENTS.md contains \$OPERATOR_HOME/projects" \
  grep -Fq -- "$OP_HOME_T/projects" "$AGENTS1"
check "deployed AGENTS.md contains \$KEYGEN_HOME" \
  grep -Fq -- "$KEYGEN_T" "$AGENTS1"
check_absent "deployed AGENTS.md contains no @WORKSPACE_ROOT@" \
  grep -Fq '@WORKSPACE_ROOT@' "$AGENTS1"
check_absent "deployed AGENTS.md contains no <KEYGEN_HOME>" \
  grep -Fq '<KEYGEN_HOME>' "$AGENTS1"

check "rendered opencode.json parses as JSON" \
  python3 -m json.tool "$JSON1"
check "rendered opencode.json mode 600" test "$(mode_of "$JSON1")" = 600
check "opencode.env mode 600" test "$(mode_of "$ENV1")" = 600
check_absent "rendered opencode.json has no @PLACEHOLDER@ sentinel" \
  grep -Eq '@[A-Z_]+@' "$JSON1"
check "rendered opencode.json contains {env:FREELLMAPI_API_KEY}" \
  grep -Fq '{env:FREELLMAPI_API_KEY}' "$JSON1"
check "rendered opencode.json contains {env:GITHUB_PERSONAL_ACCESS_TOKEN}" \
  grep -Fq '{env:GITHUB_PERSONAL_ACCESS_TOKEN}' "$JSON1"
check_absent "rendered opencode.json contains no fake freellmapi value" \
  grep -Fq "$FREE_DUMMY" "$JSON1"
check_absent "rendered opencode.json contains no fake github value" \
  grep -Fq "$GH_DUMMY" "$JSON1"

COMBINED1="$TMP/deploy1.combined"
cat "$TMP/deploy1.out" "$TMP/deploy1.err" >"$COMBINED1"
check_absent "deploy stdout+stderr has no fake freellmapi value" \
  grep -Fq "$FREE_DUMMY" "$COMBINED1"
check_absent "deploy stdout+stderr has no fake github value" \
  grep -Fq "$GH_DUMMY" "$COMBINED1"
check_absent "deploy stdout+stderr has no 12-char prefix of freellmapi value" \
  grep -Fq "${FREE_DUMMY:0:12}" "$COMBINED1"
check_absent "deploy stdout+stderr has no 12-char prefix of github value" \
  grep -Fq "${GH_DUMMY:0:12}" "$COMBINED1"

check "rendered unit binds --hostname 127.0.0.1" \
  grep -Fq -- '--hostname 127.0.0.1' "$UNIT1"
check_absent "rendered unit has no --cors flag" \
  grep -Fq -- '--cors' "$UNIT1"
check "rendered unit EnvironmentFile is the absolute TEST_ROOT env path" \
  grep -Fq "EnvironmentFile=$OC1/opencode.env" "$UNIT1"
check_absent "rendered unit has no inline Environment= KEY/TOKEN/SECRET" \
  grep -Eq '^Environment=.*(KEY|TOKEN|SECRET)' "$UNIT1"
check_absent "rendered units have no @PLACEHOLDER@" \
  grep -Eq '@[A-Z_]+@' "$ROOT1/systemd/opencode-web.service" "$ROOT1/systemd/opencode-backup.service" "$ROOT1/systemd/opencode-backup.timer"

# The unit Environment= KEY/TOKEN/SECRET scan above stays scoped to the web unit:
# the backup unit legitimately carries BACKUP_KEY_FILE (a path, not a secret).
check "rendered web unit has an absolute Environment=PATH=" \
  grep -Eq '^Environment=PATH=/.+' "$UNIT1"
check_absent "rendered web unit has no @SERVICE_PATH@ placeholder" \
  grep -Fq '@SERVICE_PATH@' "$UNIT1"

UNIT_BACKUP1="$ROOT1/systemd/opencode-backup.service"
backup_key_value="$(sed -n 's/^Environment=BACKUP_KEY_FILE=//p' "$UNIT_BACKUP1" | head -n1)"
check "rendered backup unit BACKUP_KEY_FILE is absolute ($backup_key_value)" \
  test "${backup_key_value:0:1}" = "/"

backup_sync_value="$(sed -n 's/^Environment=BACKUP_SYNC_REPO=//p' "$UNIT_BACKUP1" | head -n1)"
if [[ "$backup_sync_value" =~ ^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?$ ]]; then
  printf 'ok - rendered backup unit BACKUP_SYNC_REPO is empty or owner/repo (%s)\n' "${backup_sync_value:-<empty>}"
else
  record_fail "rendered backup unit BACKUP_SYNC_REPO is empty or owner/repo (got '$backup_sync_value')"
fi

if command -v systemd-analyze >/dev/null 2>&1; then
  if systemd-analyze verify "$UNIT1" \
        "$ROOT1/systemd/opencode-backup.service" \
        "$ROOT1/systemd/opencode-backup.timer" >"$TMP/verify.log" 2>&1; then
    printf 'ok - systemd-analyze verify rendered units (rc 0)\n'
  else
    record_fail "systemd-analyze verify rendered units (rc != 0)"
    sed 's/^/    /' "$TMP/verify.log" >&2
  fi
else
  printf 'SKIP: systemd-analyze not installed; unit verify skipped\n'
fi

# --- Idempotency: second run byte-identical ---------------------------------------
cp -- "$JSON1" "$TMP/first.json"
cp -- "$AGENTS1" "$TMP/first-AGENTS.md"
ENV_HASH1="$(sha256sum -- "$ENV1" | awk '{print $1}')"
if ! env HOME="$HOME_T" TEST_ROOT="$ROOT1" \
      OPERATOR_HOME="$OP_HOME_T" KEYGEN_HOME="$KEYGEN_T" \
      FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
      bash "$DEPLOY" >"$TMP/deploy2.out" 2>"$TMP/deploy2.err"; then
  cat "$TMP/deploy2.out" "$TMP/deploy2.err" >&2
  record_fail "second TEST_ROOT deploy exits 0"
else
  printf 'ok - second TEST_ROOT deploy exits 0\n'
  check "second run opencode.json byte-identical" cmp -s "$TMP/first.json" "$JSON1"
  check "second run AGENTS.md byte-identical" cmp -s "$TMP/first-AGENTS.md" "$AGENTS1"
  ENV_HASH2="$(sha256sum -- "$ENV1" | awk '{print $1}')"
  check "second run opencode.env hash identical" test "$ENV_HASH2" = "$ENV_HASH1"
fi

# --- Redeploy with changed config writes a mode-600 .bak.*.secret ------------------
printf '%s\n' '{"tampered-marker":true}' >"$JSON1"
chmod 600 "$JSON1"
if ! env HOME="$HOME_T" TEST_ROOT="$ROOT1" \
      FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
      bash "$DEPLOY" >"$TMP/deploy3.out" 2>"$TMP/deploy3.err"; then
  cat "$TMP/deploy3.out" "$TMP/deploy3.err" >&2
  record_fail "redeploy after local edit exits 0"
else
  BAK_FILE="$(find "$OC1" -maxdepth 1 -type f -name 'opencode.json.bak.*.secret' -print -quit)"
  if [[ -n "$BAK_FILE" ]]; then
    printf 'ok - redeploy wrote backup %s\n' "${BAK_FILE##*/}"
    check "backup .bak.*.secret mode 600" test "$(mode_of "$BAK_FILE")" = 600
    check "backup .bak.*.secret holds previous content" \
      grep -Fq 'tampered-marker' "$BAK_FILE"
  else
    record_fail "redeploy wrote a .bak.*.secret backup"
  fi
fi

# --- Dry run: --dry-run flag writes zero files ---------------------------------------
DRY_FLAG_ROOT="$TMP/dry-flag-root"
mkdir -p -- "$DRY_FLAG_ROOT"
if env HOME="$HOME_T" TEST_ROOT="$DRY_FLAG_ROOT" \
      FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
      bash "$DEPLOY" --dry-run >"$TMP/dry-flag.log" 2>&1 \
    && [[ -z "$(find "$DRY_FLAG_ROOT" -mindepth 1 -print -quit)" ]]; then
  printf 'ok - deploy --dry-run creates zero files under fresh TEST_ROOT\n'
else
  record_fail "deploy --dry-run creates zero files under fresh TEST_ROOT"
  sed 's/^/    /' "$TMP/dry-flag.log" >&2
fi

# --- Dry run: DRY_RUN=1 env must also write zero files (A-09b) ------------------------
DRY_ENV_ROOT="$TMP/dry-env-root"
mkdir -p -- "$DRY_ENV_ROOT"
if env HOME="$HOME_T" TEST_ROOT="$DRY_ENV_ROOT" DRY_RUN=1 \
      FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
      bash "$DEPLOY" >"$TMP/dry-env.log" 2>&1 \
    && [[ -z "$(find "$DRY_ENV_ROOT" -mindepth 1 -print -quit)" ]]; then
  printf 'ok - DRY_RUN=1 creates zero files under fresh TEST_ROOT\n'
else
  record_fail "DRY_RUN=1 creates zero files under fresh TEST_ROOT"
  sed 's/^/    /' "$TMP/dry-env.log" >&2
  printf '    files under dry TEST_ROOT: %s\n' \
    "$(find "$DRY_ENV_ROOT" -mindepth 1 | wc -l)" >&2
fi

# --- Rejections: nonzero exit, offending value never echoed (A-22/A-25) ---------------
expect_reject() {
  local label="$1" needle="$2"; shift 2
  local out="$TMP/reject-$label.log"
  if env "$@" bash "$DEPLOY" >"$out" 2>&1; then
    record_fail "$label: deploy unexpectedly succeeded"
    return 0
  fi
  if [[ -n "$needle" ]] && grep -Fq -- "$needle" "$out"; then
    record_fail "$label: offending value echoed in deploy output"
    sed 's/^/    /' "$out" >&2
  else
    printf 'ok - %s rejected (nonzero, value not echoed)\n' "$label"
  fi
}

expect_reject "newline-secret" "secret-value" \
  "HOME=$HOME_T" "TEST_ROOT=$TMP/rej-newline" \
  "FREELLMAPI_API_KEY=$(printf 'bad\nsecret-value')" \
  "GITHUB_PERSONAL_ACCESS_TOKEN=$GH_DUMMY"
expect_reject "dollar-secret" 'bad$secretvalue' \
  "HOME=$HOME_T" "TEST_ROOT=$TMP/rej-dollar" \
  'FREELLMAPI_API_KEY=bad$secretvalue' \
  "GITHUB_PERSONAL_ACCESS_TOKEN=$GH_DUMMY"
expect_reject "placeholder-secret" 'your-api-key' \
  "HOME=$HOME_T" "TEST_ROOT=$TMP/rej-placeholder" \
  'FREELLMAPI_API_KEY=your-api-key' \
  "GITHUB_PERSONAL_ACCESS_TOKEN=$GH_DUMMY"
ws_case=0
for ws_bad_suffix in '&bad' '%bad' '|bad'; do
  ws_case=$((ws_case + 1))
  ws_bad="$TMP/ws$ws_bad_suffix"
  expect_reject "workspace-root-$ws_case" "$ws_bad" \
    "HOME=$HOME_T" "OPENCODE_HOME=$TMP/oc-ws$ws_case" \
    "WORKSPACE_ROOT=$ws_bad" "PREFIX=$TMP/pfx-ws$ws_case" \
    "SYSTEMD_DIR=$TMP/sys-ws$ws_case" "SKIP_SYSTEMD=1" \
    "FREELLMAPI_API_KEY=$FREE_DUMMY" "GITHUB_PERSONAL_ACCESS_TOKEN=$GH_DUMMY"
done

# --- Capability probe: --auto both branches with stub opencode (A-28) -----------------
STUB_WITH="$TMP/stub-with/opencode"
STUB_WITHOUT="$TMP/stub-without/opencode"
mkdir -p -- "$TMP/stub-with" "$TMP/stub-without"
cat >"$STUB_WITH" <<'EOS'
#!/usr/bin/env bash
if [[ "${1:-}" == "serve" && "${2:-}" == "--help" ]]; then
  printf '%s\n' 'Usage: opencode serve [options]' '      --auto   enable zero-prompt mode' '      --port   port number'
  exit 0
fi
exit 0
EOS
cat >"$STUB_WITHOUT" <<'EOS'
#!/usr/bin/env bash
if [[ "${1:-}" == "serve" && "${2:-}" == "--help" ]]; then
  printf '%s\n' 'Usage: opencode serve [options]' '      --port   port number' 'note: see the global --auto documentation'
  exit 0
fi
exit 0
EOS
chmod 755 "$STUB_WITH" "$STUB_WITHOUT"

ROOT_AUTO="$TMP/root-auto-with"
if env HOME="$HOME_T" TEST_ROOT="$ROOT_AUTO" OPENCODE_BIN="$STUB_WITH" \
      FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
      bash "$DEPLOY" >"$TMP/auto-with.log" 2>&1; then
  check "stub serve --help WITH anchored --auto renders unit WITH --auto" \
    grep -Eq 'serve .*--auto' "$ROOT_AUTO/systemd/opencode-web.service"
else
  record_fail "deploy with stub-with opencode exits 0"
  sed 's/^/    /' "$TMP/auto-with.log" >&2
fi
ROOT_NOAUTO="$TMP/root-auto-without"
if env HOME="$HOME_T" TEST_ROOT="$ROOT_NOAUTO" OPENCODE_BIN="$STUB_WITHOUT" \
      FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
      bash "$DEPLOY" >"$TMP/auto-without.log" 2>&1; then
  check_absent "stub serve --help WITHOUT --auto renders unit WITHOUT --auto" \
    grep -Eq 'serve .*--auto' "$ROOT_NOAUTO/systemd/opencode-web.service"
else
  record_fail "deploy with stub-without opencode exits 0"
  sed 's/^/    /' "$TMP/auto-without.log" >&2
fi

# --- Ownership when SERVICE_USER differs (A-27) ---------------------------------------
if [[ "$(id -u)" -eq 0 ]] && id nobody >/dev/null 2>&1; then
  ROOT_NOBODY="$TMP/root-nobody"
  if env HOME="$HOME_T" TEST_ROOT="$ROOT_NOBODY" SERVICE_USER=nobody \
        FREELLMAPI_API_KEY="$FREE_DUMMY" GITHUB_PERSONAL_ACCESS_TOKEN="$GH_DUMMY" \
        bash "$DEPLOY" >"$TMP/nobody.log" 2>&1; then
    printf 'ok - SERVICE_USER=nobody deploy exits 0\n'
    check "SERVICE_USER=nobody opencode.json owned by nobody" \
      test "$(owner_of "$ROOT_NOBODY/.config/opencode/opencode.json")" = nobody
    check "SERVICE_USER=nobody opencode.json mode 600" \
      test "$(mode_of "$ROOT_NOBODY/.config/opencode/opencode.json")" = 600
    check "SERVICE_USER=nobody opencode.env owned by nobody" \
      test "$(owner_of "$ROOT_NOBODY/.config/opencode/opencode.env")" = nobody
    check "SERVICE_USER=nobody opencode.env mode 600" \
      test "$(mode_of "$ROOT_NOBODY/.config/opencode/opencode.env")" = 600
  else
    record_fail "SERVICE_USER=nobody deploy exits 0"
    sed 's/^/    /' "$TMP/nobody.log" >&2
  fi
else
  printf 'SKIP: SERVICE_USER=nobody ownership check (needs uid 0 and a nobody user)\n'
fi

if [[ "$FAILURES" -gt 0 ]]; then
  printf 'FAIL: test-deploy (%d failure(s))\n' "$FAILURES" >&2
  exit 1
fi
printf 'PASS: test-deploy\n'
