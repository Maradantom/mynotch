import AppKit
let a = CommandLine.arguments
let w = CGDisplayBounds(CGMainDisplayID()).width
let p = CGPoint(x: a[1] == "horloge" ? w - 75 : w / 2 + Double(a[1])!, y: Double(a[2])!)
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
