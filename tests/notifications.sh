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
swiftc tests/souris.swift -o /tmp/souris; swiftc tests/sonde.swift -o /tmp/sonde; swiftc tests/glisser.swift -o /tmp/glisser; swiftc tests/source.swift -o /tmp/source
pkill -x MyNotch; sleep 1; open "$HOME/Applications/MyNotch.app"; sleep 6
sudo sqlite3 '/Library/Application Support/com.apple.TCC/TCC.db' "select 'ARBRE acces',client,auth_value from access where client='local.mynotch.app'"
for l in com.apple.notificationcenterui.agent com.apple.notificationcenterui com.apple.usernoted com.apple.usernotificationsd; do launchctl enable gui/$(id -u)/$l; done
for f in notificationcenterui usernoted; do launchctl bootstrap gui/$(id -u) /System/Library/LaunchAgents/com.apple.$f.plist 2>/dev/null; done
sleep 2; open /System/Library/CoreServices/NotificationCenter.app
for i in $(seq 45); do sleep 1; /tmp/sonde lit > /tmp/lit.txt; grep -q AXNotificationCenter /tmp/lit.txt && break; [ $i = 15 ] && osascript -e 'display notification "On se voit à 14 h ?" with title "Marie Dupont" subtitle "Réunion"'; done; echo "ARBRE attente $i"; head -3 /tmp/lit.txt; pgrep -fl NotificationCenter | sed 's/^/ARBRE proc /'
sleep 1.2; screencapture -x /tmp/cap/n1-carte.png
/tmp/souris 0 75; sleep 1.2; screencapture -x /tmp/cap/n2-lecture.png
echo "ARBRE rapport $(defaults read local.mynotch.app notificationReport)"
/tmp/glisser 0 75 0 38; sleep 1.5; screencapture -x /tmp/cap/n3-rangee.png
sleep 10; screencapture -x /tmp/cap/n4-ne-revient-pas.png
# Notification complete (titre, objet, texte), puis fermeture avec la croix
osascript -e 'display notification "Bonjour Tom, voici les plans corriges du chalet avec les cotes demandees. Dis-moi si tout te convient avant jeudi, je lance les impressions ensuite." with title "Marie Dupont" subtitle "Plans du chalet"' &
sleep 3; screencapture -x /tmp/cap/n5-objet.png; echo "ARBRE rapport $(defaults read local.mynotch.app notificationReport)"
/tmp/sonde lit | grep -E "AXStaticText|AXNotificationCenter" | cut -c1-260
sleep 7
etat() { echo "ARBRE == $1"; /tmp/sonde horloge | grep -i clock | cut -c1-600; /tmp/sonde lit | grep -E "AXSystemDialog|AXNotificationCenter|widgets-overlay" | cut -c1-170; }
etat avant
/tmp/souris horloge 12 clic; sleep 3; screencapture -x /tmp/cap/m1-centre.png; etat ouvert
/tmp/souris horloge 12 clic; sleep 3; screencapture -x /tmp/cap/n6-centre-ferme.png; etat ferme
# Reference : le meme clic sans MyNotch
pkill -x MyNotch; sleep 2; /tmp/souris horloge 12 clic; sleep 3; screencapture -x /tmp/cap/m2-centre.png; etat sans
/tmp/souris horloge 12 clic; sleep 1; open "$HOME/Applications/MyNotch.app"; sleep 6
# Depot d'un vrai fichier, sans toucher le haut de l'ecran
echo essai > /tmp/exemples/Depot.txt; /tmp/source > /tmp/source.log 2>&1 &
sleep 2; /tmp/glisser 0 660 -80 90 4 & G=$!; sleep 4; screencapture -x /tmp/cap/n7-depot.png; wait $G; sleep 1; screencapture -x /tmp/cap/n8-garde.png
echo "ARBRE $(cat /tmp/source.log) etagere $(defaults read local.mynotch.app shelf | tr -d '\n')"; pkill -x source
pgrep -x MyNotch && echo "NOTIF OUVERT"
log show --last 3m --predicate 'process == "MyNotch" AND eventMessage CONTAINS "MyNotch notifications"' --style compact | cut -c1-260 | sed 's/^/ARBRE log /' 
pkill -x NotificationCenter; launchctl disable gui/$(id -u)/com.apple.notificationcenterui.agent; pkill -x NotificationCenter
pkill -x MyNotch; sleep 1; open "$HOME/Applications/MyNotch.app"; sleep 2; true
