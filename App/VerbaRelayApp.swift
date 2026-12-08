import SwiftUI
import UIKit

@main
struct VerbaRelayApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            HomeView(model: model)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.becameActive() }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// iOS woke (or launched) the app because background transfers finished: the app's own
    /// session, or the share extension's after it was closed.
    func application(
        _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        // Created here at the latest, so its delegate is in place for the events.
        _ = AppModel.shared
        BackgroundTransfers.shared.reconnect(identifier, completion: completionHandler)
    }
}
