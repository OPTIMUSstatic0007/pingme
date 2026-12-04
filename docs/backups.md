# Backups

The PingMe server runs on the Moto G34. Everything on it is backed up every night, encrypted, and kept in three places.

## What happens every night

**03:00 on the phone** (`deploy/termux/backup.sh`, run by cron):

1. Dumps the database (`pg_dump`).
2. Restores the dump into a scratch database and compares row counts with the live one. If the copy doesn't restore, the backup fails and says so in `~/pingme/logs/backup.log`.
3. Bundles the dump with the server's config: `backend/.env`, the Firebase service account, the database passwords, `start.sh`, the crontab and the Tailscale state, which brings back the same public address.
4. Encrypts the bundle with [age](https://age-encryption.org). The phone has only the public half of the key, so it can lock backups but not open them.
5. Keeps 7 daily, 4 weekly (Sundays) and 3 monthly (the 1st) copies in `~/pingme/backups/`.
6. Copies them to Google Drive (`PingMe-backups` folder), linked 4 Dec 2026. It only copies, never syncs, so a wiped phone can't wipe the Drive copies. Only the encrypted `.tar.age` files are ever uploaded.

**10:00 on the PC, or at login if the PC was off** (`deploy/pc/pull-backups.ps1`, the "PingMe backups" scheduled task):

1. Copies new backups from the phone to `%USERPROFILE%\PingMe-backups\moto\`.
2. Decrypts the newest one and checks that the database dump is inside.
3. Keeps daily copies for 30 days and weekly or monthly copies for a year.
4. Writes `pull.log` there, with a warning if the phone hasn't made a backup for two days.

A backup is about 125 KB today.

## The key

- **Private key:** `%USERPROFILE%\PingMe-secrets\pingme-backup-key.txt`, on the PC only. **Without it no backup can be opened.** Keep a second copy somewhere safe and offline, such as a USB stick or a password manager.
- **Public key:** `~/pingme/backup-recipient.txt` on the phone.

## Restoring

On the PC, from Git Bash:

```bash
age -d -i ~/PingMe-secrets/pingme-backup-key.txt pingme-YYYY-MM-DD.tar.age | tar -xf -
cat pingme/README.txt     # row counts and when it was made
```

The `pingme/` folder now holds `pingme_db.dump` and `config/`. Delete it when you're done, because it holds secrets.

**Database only, onto the existing phone server:**

```bash
scp pingme/pingme_db.dump moto:pingme/restore.dump
ssh moto 'export PGPASSWORD=$(cat ~/pingme/.pg_super_pw);
  pkill -f "[v]env/bin/python run.py";
  dropdb -h 127.0.0.1 -U postgres pingme_db &&
  createdb -h 127.0.0.1 -U postgres -O pingme pingme_db &&
  pg_restore -h 127.0.0.1 -U postgres -d pingme_db --no-owner --role=pingme ~/pingme/restore.dump;
  rm ~/pingme/restore.dump; ~/pingme/start.sh'
```

**Whole server, onto a new or reset phone:** set Termux up as in the original setup (Postgres, Python venv, Tailscale binaries), then:

1. Put `config/backend.env` back as `~/pingme/backend/.env`, along with `config/secrets/`, `config/.pg_*_pw` and `config/start.sh`.
2. Unpack `config/ts-state.tar` into `~/pingme/` so the same address comes back.
3. Create the `pingme` role with the password from `.pg_app_pw`, then restore the dump as above.
4. Install the crontab from `config/crontab.txt`, and copy `backup-recipient.txt` back.

The dump comes from Postgres 18 on the phone. The PC's Postgres 17 can't read it, so restore on the phone, or on a PC with Postgres 18.

## Linking Google Drive (one time)

Using the least access: rclone can see only the files it created itself (`drive.file`).

```bash
rclone authorize drive --drive-scope drive.file      # on the PC: signs in with Google, prints a token
# then write ~/.config/rclone/rclone.conf on the phone (chmod 600):
#   [gdrive]
#   type = drive
#   scope = drive.file
#   token = <token JSON on one line>
ssh moto '~/pingme/backup.sh'                          # first copy goes up now
```

## Google's shared rclone app

rclone warns that its shared Google sign-in app is being retired during 2026. If the Drive copy starts failing (`WARN Google Drive copy failed` in `backup.log`), make our own free Google client ID ([rclone guide](https://rclone.org/drive/#making-your-own-client-id)) and link Drive again with it. The phone and PC copies keep working either way.

## Checking it's working

```bash
ssh moto 'tail -5 ~/pingme/logs/backup.log'
tail -5 ~/PingMe-backups/moto/pull.log
```
