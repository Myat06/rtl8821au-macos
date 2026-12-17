#!/bin/sh
# Root helper for the Mac app: run alfa-netd with the passphrase from a temp file, and
# reconnect when the network drops the connection (alfa-netd exit code 3), up to 5 times
# in a row. The daemon stops itself (restoring routing and Apple Wi-Fi) once STOP exists.
# Installed next to alfa-netd in /usr/local/libexec/tplink-wifi by the app.
#   wifi-gui-run.sh <ssid> <psk-file> <stop-file>
SSID=$1 STOP=$3
cd "$(dirname "$0")" || exit 1
KEY=$(cat "$2"); rm -f "$2"     # kept only in this root shell; printf is a builtin, so never on a command line
tries=0
while [ ! -e "$STOP" ]; do
  start=$(date +%s)
  printf '%s\n' "$KEY" | ./alfa-netd "$SSID" --default --psk-stdin --stop-file "$STOP"
  rc=$?
  [ "$rc" -eq 3 ] || break                          # only a dropped connection is retried
  [ $(( $(date +%s) - start )) -gt 120 ] && tries=0  # a long session resets the count
  tries=$((tries + 1)); [ "$tries" -gt 5 ] && break
  echo "[app] connection dropped, reconnecting ($tries/5) ..."
  sleep 5
done
rm -f "$STOP"
