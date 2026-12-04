#!/data/data/com.termux/files/usr/bin/bash
# Start the whole PingMe server stack on this phone. Safe to run again.
H=$HOME/pingme
LOG=$H/logs; mkdir -p $LOG
termux-wake-lock 2>/dev/null
pgrep -x sshd >/dev/null || sshd
pgrep -x crond >/dev/null || crond
PGD=$PREFIX/var/lib/postgresql
pg_ctl -D $PGD status >/dev/null 2>&1 || pg_ctl -D $PGD -l $LOG/postgres.log start
TS="$H/bin/tailscale --socket=$H/ts-state/tailscaled.sock"
if ! $TS status >/dev/null 2>&1; then
  nohup proot $H/bin/tailscaled --tun=userspace-networking --statedir=$H/ts-state \
    --socket=$H/ts-state/tailscaled.sock --port=41641 >> $LOG/tailscaled.log 2>&1 &
fi
for i in $(seq 1 30); do pg_isready -h 127.0.0.1 -q && break; sleep 1; done
if ! curl -sf http://127.0.0.1:8100/health >/dev/null; then
  cd $H/backend
  HOST=127.0.0.1 PORT=8100 RELOAD=0 ALLOW_INSECURE_DEV_WS=false TRUST_PROXY_HEADERS=true \
    nohup $H/venv/bin/python run.py >> $LOG/server.log 2>&1 &
fi
