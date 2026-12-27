#!/bin/bash
# Mac de test uniquement : autorise MyNotch, reveille le centre de notifications et verifie que sa banniere passe dans l'encoche.
set -u; mkdir -p /tmp/cap
sudo python3 - <<'P'
import sqlite3
c=sqlite3.connect('/Library/Application Support/com.apple.TCC/TCC.db')
cols=[r[1] for r in c.execute('pragma table_info(access)')]
row=dict(zip(cols,c.execute("select * from access where service='kTCCServiceAccessibility' and client='com.apple.Terminal'").fetchone()))
row['client']='local.mynotch.app';row['client_type']=0;row['csreq']=None
c.execute(f"insert or replace into access ({','.join(cols)}) values ({','.join('?'*len(cols))})",[row[k] for k in cols]);c.commit()
P
sudo pkill tccd; pkill tccd; sleep 2
swiftc tests/souris.swift -o /tmp/souris; swiftc tests/sonde.swift -o /tmp/sonde
pkill -x MyNotch; sleep 1; open "$HOME/Applications/MyNotch.app"; sleep 6
sudo sqlite3 '/Library/Application Support/com.apple.TCC/TCC.db' "select 'ARBRE acces',client,auth_value from access where client='local.mynotch.app'"
for l in com.apple.notificationcenterui.agent com.apple.notificationcenterui com.apple.usernoted com.apple.usernotificationsd; do launchctl enable gui/$(id -u)/$l; done
for f in notificationcenterui usernoted; do launchctl bootstrap gui/$(id -u) /System/Library/LaunchAgents/com.apple.$f.plist 2>/dev/null; done
sleep 2; open /System/Library/CoreServices/NotificationCenter.app
for i in $(seq 45); do sleep 1; /tmp/sonde lit > /tmp/lit.txt; grep -q AXNotificationCenter /tmp/lit.txt && break; [ $i = 15 ] && osascript -e 'display notification "On se voit à 14 h ?" with title "Marie Dupont" subtitle "Réunion"'; done; echo "ARBRE attente $i"; head -3 /tmp/lit.txt; pgrep -fl NotificationCenter | sed 's/^/ARBRE proc /'
sleep 3.5; screencapture -x /tmp/cap/n1-carte.png; /tmp/sonde lit | grep -E "AXSystemDialog|AXNotificationCenter" | cut -c1-200
sleep 9; screencapture -x /tmp/cap/n2-repliee.png
/tmp/souris 0 5 clic; sleep 1.5; screencapture -x /tmp/cap/n3-rouverte.png
/tmp/souris 178 44 clic; sleep 2; screencapture -x /tmp/cap/n4-fermee.png
echo "ARBRE APRES FERMETURE"; /tmp/sonde lit | grep -E "AXSystemDialog|AXNotificationCenter" | cut -c1-200
pgrep -x MyNotch && echo "NOTIF OUVERT"
log show --last 3m --predicate 'process == "MyNotch" AND eventMessage CONTAINS "MyNotch notifications"' --style compact | cut -c1-260 | sed 's/^/ARBRE log /' 
pkill -x NotificationCenter; launchctl disable gui/$(id -u)/com.apple.notificationcenterui.agent; pkill -x NotificationCenter
pkill -x MyNotch; sleep 1; open "$HOME/Applications/MyNotch.app"; sleep 2; true
