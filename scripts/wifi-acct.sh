#!/bin/bash
# Print the Keychain account name stored for a network (with or without a trailing
# space, e.g. an iPhone hotspot), or exit 1 if no password is saved for it.
for a in "$1" "$1 "; do
  security find-generic-password -s alfa-netd -a "$a" >/dev/null 2>&1 && { printf '%s' "$a"; exit 0; }
done
exit 1
