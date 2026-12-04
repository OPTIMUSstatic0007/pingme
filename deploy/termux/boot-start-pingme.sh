#!/data/data/com.termux/files/usr/bin/sh
# Termux:Boot runs this after the phone starts.
termux-wake-lock
sleep 20
exec $HOME/pingme/start.sh
