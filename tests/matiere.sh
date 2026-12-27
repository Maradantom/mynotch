#!/bin/bash
# Annonce Spotify, couleurs et verre
set -u; mkdir -p /tmp/cap; cp -n tests/souris.swift /tmp/; cd /tmp
[ -x souris ] || swiftc souris.swift -o souris
photo() { screencapture -x "/tmp/cap/$1.png"; }
# Les Mac de GitHub ont « Reduire la transparence » : le verre y serait opaque
defaults read com.apple.universalaccess reduceTransparency | sed 's/^/ARBRE transparence reduite avant /'
defaults write com.apple.universalaccess reduceTransparency -bool false || sudo defaults write "$HOME/Library/Preferences/com.apple.universalaccess" reduceTransparency -bool false
killall cfprefsd universalaccessd UniversalAccessAuthWarn ControlCenter SystemUIServer Dock 2>/dev/null; sleep 4
cat > transp.swift <<'S'
import AppKit
print("ARBRE transparence reduite \(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)")
S
swiftc transp.swift -o transp; ./transp
# Annonce de Spotify recue sans que MyNotch soit l'app active, puis matieres
pkill -x lecteur; pkill -x MyNotch; sleep 1; defaults write local.mynotch.app openOnHover -bool true
cat > annonce.swift <<'S'
import Foundation
DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
  userInfo: ["Name": "Get Lucky (Titre modifie)", "Artist": "Inconnu", "Player State": "Playing", "Duration": 248000, "Playback Position": 60.0, "Track ID": "spotify:track:2Foc5Q5nqNiosCNqttzHof"], deliverImmediately: false)
RunLoop.main.run(until: Date().addingTimeInterval(0.5))
S
swiftc annonce.swift -o annonce
osascript -e 'tell application "System Events" to tell every desktop to set picture to "/System/Library/CoreServices/DefaultDesktop.heic"' || true
allure() { python3 - "$@" <<'Q'
import json,subprocess,sys
l=dict(scale=1.0,openRadius=26.0,flare=12.0,closedRadius=10.0,border=0.0,shadow=True); l.update(json.loads(sys.argv[1]))
subprocess.run(['defaults','write','local.mynotch.app','look','-data',json.dumps(l).encode().hex()])
Q
pkill -x MyNotch; sleep 1; open "$HOME/Applications/MyNotch.app"; sleep 7; ./annonce; sleep 7; }
allure '{}'; photo w1-origine; ./souris 0 5; sleep 2; photo w2-ouverte; ./souris 0 600; sleep 1
top -l 2 -s 5 -pid "$(pgrep -x MyNotch)" -stats cpu | tail -1 | sed 's/^/PROCESSEUR ferme en musique /'
allure '{"opacity":0.15,"liquid":1.0}'; ./souris 0 5; sleep 2; photo w3-verre; ./souris 0 600; sleep 1
allure '{"opacity":0.15,"liquid":0.4}'; ./souris 0 5; sleep 2; photo w3b-verre-doux; ./souris 0 600; sleep 1
allure '{"opacity":0.15,"liquid":0.0,"border":3.0}'; ./souris 0 5; sleep 2; photo w3c-flou; ./souris 0 600; sleep 1
allure '{"fillRed":0.9,"fillGreen":0.86,"fillBlue":0.79,"opacity":1.0,"fillWhenClosed":true}'; photo w4-sable-fermee; ./souris 0 5; sleep 2; photo w5-sable; ./souris 0 600
