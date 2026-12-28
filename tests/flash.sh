#!/bin/bash
# Mac de test uniquement : de vraies notifications l'une apres l'autre ; la fenetre d'Apple est-elle visible a un moment ?
A=/tmp/Notifieur.app; mkdir -p $A/Contents/MacOS; swiftc tests/notifieur.swift -o $A/Contents/MacOS/Notifieur; swiftc tests/suivi.swift -o /tmp/suivi; swiftc tests/accepte.swift -o /tmp/accepte
cat > $A/Contents/Info.plist <<'P'
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.notifieur</string><key>CFBundleName</key><string>Notifieur</string><key>CFBundleExecutable</key><string>Notifieur</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string></dict></plist>
P
codesign -s - -f $A; /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f $A
/tmp/suivi 75 > /tmp/suivi.txt &
open -n $A --stdout /tmp/nf.txt --stderr /tmp/nf.txt --args "Marie Dupont" "Plans du chalet" "Bonjour Tom, voici les plans corrigés du chalet avec les cotes demandées. Dis-moi si tout te convient avant jeudi."
sleep 4; screencapture -x /tmp/cap/f1-demande.png; /tmp/accepte; sleep 4; screencapture -x /tmp/cap/f2-message.png
sleep 14; echo "--- 2e" >> /tmp/suivi.txt; pkill Notifieur; open -n $A --stdout /tmp/nf.txt --stderr /tmp/nf.txt --args "Paul Martin" "Réunion" "On se voit à 14 h ?"
sleep 3; screencapture -x /tmp/cap/f3-second.png; sleep 15; echo "--- 3e" >> /tmp/suivi.txt; pkill Notifieur; open -n $A --args "Léa" "Photos" "Je t'envoie les photos ce soir."; sleep 15
cat /tmp/nf.txt /tmp/suivi.txt | sed 's/^---/ARBRE ---/' | cut -c1-420 | head -60
# Centre dans l'encoche : l'horloge doit l'ouvrir, celui d'Apple reste cache
pkill Notifieur; pkill -x MyNotch; sleep 1; defaults write local.mynotch.app appleCenter -bool false; mkdir -p /tmp/shots; defaults write com.apple.screencapture location /tmp/shots; defaults write local.mynotch.app keepScreenshots -bool true
open "$HOME/Applications/MyNotch.app"; sleep 7
for m in "Marie Dupont|Plans du chalet|Voici les plans corrigés avec les cotes demandées. Dis-moi si tout te convient." "Paul Martin|Réunion|On se voit à 14 h ?" "Léa||Je t'envoie les photos ce soir."; do pkill Notifieur; IFS='|' read a b c <<< "$m"; open -n $A --args "$a" "$b" "$c"; sleep 5; done
/tmp/suivi 22 > /tmp/suivi2.txt & sleep 8; /tmp/souris horloge 12 clic; sleep 2; screencapture -x /tmp/cap/c1-centre-encoche.png; screencapture -x /tmp/cap/m0-centre-encoche.png
/tmp/souris 60 90; sleep 1; screencapture -x /tmp/cap/c2-souris.png; /tmp/souris 0 700; sleep 1.5; screencapture -x /tmp/cap/c3-souris-partie.png
screencapture /tmp/shots/essai.png; sleep 1.5; screencapture -x /tmp/cap/c4-capture.png; xattr /tmp/shots/essai.png | sed 's/^/ARBRE xattr /'
sed 's/^ARBRE suivi/ARBRE centre/' /tmp/suivi2.txt | cut -c1-300 | head -20; echo "ARBRE apps $(defaults read local.mynotch.app alertApps | tr -d '\n')"
defaults delete local.mynotch.app appleCenter; defaults delete local.mynotch.app keepScreenshots; pkill Notifieur; pkill -x MyNotch; sleep 1; open "$HOME/Applications/MyNotch.app"; sleep 6
