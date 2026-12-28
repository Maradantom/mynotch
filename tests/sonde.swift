import AppKit
func v(_ e: AXUIElement, _ n: String) -> AnyObject? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &r) == .success ? r : nil }
func dump(_ e: AXUIElement, _ d: Int) {
  guard d < 12 else { return }
  var acts: CFArray?; AXUIElementCopyActionNames(e, &acts)
  var parts: [String] = []
  for n in ["AXRole","AXSubrole","AXIdentifier","AXDescription","AXTitle","AXValue","AXPosition","AXSize","AXStackingIdentifier"] {
    if let x = v(e, n) {
      if CFGetTypeID(x) == AXValueGetTypeID() { var p = CGPoint.zero; var s = CGSize.zero; if AXValueGetValue(x as! AXValue, .cgPoint, &p) { parts.append("pos=\(p)") } else if AXValueGetValue(x as! AXValue, .cgSize, &s) { parts.append("size=\(s)") } }
      else { parts.append("\(n)=\(x)") }
    }
  }
  print("ARBRE " + String(repeating: "  ", count: d) + parts.joined(separator: " | ") + " ACTIONS " + ((acts as? [String]) ?? []).map { $0.replacingOccurrences(of: "\n", with: "/") }.joined(separator: ","))
  for c in v(e, "AXChildren") as? [AXUIElement] ?? [] { dump(c, d + 1) }
}
print("ARBRE confiance \(AXIsProcessTrusted())")
guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first?.processIdentifier else { print("ARBRE pas de centre"); exit(0) }
let app = AXUIElementCreateApplication(pid)
let mode = CommandLine.arguments.last!
if mode == "horloge", let id = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.controlcenter").first?.processIdentifier {
  for bar in ["AXExtrasMenuBar", "AXMenuBar"] {
    guard let raw = v(AXUIElementCreateApplication(id), bar) else { print("ARBRE \(bar) absent"); continue }
    for item in v(raw as! AXUIElement, "AXChildren") as? [AXUIElement] ?? [] {
      var names: CFArray?; AXUIElementCopyAttributeNames(item, &names)
      print("ARBRE \(bar) " + ((names as? [String]) ?? []).filter { !["AXParent", "AXTopLevelUIElement", "AXWindow"].contains($0) }.map { n in "\(n)=\(v(item, n).map { "\($0)".prefix(60) } ?? "nil")" }.joined(separator: " | "))
    }
  }
  exit(0)
}
let wins = v(app, "AXWindows") as? [AXUIElement] ?? []
print("ARBRE fenetres \(wins.count) mode \(mode)")
for w in wins {
  dump(w, 0)
  if mode == "bouge" {
    var ok = DarwinBoolean(false); AXUIElementIsAttributeSettable(w, "AXPosition" as CFString, &ok)
    var p = CGPoint(x: 5000, y: 0); let r = AXUIElementSetAttributeValue(w, "AXPosition" as CFString, AXValueCreate(.cgPoint, &p)!)
    print("ARBRE deplacable \(ok) resultat \(r.rawValue)"); usleep(200000); dump(w, 0)
  }
}
