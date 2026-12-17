#!/bin/sh
# Root helper for the Mac app: run alfa-netd with the passphrase from a temp file and
# reconnect when the connection drops (exit code 3: dropped by the AP, or a reconnect the
# app asked for after sleep) or fails after it had been up a while (e.g. USB reset on wake).
# Gives up after 5 failed attempts in a row. The daemon stops itself (restoring routing
# and Apple Wi-Fi) once STOP exists. Installed in /usr/local/libexec/tplink-wifi by the app.
#   wifi-gui-run.sh <ssid> <psk-file> <stop-file> [reconnect-file]
SSID=$1 STOP=$3 RECON=${4:-/tmp/wifi-tplink.reconnect}
cd "$(dirname "$0")" || exit 1
KEY=$(cat "$2"); rm -f "$2"     # kept only in this root shell; printf is a builtin, so never on a command line
tries=0
while [ ! -e "$STOP" ]; do
  rm -f "$RECON"
  start=$(date +%s)
  printf '%s\n' "$KEY" | ./alfa-netd "$SSID" --default --psk-stdin --stop-file "$STOP" --reconnect-file "$RECON"
  rc=$?
  up=$(( $(date +%s) - start ))
  [ -e "$STOP" ] && break
  [ "$rc" -eq 3 ] || [ "$up" -gt 60 ] || break      # a first-time failure (wrong password...) is not retried
  [ "$up" -gt 120 ] && tries=0                        # a long session resets the count
  tries=$((tries + 1)); [ "$tries" -gt 5 ] && break
  echo "[app] connection dropped (code $rc), reconnecting ($tries/5) ..."
  sleep 5
done
rm -f "$STOP" "$RECON"
