#!/bin/bash
# Scan and print nearby 2.4 GHz password-protected networks, strongest first:
#   signal<TAB>channels<TAB>ssid
# The scan pads names to 32 chars, so a trailing space in a name is lost here
# (see wifi-acct.sh). Exits 2 if no adapter is found.
cd "$(dirname "$0")/.." || exit 1
out=$(./scan --no-color 2>&1)
case "$out" in *"No supported adapter"*) echo "No supported adapter found." >&2; exit 2;; esac
echo "$out" | awk '
  /^SSID / { go = 1; next }
  go && length($0) > 40 {
    ssid = substr($0, 1, 32); sub(/ +$/, "", ssid)
    n = split(substr($0, 34), f, " ")
    if (ssid != "" && ssid != "<hidden>" && f[4] == "WPA/WEP" && f[2] ~ /(^|,)([1-9]|1[0-3])(,|$)/)
      printf "%s\t%s\t%s\n", f[1], f[2], ssid
  }'
