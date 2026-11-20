import UIKit
import UserNotifications

@MainActor
final class PushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    return true
  }
  func application(
    _ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    guard AppConfiguration.pushEnabled else { return }
    let token = deviceToken.map { String(format: "%02x", $0) }.joined()
    let id = UserDefaults.standard.string(forKey: "deviceID") ?? UUID().uuidString
    UserDefaults.standard.set(id, forKey: "deviceID")
    Task {
      let configured = Bundle.main.object(forInfoDictionaryKey: "APNS_ENVIRONMENT") as? String
      let environment = configured == "production" ? "production" : "sandbox"
      let _: EmptyResponse? = try? await APIClient.shared.request(
        "/me/devices/\(id)", method: "PUT",
        body: ["token": .string(token), "environment": .string(environment)])
    }
  }
  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    if let id = response.notification.request.content.userInfo["event_id"] as? String {
      await MainActor.run {
        NotificationCenter.default.post(name: Notification.Name("findudu.pushEvent"), object: id)
      }
    }
  }
}
