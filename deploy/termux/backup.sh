#!/data/data/com.termux/files/usr/bin/bash
# Nightly PingMe backup on the Moto server (run by cron at 03:00).
#
# 1. Dump the database and restore it into a scratch database to prove the
#    dump is usable, comparing row counts with the live database.
# 2. Bundle the dump with the server's config and secrets.
# 3. Encrypt the bundle with age. The phone only has the public half of the
#    key (backup-recipient.txt); only the PC can decrypt.
# 4. Keep 7 daily, 4 weekly (Sunday) and 3 monthly (1st) copies.
# 5. Copy to Google Drive if an rclone remote called "gdrive" exists. Only
#    the encrypted .tar.age files are ever sent.
#    Copy only, never sync: a wiped phone must not wipe the Drive copies.
#
# Nothing unencrypted is left on disk. Safe to run by hand.
set -Eeuo pipefail
# Never wait for a password prompt (cron has no terminal).
export PGCONNECT_TIMEOUT=10
pg() { "$@" -w; }

H=$HOME/pingme
OUT=$H/backups
LOG=$H/logs/backup.log
RECIPIENT=$H/backup-recipient.txt
STAMP=$(date +%F)
NAME=pingme-$STAMP.tar.age
mkdir -p "$OUT/daily" "$OUT/weekly" "$OUT/monthly" "$H/logs"

log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
fail() { trap - ERR; log "FAILED: $*"; echo "backup failed: $*" >&2; exit 1; }
trap 'fail "line $LINENO"' ERR

[ -s "$RECIPIENT" ] || fail "no backup-recipient.txt"
exec 9> "$H/.backup.lock"
flock -n 9 || fail "another backup is running"

WORK=$(mktemp -d "$TMPDIR/pingme-backup.XXXXXX")
cleanup() { rm -rf "$WORK"; PGPASSWORD=$(cat "$H/.pg_super_pw") pg dropdb -h 127.0.0.1 -U postgres --if-exists pingme_restore_check 2>/dev/null || true; }
trap cleanup EXIT

# --- 1. dump and prove it restores -------------------------------------------
COUNTS="select (select count(*) from users)||' '||(select count(*) from conversations)||' '||(select count(*) from messages)||' '||(select count(*) from calls)"
mkdir -p "$WORK/pingme/config"
PGPASSWORD=$(cat "$H/.pg_app_pw") pg pg_dump -h 127.0.0.1 -U pingme -Fc -f "$WORK/pingme/pingme_db.dump" pingme_db
live=$(PGPASSWORD=$(cat "$H/.pg_app_pw") pg psql -h 127.0.0.1 -U pingme -d pingme_db -tAc "$COUNTS")

export PGPASSWORD PGCONNECT_TIMEOUT=10
PGPASSWORD=$(cat "$H/.pg_super_pw")
pg dropdb -h 127.0.0.1 -U postgres --if-exists pingme_restore_check
pg createdb -h 127.0.0.1 -U postgres pingme_restore_check
pg pg_restore -h 127.0.0.1 -U postgres -d pingme_restore_check --no-owner --exit-on-error "$WORK/pingme/pingme_db.dump"
restored=$(pg psql -h 127.0.0.1 -U postgres -d pingme_restore_check -tAc "$COUNTS")
pg dropdb -h 127.0.0.1 -U postgres pingme_restore_check
unset PGPASSWORD
# Messages can arrive between the dump and the count, so the restored copy
# may be a little behind, never ahead, and users must match exactly.
read -r lu lc lm lk <<< "$live"
read -r ru rc rm_ rk <<< "$restored"
[ "$ru" = "$lu" ] && [ "$rc" -le "$lc" ] && [ "$rm_" -le "$lm" ] && [ "$rk" -le "$lk" ] && [ "$rm_" -gt 0 ] \
  || fail "restore check: live=$live restored=$restored"

# --- 2. config and secrets ----------------------------------------------------
cp "$H/backend/.env" "$WORK/pingme/config/backend.env"
cp -r "$H/secrets" "$WORK/pingme/config/secrets"
cp "$H/.pg_app_pw" "$H/.pg_super_pw" "$H/start.sh" "$WORK/pingme/config/"
crontab -l > "$WORK/pingme/config/crontab.txt" 2>/dev/null || true
# Tailscale node state: restoring it brings the same public address back.
tar -C "$H" --exclude=tailscaled.sock -cf "$WORK/pingme/config/ts-state.tar" ts-state
( cd "$H/backend" && ./../venv/bin/python -m alembic current 2>/dev/null | tail -1 ) > "$WORK/pingme/migration.txt" || true
echo "rows (users conversations messages calls): $restored" > "$WORK/pingme/README.txt"
echo "made $(date '+%F %T %Z') on $(hostname)" >> "$WORK/pingme/README.txt"

# --- 3. encrypt -----------------------------------------------------------------
tar -C "$WORK" -cf - pingme | age -R "$RECIPIENT" -o "$OUT/daily/$NAME.part"
mv "$OUT/daily/$NAME.part" "$OUT/daily/$NAME"
if [ "$(date +%u)" = 7 ]; then cp "$OUT/daily/$NAME" "$OUT/weekly/$NAME"; fi
if [ "$(date +%d)" = 01 ]; then cp "$OUT/daily/$NAME" "$OUT/monthly/$NAME"; fi

# --- 4. retention ---------------------------------------------------------------
prune() { find "$OUT/$1" -maxdepth 1 -name 'pingme-*.tar.age' | sort -r | tail -n +"$(($2 + 1))" | xargs -r rm -f; }
prune daily 7; prune weekly 4; prune monthly 3

size=$(du -h "$OUT/daily/$NAME" | cut -f1)
log "ok $NAME $size rows=[$restored]"

# --- 5. off the phone -------------------------------------------------------------
if rclone listremotes 2>/dev/null | grep -qx 'gdrive:'; then
  if rclone copy "$OUT" gdrive:PingMe-backups --include '/{daily,weekly,monthly}/pingme-*.tar.age' 2>> "$LOG"; then
    rclone delete gdrive:PingMe-backups/daily --min-age 8d 2>/dev/null || true
    rclone delete gdrive:PingMe-backups/weekly --min-age 29d 2>/dev/null || true
    rclone delete gdrive:PingMe-backups/monthly --min-age 93d 2>/dev/null || true
    log "ok copied to Google Drive"
  else
    log "WARN Google Drive copy failed (will retry tomorrow)"
  fi
fi
echo "backup ok: $NAME ($size)"
