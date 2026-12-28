// Petite app qui envoie une vraie notification : titre, sous-titre, texte
import AppKit
import UserNotifications
final class D: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
  func applicationDidFinishLaunching(_ n: Notification) {
    let c = UNUserNotificationCenter.current(); c.delegate = self
    c.requestAuthorization(options: [.alert, .sound]) { ok, e in
      print("ARBRE notifieur autorise \(ok) \(String(describing: e))"); fflush(stdout)
      let a = CommandLine.arguments; guard ok, a.count > 3 else { return }
      let m = UNMutableNotificationContent(); m.title = a[1]; m.subtitle = a[2]; m.body = a[3]
      c.add(UNNotificationRequest(identifier: UUID().uuidString, content: m, trigger: nil)) { print("ARBRE notifieur envoye \(String(describing: $0))"); fflush(stdout) }
      DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
    }
  }
  func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) { h([.banner, .list]) }
}
let app = NSApplication.shared; app.setActivationPolicy(.accessory); let d = D(); app.delegate = d; app.run()
