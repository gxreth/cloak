#!/bin/bash
# Removes cloak and puts your network back to normal.
# Leaves wireguard-tools, tor and SwiftBar installed (remove with brew uninstall).
if [ -x /usr/local/bin/cloak ]; then
  sudo /usr/local/bin/cloak off
  sudo /usr/local/bin/cloak lockdown off
  sudo /usr/local/bin/cloak unscrub
fi
sudo rm -f /usr/local/bin/cloak
sudo rm -rf /var/run/cloak /var/db/cloak-tor /var/log/cloak-tor.log /var/log/cloak-boot.log
rm -f "$HOME/Library/Application Support/Cloak/menubar/cloak.5s.sh"
echo "Your WireGuard configs are kept in /etc/cloak. Delete them with: sudo rm -rf /etc/cloak"
echo "The hidden user _cloaktor is kept. Remove it with:"
echo "  sudo dscl . -delete /Users/_cloaktor && sudo dscl . -delete /Groups/_cloaktor"
