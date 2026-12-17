#!/bin/sh
# Root helper for the Mac app, installed root-owned in /usr/local/libexec/tplink-wifi.
# The app may run it through sudo without a password (/etc/sudoers.d/tplink-wifi), so it
# takes no file paths: only the network name, with the passphrase on stdin.
#   wifi-gui-run.sh <ssid>       connect; reconnects when the link drops (alfa-netd exit
#                                code 3) or fails after being up > 60 s; 5 tries in a row max
#   wifi-gui-run.sh --check      exit 0 (lets the app test that sudo needs no password)
#   wifi-gui-run.sh --force-stop stop alfa-netd and undo its routing, DNS and Wi-Fi changes
PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH
STOP=/tmp/wifi-tplink.stop RECON=/tmp/wifi-tplink.reconnect
cd "$(dirname "$0")" || exit 1

case "$1" in
  --check) exit 0 ;;
  --force-stop)
    pkill -f '/tplink-wifi/wifi-gui-run.sh [^-]'; pkill -INT -x alfa-netd; sleep 4; pkill -9 -x alfa-netd
    route -n delete -net 0.0.0.0/1 >/dev/null 2>&1; route -n delete -net 128.0.0.0/1 >/dev/null 2>&1
    for u in $(ifconfig -l); do case $u in utun*) printf 'open\nremove State:/Network/Service/%s/DNS\nremove State:/Network/Service/%s/IPv4\nquit\n' "$u" "$u" | scutil;; esac; done
    networksetup -setairportpower en0 on; rm -f "$STOP" "$RECON"; exit 0 ;;
  ''|-*) echo "usage: $0 <ssid> (passphrase on stdin)" >&2; exit 2 ;;
esac

SSID=$1
IFS= read -r KEY || [ -n "$KEY" ] || { echo "No passphrase on stdin." >&2; exit 2; }
rm -f "$STOP" "$RECON"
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
