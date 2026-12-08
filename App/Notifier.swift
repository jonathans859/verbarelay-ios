import UIKit
import UserNotifications

/// The app's side of notifications: permission, posting for jobs that end while the app
/// isn't on screen, and opening a job's transcript from a tap. Jobs finished without the
/// app open (`BackgroundFinisher`, the share extension) post through `JobNotifications`.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Installs the delegate. Called at launch, so a tap on a notification that launches
    /// the app finds it in place.
    func install() {
        UNUserNotificationCenter.current().delegate = self
    }

    /// Asks if the user hasn't decided yet (iOS shows the prompt only to an app on screen).
    /// Returns whether notifications are allowed; nil while the user hasn't decided.
    func askIfNeeded() async -> Bool? {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
        return await JobNotifications.allowed()
    }

    /// Posts unless VerbaRelay is on screen, where the transcription view says it itself.
    func post(title: String, body: String, id: UUID) {
        guard UIApplication.shared.applicationState != .active else { return }
        JobNotifications.post(title: title, body: body, jobID: id)
    }

    // MARK: UNUserNotificationCenterDelegate

    /// A banner for a job whose transcript is on screen would say it twice; any other
    /// (finished in the background while the app was open elsewhere) is shown.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let job = notification.request.content.userInfo[JobNotifications.jobKey] as? String
        Task { @MainActor in
            let onScreen = UIApplication.shared.applicationState == .active
                && AppModel.shared.transcription?.jobID.uuidString == job
            completionHandler(onScreen ? [] : [.banner, .list, .sound])
        }
    }

    /// A tap opens the job's transcript.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let job = (response.notification.request.content.userInfo[JobNotifications.jobKey] as? String)
            .flatMap(UUID.init(uuidString:))
        Task { @MainActor in
            if let job, response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                AppModel.shared.open(job)
            }
            completionHandler()
        }
    }
}
