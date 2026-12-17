#!/bin/bash
# Remove the Wi-Fi TP-Link menu bar app and its root helper. Asks before deleting the
# saved Wi-Fi passwords. Run as yourself (it uses sudo for the root-owned parts).
APP="/Applications/Wi-Fi TP-Link.app"
if pgrep -x alfa-netd >/dev/null; then
  echo "Disconnecting ..."; touch /tmp/wifi-tplink.stop
  for i in $(seq 1 15); do pgrep -x alfa-netd >/dev/null || break; sleep 1; done
fi
osascript -e 'tell application id "local.wifi-tplink" to quit' 2>/dev/null
sleep 1
rm -rf "$APP" "$HOME/Desktop/Wi-Fi TP-Link"
sudo rm -rf /usr/local/libexec/tplink-wifi /etc/sudoers.d/tplink-wifi
rm -f /tmp/wifi-tplink.log /tmp/wifi-tplink.stop /tmp/wifi-tplink.reconnect
printf "Also delete the Wi-Fi passwords saved for the adapter? [y/N] "; read -r a
if [ "$a" = y ] || [ "$a" = Y ]; then
  while security delete-generic-password -s alfa-netd >/dev/null 2>&1; do :; done
  echo "Passwords deleted."
fi
echo "Removed. (If it was set to open at login, the entry disappears with the app.)"
