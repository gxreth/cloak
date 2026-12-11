#!/bin/bash
# Installs cloak and its free dependencies.
#   ./install.sh            everything, including the SwiftBar menu bar app
#   ./install.sh --no-menu  command line only
#   ./install.sh --skip-brew   dependencies are already installed
#   ./install.sh --test-rule   also let cloak (only) run without a password, for testing
#                              remove later with: sudo rm /etc/sudoers.d/cloak-test
set -e
cd "$(dirname "$0")"
MENU=1; BREW=1; RULE=0
for a in "$@"; do
  case "$a" in --no-menu) MENU=0 ;; --skip-brew) BREW=0 ;; --test-rule) RULE=1 ;; esac
done

if [ "$BREW" = 1 ]; then
  command -v brew >/dev/null || { echo "Homebrew is required: https://brew.sh"; exit 1; }
  echo "==> Installing WireGuard tools and Tor (free, open source)"
  brew install wireguard-tools tor
  if [ "$MENU" = 1 ]; then
    echo "==> Installing SwiftBar (free menu bar host)"
    brew install --cask swiftbar
  fi
fi

echo "==> Installing cloak to /usr/local/bin (needs your password)"
sudo mkdir -p /usr/local/bin /etc/cloak
sudo install -m 755 -o root -g wheel cloak /usr/local/bin/cloak
sudo chmod 755 /etc/cloak

echo "==> Creating hidden system user _cloaktor (Tor runs as it, so the firewall can tell Tor apart)"
if ! dscl . -read /Users/_cloaktor >/dev/null 2>&1; then
  used=$( (dscl . -list /Users UniqueID; dscl . -list /Groups PrimaryGroupID) | awk '{print $2}')
  id=""
  for n in $(seq 470 499); do
    printf '%s\n' "$used" | grep -qx "$n" || { id=$n; break; }
  done
  [ -n "$id" ] || { echo "no free system id found"; exit 1; }
  sudo dscl . -create /Groups/_cloaktor
  sudo dscl . -create /Groups/_cloaktor PrimaryGroupID "$id"
  sudo dscl . -create /Groups/_cloaktor Password '*'
  sudo dscl . -create /Users/_cloaktor
  sudo dscl . -create /Users/_cloaktor UniqueID "$id"
  sudo dscl . -create /Users/_cloaktor PrimaryGroupID "$id"
  sudo dscl . -create /Users/_cloaktor UserShell /usr/bin/false
  sudo dscl . -create /Users/_cloaktor NFSHomeDirectory /var/empty
  sudo dscl . -create /Users/_cloaktor RealName "Cloak Tor"
  sudo dscl . -create /Users/_cloaktor Password '*'
  sudo dscl . -create /Users/_cloaktor IsHidden 1
fi

if [ "$RULE" = 1 ]; then
  echo "==> Adding temporary no-password rule for /usr/local/bin/cloak"
  echo "$(whoami) ALL=(root) NOPASSWD: /usr/local/bin/cloak" | sudo tee /etc/sudoers.d/cloak-test >/dev/null
  sudo chmod 440 /etc/sudoers.d/cloak-test
  sudo visudo -c -f /etc/sudoers.d/cloak-test >/dev/null || { sudo rm -f /etc/sudoers.d/cloak-test; echo "rule invalid, removed"; exit 1; }
fi

if [ "$MENU" = 1 ] && [ -d /Applications/SwiftBar.app ]; then
  PLUG="$HOME/Library/Application Support/Cloak/menubar"
  mkdir -p "$PLUG"
  install -m 755 menubar/cloak.5s.sh "$PLUG/cloak.5s.sh"
  if ! defaults read com.ameba.SwiftBar PluginDirectory >/dev/null 2>&1; then
    defaults write com.ameba.SwiftBar PluginDirectory "$PLUG"
  else
    cur=$(defaults read com.ameba.SwiftBar PluginDirectory)
    [ "$cur" = "$PLUG" ] || install -m 755 menubar/cloak.5s.sh "$cur/cloak.5s.sh"
  fi
  open -a SwiftBar || true
fi

echo
echo "==> cloak $(/usr/local/bin/cloak version) installed."
echo "Done. Next:"
echo "  1. Get a free WireGuard config from Proton VPN (see README)"
echo "  2. sudo cloak import ~/Downloads/<file>.conf"
echo "  3. sudo cloak up"
echo "  4. cloak test"
