#!/bin/bash
# One-command Wi-Fi through the USB adapter: scan, pick a network, connect.
#   ./scripts/wifi.sh
# Lists nearby 2.4 GHz networks that use a password (the adapter cannot do 5 GHz,
# WPA3 or WPA2-Enterprise), asks for the password once (stored in your Keychain,
# never shown to anyone), then runs alfa-netd with --default. Ctrl-C to stop.
cd "$(dirname "$0")/.." || exit 1
[ -x ./scan ] && [ -x ./alfa-netd ] || { echo "Run 'make' first."; exit 1; }

echo "Scanning (about 20 s) ..."
list=$(./scripts/wifi-list.sh) || exit 1

if [ -n "$list" ]; then
  echo; echo " #  Signal  Channels      Network"
  echo "$list" | awk -F'\t' '{ printf "%2d  %6s  %-12s  %s\n", NR, $1, $2, $3 }'
fi
echo; printf "Number to connect, or m to type a name: "; read -r pick
if [ "$pick" = m ]; then
  printf "Exact network name (keep any trailing space): "; IFS= read -r ssid
elif [[ "$pick" =~ ^[0-9]+$ ]]; then
  ssid=$(echo "$list" | awk -F'\t' -v n="$pick" 'NR == n { print $3 }')
else
  ssid=$pick   # a name typed instead of a number
fi
[ -n "$ssid" ] || { echo "No network chosen."; exit 1; }

# A name with a trailing space (e.g. an iPhone hotspot) is saved with that space.
acct=$(./scripts/wifi-acct.sh "$ssid") && ssid=$acct
if ! security find-generic-password -s alfa-netd -a "$ssid" >/dev/null 2>&1; then
  echo "Enter the password for \"$ssid\" (typed twice, not shown):"
  security add-generic-password -s alfa-netd -a "$ssid" -w || exit 1
fi

echo "Connecting to \"$ssid\" - Mac's own Wi-Fi is turned off meanwhile, restored on Ctrl-C."
exec ./scripts/run-netd.sh "$ssid" --default
