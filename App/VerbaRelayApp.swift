import SwiftUI

@main
struct VerbaRelayApp: App {
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            HomeView(model: model)
        }
    }
}
