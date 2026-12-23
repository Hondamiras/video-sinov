import SwiftUI
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // iOS ilovani yuklash tugaganda fonda ham uyg'otadi, shuning uchun model shu yerda tayyorlanadi.
        AppModel.shared.start()
        return true
    }

    func application(
        _ application: UIApplication,
        handleEventsForBackgroundURLSession identifier: String,
        completionHandler: @escaping () -> Void
    ) {
        AppModel.shared.downloader.backgroundCompletion = completionHandler
    }
}

@main
struct VideoSinovApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                // Ilovalar almashtirgichida videolar ko'rinib qolmasin.
                if phase != .active {
                    Color(.systemBackground).ignoresSafeArea()
                    Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .environmentObject(model)
            .onChange(of: phase) { value in
                if value == .background { model.lock() }
            }
        }
    }
}
