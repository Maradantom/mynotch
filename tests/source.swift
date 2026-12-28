// Petite fenetre d'ou l'on peut glisser un vrai fichier
import AppKit
final class V: NSView, NSDraggingSource {
  func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { .copy }
  func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation o: NSDragOperation) { print("DEPOT operation \(o.rawValue)"); fflush(stdout) }
  override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
  override func mouseDown(with e: NSEvent) {}
  override func mouseDragged(with e: NSEvent) {
    let i = NSDraggingItem(pasteboardWriter: URL(fileURLWithPath: "/tmp/exemples/Depot.txt") as NSURL)
    i.setDraggingFrame(NSRect(x: 40, y: 40, width: 40, height: 40), contents: NSWorkspace.shared.icon(forFile: "/tmp/exemples/Depot.txt"))
    beginDraggingSession(with: [i], event: e, source: self)
  }
}
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
let f = NSScreen.main!.frame
let w = NSWindow(contentRect: NSRect(x: f.midX - 60, y: f.maxY - 720, width: 120, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
w.backgroundColor = .systemGreen; w.level = .floating; w.contentView = V(); w.orderFrontRegardless(); app.run()
