#!/usr/bin/env bash
# test-backup.sh — scripts/opencode-backup format, integrity, restore safety
# (task A-13, review A-34..A-38). Everything runs under one mktemp tree with
# HOME/BACKUP_DIR/BACKUP_KEY_FILE redirected per command. Crafted archives
# (tampered, traversal, legacy) replicate the documented sidecar format from
# the script header so MAC/traversal/legacy paths are exercised for real.
# Shell tracing is never enabled in this harness.
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
BK="$REPO_ROOT/scripts/opencode-backup"

TMP="$(mktemp -d)"
cleanup_tmp() {
  if [[ -n "${TMP:-}" && -d "${TMP:-}" ]]; then
    rm -rf -- "$TMP"
  fi
}
trap cleanup_tmp EXIT

fail_now() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}
mode_of() { stat -c %a -- "$1"; }

# --- Fixture HOME with a small opencode tree ---------------------------------------
H1="$TMP/home1"
BDIR="$TMP/backups"
KEY="$H1/.config/opencode-backup/backup.key"
mkdir -p -- "$H1/.config/opencode/sub/deep"
printf '%s\n' '{"agent":{}}' >"$H1/.config/opencode/opencode.json"
printf '%s\n' 'agents-doc' >"$H1/.config/opencode/AGENTS.md"
printf '%s\n' 'deep-data' >"$H1/.config/opencode/sub/deep/data.txt"
python3 - "$H1/.config/opencode/sub/blob.bin" <<'PY'
import sys
with open(sys.argv[1], "wb") as fh:
    fh.write(bytes(range(256)))
PY

# --- Backup --------------------------------------------------------------------------
if ! env HOME="$H1" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" backup >"$TMP/backup.log" 2>&1; then
  cat "$TMP/backup.log" >&2
  fail_now "backup exits 0"
fi
printf 'ok - backup exits 0\n'
grep -Eq '^backup: created ' "$TMP/backup.log" \
  || fail_now "backup output names the created archive"
ENC="$(find "$BDIR" -maxdepth 1 -type f -name 'opencode-lab-*.tar.gz.enc' -print -quit)"
[[ -n "$ENC" && -f "$ENC" ]] || fail_now "backup produced an .enc archive"
printf 'ok - backup produced %s\n' "${ENC##*/}"
[[ -f "$ENC.hmac" ]] || fail_now "backup produced .hmac sidecar"
[[ -f "$ENC.meta" ]] || fail_now "backup produced .meta sidecar"
[[ "$(mode_of "$ENC")" == 600 ]] || fail_now "archive .enc mode is 600 (got $(mode_of "$ENC"))"
[[ "$(mode_of "$ENC.hmac")" == 600 ]] || fail_now "archive .hmac mode is 600"
[[ "$(mode_of "$ENC.meta")" == 600 ]] || fail_now "archive .meta mode is 600"
grep -Fxq 'format=ocbk1' "$ENC.meta" || fail_now "meta format=ocbk1"
grep -Fxq 'cipher=aes-256-cbc' "$ENC.meta" || fail_now "meta cipher=aes-256-cbc"
grep -Fxq 'kdf=pbkdf2' "$ENC.meta" || fail_now "meta kdf=pbkdf2"
grep -Fxq 'iter=600000' "$ENC.meta" || fail_now "meta iter=600000"
grep -Fxq 'mac=hmac-sha256' "$ENC.meta" || fail_now "meta mac=hmac-sha256"
printf 'ok - sidecars present, mode 600, meta iter=600000\n'
[[ -f "$KEY" && "$(mode_of "$KEY")" == 600 ]] \
  || fail_now "backup key file exists with mode 600"

# --- Verify + list ---------------------------------------------------------------------
if ! env HOME="$H1" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" verify "$ENC" >"$TMP/verify-ok.log" 2>&1; then
  cat "$TMP/verify-ok.log" >&2
  fail_now "verify accepts a fresh backup"
fi
printf 'ok - verify accepts a fresh backup\n'
if ! env HOME="$H1" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" list >"$TMP/list.log" 2>&1; then
  fail_now "list exits 0"
fi
grep -Fq "${ENC##*/}" "$TMP/list.log" || fail_now "list shows the archive basename"
printf 'ok - list shows the archive\n'

# --- Restore round-trip into a fresh HOME ---------------------------------------------
H2="$TMP/home2"
mkdir -p -- "$H2"
if ! env HOME="$H2" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" restore "$ENC" >"$TMP/restore.log" 2>&1; then
  cat "$TMP/restore.log" >&2
  fail_now "restore into fresh HOME exits 0"
fi
printf 'ok - restore into fresh HOME exits 0\n'
diff -r "$H1/.config/opencode" "$H2/.config/opencode" >/dev/null \
  || fail_now "restore round-trip tree differs from source"
cmp -s "$H1/.config/opencode/sub/blob.bin" "$H2/.config/opencode/sub/blob.bin" \
  || fail_now "restore round-trip binary file differs"
printf 'ok - restore round-trip byte-equal (tree + binary)\n'

# --- One-byte tamper: verify fails, restore refuses, target untouched ------------------
TAMPER_DIR="$TMP/tampered"
mkdir -p -- "$TAMPER_DIR"
TENC="$TAMPER_DIR/${ENC##*/}"
cp -- "$ENC" "$ENC.hmac" "$ENC.meta" "$TAMPER_DIR/"
python3 - "$TENC" <<'PY'
import sys
path = sys.argv[1]
with open(path, "r+b") as fh:
    fh.seek(16)
    original = fh.read(1)
    fh.seek(16)
    fh.write(bytes([original[0] ^ 0xFF]))
PY
if env HOME="$H1" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" verify "$TENC" >"$TMP/verify-tamper.log" 2>&1; then
  fail_now "verify accepted a one-byte-tampered archive"
else
  printf 'ok - verify fails on one-byte tamper\n'
fi
H3="$TMP/home3"
mkdir -p -- "$H3/.config/opencode"
printf '%s\n' 'sentinel-keep' >"$H3/.config/opencode/keep.txt"
if env HOME="$H3" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" restore "$TENC" >"$TMP/restore-tamper.log" 2>&1; then
  fail_now "restore accepted a one-byte-tampered archive"
else
  printf 'ok - restore refuses one-byte tamper\n'
fi
[[ "$(cat "$H3/.config/opencode/keep.txt")" == 'sentinel-keep' ]] \
  || fail_now "tamper restore modified the pre-existing target file"
[[ ! -f "$H3/.config/opencode/opencode.json" ]] \
  || fail_now "tamper restore wrote into the target"
printf 'ok - tamper restore left target untouched\n'

# --- Traversal member archive (valid MAC) is rejected ------------------------------------
# Replicates the documented MAC derivation so the failure must come from
# member validation, not from the MAC check.
derive_mac_key() {
  local key_material
  key_material="$(cat -- "$KEY")"
  printf 'ocbk-mac-v1' | openssl dgst -sha256 -hmac "$key_material" -binary \
    | od -An -tx1 | tr -d ' \n'
}
make_sidecars() {
  local enc_file="$1" iter_value="$2" mac_key
  mac_key="$(derive_mac_key)"
  openssl dgst -sha256 -hmac "$mac_key" -binary "$enc_file" >"$enc_file.hmac"
  chmod 600 "$enc_file.hmac"
  {
    printf 'format=ocbk1\n'
    printf 'cipher=%s\n' 'aes-256-cbc'
    printf 'kdf=pbkdf2\n'
    printf 'iter=%s\n' "$iter_value"
    printf 'mac=hmac-sha256\n'
  } >"$enc_file.meta"
  chmod 600 "$enc_file.meta"
}

TRAV_TAR="$TMP/traversal.tar.gz"
python3 - "$TRAV_TAR" <<'PY'
import io
import sys
import tarfile

with tarfile.open(sys.argv[1], "w:gz") as tf:
    evil = b"evil\n"
    info = tarfile.TarInfo("../evil.txt")
    info.size = len(evil)
    tf.addfile(info, io.BytesIO(evil))
    payload = b"{}\n"
    info2 = tarfile.TarInfo(".config/opencode/opencode.json")
    info2.size = len(payload)
    tf.addfile(info2, io.BytesIO(payload))
PY
TENC2="$TMP/traversal.tar.gz.enc"
openssl enc -aes-256-cbc -pbkdf2 -salt -iter 600000 \
  -pass "file:$KEY" -in "$TRAV_TAR" -out "$TENC2"
make_sidecars "$TENC2" 600000
H4="$TMP/home4"
mkdir -p -- "$H4"
if env HOME="$H4" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" restore "$TENC2" >"$TMP/restore-trav.log" 2>&1; then
  fail_now "restore accepted a traversal-member archive"
else
  printf 'ok - traversal-member archive rejected\n'
fi
grep -Eiq 'escapes|absolute|member' "$TMP/restore-trav.log" \
  || fail_now "traversal rejection reason not reported (see restore-trav.log)"
[[ ! -e "$H4/.config/opencode/opencode.json" && ! -e "$TMP/evil.txt" ]] \
  || fail_now "traversal restore wrote into the target"
printf 'ok - traversal restore wrote nothing\n'

# --- Legacy archive: refused without flag, succeeds with warning + flag -----------------
HL_SRC="$TMP/home-legacy-src"
mkdir -p -- "$HL_SRC/.config/opencode"
printf '%s\n' 'legacy-content' >"$HL_SRC/.config/opencode/legacy.txt"
printf '%s\n' '{}' >"$HL_SRC/.config/opencode/opencode.json"
LEG_TAR="$TMP/legacy.tar.gz"
tar -czf "$LEG_TAR" -C "$HL_SRC" .config/opencode
LEG_DIR="$TMP/legacy"
mkdir -p -- "$LEG_DIR"
LEG_ENC="$LEG_DIR/legacy.tar.gz.enc"
openssl enc -aes-256-cbc -pbkdf2 -salt -iter 10000 \
  -pass "file:$KEY" -in "$LEG_TAR" -out "$LEG_ENC"
[[ ! -e "$LEG_ENC.hmac" && ! -e "$LEG_ENC.meta" ]] \
  || fail_now "legacy fixture unexpectedly has sidecars"
HL2="$TMP/home-legacy2"
mkdir -p -- "$HL2"
if env HOME="$HL2" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" restore "$LEG_ENC" >"$TMP/restore-legacy-noflag.log" 2>&1; then
  fail_now "restore accepted legacy archive without --allow-legacy-archive"
else
  printf 'ok - legacy archive refused without --allow-legacy-archive\n'
fi
[[ ! -e "$HL2/.config/opencode/legacy.txt" ]] \
  || fail_now "refused legacy restore wrote into the target"
if ! env HOME="$HL2" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" restore "$LEG_ENC" --allow-legacy-archive \
      >"$TMP/restore-legacy-flag.log" 2>&1; then
  cat "$TMP/restore-legacy-flag.log" >&2
  fail_now "legacy restore with --allow-legacy-archive exits 0"
fi
grep -Eiq 'legacy|warning' "$TMP/restore-legacy-flag.log" \
  || fail_now "legacy restore printed no warning"
cmp -s "$HL_SRC/.config/opencode/legacy.txt" "$HL2/.config/opencode/legacy.txt" \
  || fail_now "legacy restored content differs"
printf 'ok - legacy archive restores with --allow-legacy-archive + warning\n'

# --- Retention prunes backdated archives --------------------------------------------------
OLD_ENC="$BDIR/opencode-lab-20000101-000000.tar.gz.enc"
printf 'old\n' >"$OLD_ENC"
printf 'old-mac\n' >"$OLD_ENC.hmac"
printf 'old-meta\n' >"$OLD_ENC.meta"
touch -d '20 days ago' "$OLD_ENC" "$OLD_ENC.hmac" "$OLD_ENC.meta"
if ! env HOME="$H1" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" backup >"$TMP/backup2.log" 2>&1; then
  cat "$TMP/backup2.log" >&2
  fail_now "second backup (retention) exits 0"
fi
[[ ! -e "$OLD_ENC" ]] || fail_now "retention did not prune backdated .enc"
[[ ! -e "$OLD_ENC.hmac" && ! -e "$OLD_ENC.meta" ]] \
  || fail_now "retention left backdated sidecars behind"
printf 'ok - retention pruned backdated archive + sidecars\n'

# --- Group/other-readable key is refused -----------------------------------------------------
chmod 640 "$KEY"
if env HOME="$H1" BACKUP_DIR="$BDIR" BACKUP_KEY_FILE="$KEY" \
      bash "$BK" verify "$ENC" >"$TMP/verify-key640.log" 2>&1; then
  fail_now "verify ran with a mode-640 (group-readable) key"
else
  printf 'ok - mode-640 key refused\n'
fi

printf 'PASS: test-backup\n'
