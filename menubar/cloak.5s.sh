#!/bin/bash
# <xbar.title>Cloak</xbar.title>
# <xbar.desc>Menu bar switch for the cloak privacy tunnel</xbar.desc>
# <swiftbar.hideAbout>true</swiftbar.hideAbout>
# <swiftbar.hideRunInTerminal>true</swiftbar.hideRunInTerminal>
# <swiftbar.hideLastUpdated>true</swiftbar.hideLastUpdated>
# <swiftbar.hideDisablePlugin>true</swiftbar.hideDisablePlugin>
#
# Reads cloak's public state files; actions open Terminal for your password.

S=/var/run/cloak
C=/usr/local/bin/cloak
SPEEDS=/etc/cloak/speeds
mode=$(cat "$S/mode" 2>/dev/null); ghost=$(cat "$S/ghost" 2>/dev/null); active=$(cat "$S/active" 2>/dev/null)
exitcc=$(grep '^tor_exit=' /etc/cloak/settings 2>/dev/null | tail -1 | cut -d= -f2)

run() { # label, args...
  label=$1; shift
  line="$label | bash=/usr/bin/sudo param1=$C"
  i=2
  for a in "$@"; do line="$line param$i=$a"; i=$((i+1)); done
  echo "$line terminal=true refresh=true"
}
badge() { # key -> " ● fast" etc
  r=$(grep "^$1	" "$SPEEDS" 2>/dev/null | tail -1 | cut -f4)
  case "$r" in fast) printf '  🟢';; ok) printf '  🟡';; slow) printf '  🔴';; dead) printf '  ✖';; esac
}

if [ "$ghost" = "1" ]; then
  echo "| sfimage=eye.slash.fill sfcolor=#8e44ad"
elif [ "$mode" = "vpn" ]; then
  echo "| sfimage=lock.shield.fill sfcolor=#2ecc71"
elif [ "$mode" = "locked" ] || [ "$mode" = "panic" ]; then
  echo "| sfimage=xmark.shield.fill sfcolor=#e67e22"
else
  echo "| sfimage=shield.slash sfcolor=#e74c3c"
fi
echo "---"
case "$mode" in
  vpn)    echo "Protected via $active | sfimage=checkmark.circle" ;;
  locked) echo "Locked: no tunnel, internet blocked | sfimage=exclamationmark.triangle" ;;
  panic)  echo "PANIC: all traffic cut | sfimage=exclamationmark.octagon" ;;
  ghost)  echo "Ghost: Tor only | sfimage=eye.slash" ;;
  *)      echo "Off: you are exposed | sfimage=exclamationmark.triangle" ;;
esac
[ "$ghost" = "1" ] && echo "Ghost mode: Tor exit ${exitcc:-any} | sfimage=eye.slash"
echo "---"

if [ "$mode" = "vpn" ]; then run "Disconnect (stay blocked)" down; fi
echo "VPN location | sfimage=globe"
for f in /etc/cloak/*.conf; do
  [ -e "$f" ] || continue
  n=$(basename "$f" .conf)
  run "--$n$(badge "vpn:$n")" up "$n"
done
if [ "$ghost" = "1" ]; then
  echo "Tor exit country | sfimage=point.3.connected.trianglepath.dotted"
  run "--any (Tor picks)" exit any
  ef=/etc/cloak/tor-exits; [ -s "$ef" ] || ef="${TMPDIR:-/tmp}/cloak-tor-exits"
  [ -s "$ef" ] && while IFS="$(printf '\t')" read -r cc name count; do
    [ -n "$cc" ] && run "--$cc  $name$(badge "tor:$cc")" exit "$cc"
  done < "$ef"
  run "Ghost mode off" ghost off
else
  run "Ghost mode on (Tor)" ghost on
fi
echo "---"
run "Scrub identity" scrub
run "PANIC: cut everything" panic
run "Turn cloak off" off
echo "---"
echo "Where am I? | bash=$C param1=where terminal=true"
echo "Run leak test | bash=$C param1=test terminal=true"
run "Speed test all VPN locations" speedtest vpn
echo "All locations | bash=$C param1=locations terminal=true"
echo "Refresh | refresh=true"
