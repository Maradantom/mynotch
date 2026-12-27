#!/bin/bash
# Lance sur un Mac de GitHub : pilote MyNotch et montre des captures dans le journal.
set -u
mkdir -p /tmp/cap; cd /tmp
cat > souris.swift <<'S'
import AppKit
let a = CommandLine.arguments
let w = CGDisplayBounds(CGMainDisplayID()).width
let p = CGPoint(x: w / 2 + Double(a[1])!, y: Double(a[2])!)
for i in 0..<5 {
  CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: p.x + Double(i), y: p.y), mouseButton: .left)?.post(tap: .cghidEventTap)
  usleep(60000)
}
if a.count > 3 {
  for t in [CGEventType.leftMouseDown, .leftMouseUp] {
    CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
    usleep(80000)
  }
}
S
cat > lecteur.swift <<'S'
import AppKit
import MediaPlayer
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let c = MPRemoteCommandCenter.shared()
let info = MPNowPlayingInfoCenter.default()
func log(_ s: String) { FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!) }
for (n, k) in [("play", c.playCommand), ("pause", c.pauseCommand), ("toggle", c.togglePlayPauseCommand), ("next", c.nextTrackCommand), ("previous", c.previousTrackCommand)] {
  k.addTarget { _ in log("COMMANDE RECUE \(n)"); return .success }
}
let image = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); NSColor.systemPink.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 60, dy: 60)).fill(); return true }
info.nowPlayingInfo = [MPMediaItemPropertyTitle: "Get Lucky", MPMediaItemPropertyArtist: "Daft Punk", MPMediaItemPropertyPlaybackDuration: 200.0, MPNowPlayingInfoPropertyElapsedPlaybackTime: 60.0, MPNowPlayingInfoPropertyPlaybackRate: 1.0,
  MPMediaItemPropertyArtwork: MPMediaItemArtwork(boundsSize: image.size) { _ in image }]
info.playbackState = .playing
app.run()
S
swiftc souris.swift -o souris; swiftc lecteur.swift -o lecteur
photo() { screencapture -x "/tmp/cap/$1.png"; }
sleep 6
osascript -e 'set volume output volume 35' ; sleep 0.5; photo volume; sleep 3
./lecteur > lecteur.log 2>&1 & 
sleep 3; photo titre; sleep 4; photo musique
osascript -l JavaScript -e "$(awk '/script = """/{f=1;next} /^    """/{f=0} f' "$GITHUB_WORKSPACE/installer-mynotch.sh" | sed 's/\\\\n/\\n/; s/i < 300/i < 2/')" | cut -c1-300
./souris 0 5; sleep 2; photo accueil
./souris -68 131 clic; sleep 1; ./souris -20 131 clic; sleep 1; ./souris -118 131 clic; sleep 1
./souris 0 120 clic; sleep 0.3
printf 'https://github.com/Maradantom/mynotch' | pbcopy; sleep 1.5; printf 'Penser au moodboard du salon' | pbcopy; sleep 1.5
cat > clavier.swift <<'S'
import AppKit
for c in "Idee bois" {
  let k = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)!
  var u = Array(String(c).utf16); k.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u)
  k.post(tap: .cghidEventTap); usleep(40000)
}
S
swiftc clavier.swift -o clavier; ./clavier; sleep 1
./souris -270 14 clic; sleep 1.5; photo fichiers
./souris -240 14 clic; sleep 1; photo presse
./souris -210 14 clic; sleep 1; ./souris -200 90 clic; sleep 0.5; ./clavier; sleep 1; echo "NOTE LUE 1 CLIC : $(defaults read local.mynotch.app note)"; ./souris -200 90 clic; sleep 0.5; ./clavier; sleep 1; photo notes
echo "NOTE LUE 2 CLICS : $(defaults read local.mynotch.app note)"
./souris 0 500 clic; sleep 1; photo ferme2; ./souris 0 5; sleep 1.5
./souris -180 14 clic; sleep 1; photo minuteur
./souris -150 14 clic; sleep 1; photo temps
./souris -120 14 clic; sleep 3.5; photo outils
./souris 0 600; sleep 2; photo ferme
echo "VERSION : $(defaults read "$HOME/Applications/MyNotch.app/Contents/Info.plist" CFBundleShortVersionString)"
pkill -x MyNotch; sleep 1
python3 - <<'Q'
import json,subprocess
l=dict(scale=1.3,openRadius=48.0,flare=22.0,closedWidth=30.0,closedHeight=6.0,closedRadius=16.0,border=3.0,borderOpacity=0.9,borderFromMusic=False,borderWhenClosed=True,red=1.0,green=0.45,blue=0.2,shadow=True)
subprocess.run(['defaults','write','local.mynotch.app','look','-data',json.dumps(l).encode().hex()])
Q
open "$HOME/Applications/MyNotch.app"; sleep 9; photo z1-ferme; ./souris 0 5; sleep 2; photo z2-accueil
./souris -309 14 clic; sleep 1; photo z3-notes; ./souris -219 14 clic; sleep 3; photo z4-outils
./souris 405 14 clic; sleep 2; screencapture -x /tmp/cap/z5-reglages.png
./souris 100 385 clic; sleep 1.5; screencapture -x /tmp/cap/z6-reglages.png
pgrep -x MyNotch && echo "TOUJOURS OUVERT"
ps -o %cpu,rss,command -p "$(pgrep -x MyNotch)"
cat lecteur.log
for f in /tmp/cap/*.png; do
  python3 - "$f" <<'P'
import subprocess,sys,base64,re
f=sys.argv[1]
o=subprocess.run(['sips','-g','pixelWidth','-g','pixelHeight',f],capture_output=True,text=True).stdout
w,h=map(int,re.findall(r': (\d+)',o))
s=f.replace('.png','.jpg')
subprocess.run(['sips','-c',str(min(h,900 if 'reglages' in f else 330)),'1000','--cropOffset','1',str((w-1000)//2),'-s','format','jpeg','-s','formatOptions','70',f,'--out',s],capture_output=True)
b=base64.b64encode(open(s,'rb').read()).decode()
n=f.split('/')[-1][:-4]
print('TAILLE',n,w,h)
for i in range(0,len(b),4000): print('IMG',n,b[i:i+4000])
P
done
