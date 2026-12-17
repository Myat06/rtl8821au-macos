#!/bin/bash
# One-command Wi-Fi through the USB adapter: scan, pick a network, connect.
#   ./scripts/wifi.sh
# Lists nearby 2.4 GHz networks that use a password (the adapter cannot do 5 GHz,
# WPA3 or WPA2-Enterprise), asks for the password once (stored in your Keychain,
# never shown to anyone), then runs alfa-netd with --default. Ctrl-C to stop.
cd "$(dirname "$0")/.." || exit 1
[ -x ./scan ] && [ -x ./alfa-netd ] || { echo "Run 'make' first."; exit 1; }

echo "Scanning (about 20 s) ..."
# columns: signal<TAB>channels<TAB>ssid. The scan pads names to 32 chars, so a
# trailing space in a name is lost here; it is restored from the Keychain below.
list=$(./scan --no-color 2>/dev/null | awk '
  /^SSID / { go = 1; next }
  go && length($0) > 40 {
    ssid = substr($0, 1, 32); sub(/ +$/, "", ssid)
    n = split(substr($0, 34), f, " ")
    if (ssid != "" && ssid != "<hidden>" && f[4] == "WPA/WEP" && f[2] ~ /(^|,)([1-9]|1[0-3])(,|$)/)
      printf "%s\t%s\t%s\n", f[1], f[2], ssid
  }')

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
if ! security find-generic-password -s alfa-netd -a "$ssid" >/dev/null 2>&1 &&
   security find-generic-password -s alfa-netd -a "$ssid " >/dev/null 2>&1; then
  ssid="$ssid "
fi
if ! security find-generic-password -s alfa-netd -a "$ssid" >/dev/null 2>&1; then
  echo "Enter the password for \"$ssid\" (typed twice, not shown):"
  security add-generic-password -s alfa-netd -a "$ssid" -w || exit 1
fi

echo "Connecting to \"$ssid\" - Mac's own Wi-Fi is turned off meanwhile, restored on Ctrl-C."
exec ./scripts/run-netd.sh "$ssid" --default
