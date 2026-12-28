// Affiche les actions de la banniere visible et accepte une demande d'autorisation
import AppKit
func v(_ e: AXUIElement, _ n: String) -> AnyObject? { var r: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &r) == .success ? r : nil }
func go(_ e: AXUIElement, _ d: Int) {
  let k = v(e, "AXSubrole") as? String ?? ""
  if k.hasPrefix("AXNotificationCenter") {
    var n: CFArray?; AXUIElementCopyActionNames(e, &n); let names = n as? [String] ?? []
    print("ARBRE banniere \(k) \(v(e, "AXDescription") ?? "" as AnyObject) : \(names.map { $0.replacingOccurrences(of: "\n", with: " ").prefix(40) })")
    if let a = names.first(where: { $0.hasPrefix("Name:Allow") }) { print("ARBRE accepte \(AXUIElementPerformAction(e, a as CFString).rawValue)") }
  }
  if d < 10 { for c in v(e, "AXChildren") as? [AXUIElement] ?? [] { go(c, d + 1) } }
}
if let p = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.notificationcenterui").first { for w in v(AXUIElementCreateApplication(p.processIdentifier), "AXWindows") as? [AXUIElement] ?? [] { go(w, 0) } }
