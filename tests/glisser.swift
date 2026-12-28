// glisser x1 y1 x2 y2 [attente avant de lacher] : x compte depuis le centre de l'ecran
import AppKit
let a = CommandLine.arguments.dropFirst().map { Double($0)! }
let m = CGDisplayBounds(CGMainDisplayID()).width / 2
func e(_ t: CGEventType, _ x: Double, _ y: Double) {
  CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: m + x, y: y), mouseButton: .left)?.post(tap: .cghidEventTap); usleep(25000)
}
e(.mouseMoved, a[0], a[1]); usleep(200000); e(.leftMouseDown, a[0], a[1]); usleep(150000)
for i in 1...40 { let t = Double(i) / 40; e(.leftMouseDragged, a[0] + (a[2] - a[0]) * t, a[1] + (a[3] - a[1]) * t) }
if a.count > 4 { for i in 0..<Int(a[4] * 10) { e(.leftMouseDragged, a[2] + Double(i % 2), a[3]); usleep(75000) } }
e(.leftMouseUp, a[2], a[3])
usleep(400000)
