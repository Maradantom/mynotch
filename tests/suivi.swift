// suivi secondes : note chaque changement des fenetres du centre de notifications (toutes les 4 ms)
import AppKit
let end = Date().addingTimeInterval(Double(CommandLine.arguments[1])!), start = Date()
var last = ""
while Date() < end {
  let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
  let mine = list.filter { ["Notification Center", "NotificationCenter", "Centre de notifications"].contains($0[kCGWindowOwnerName as String] as? String ?? "") }
  let text = mine.map { w -> String in
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return "\(w[kCGWindowNumber as String]!) x\(Int(b["X"] ?? -1)) l\(Int(b["Width"] ?? -1)) niv\(w[kCGWindowLayer as String]!) alpha\(w[kCGWindowAlpha as String]!) visible\(w[kCGWindowIsOnscreen as String] ?? 0)"
  }.joined(separator: " ; ")
  if text != last { last = text; print(String(format: "ARBRE suivi %.3f ", Date().timeIntervalSince(start)) + text); fflush(stdout) }
  usleep(4000)
}
