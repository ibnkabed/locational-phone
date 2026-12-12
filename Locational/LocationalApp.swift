import SwiftUI
import UIKit

@main
struct LocationalApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var engine = Engine()
    @StateObject private var places = PlaceStore()
    @StateObject private var watcher = LocationWatcher()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(engine)
                .environmentObject(places)
                .environmentObject(watcher)
                .environment(\.layoutDirection, .rightToLeft)
                .environment(\.locale, Locale(identifier: "ar"))
                .onAppear {
                    engine.watcher = watcher
                    engine.places = places
                    AppDelegate.engine = engine
                    watcher.start()
                }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    @MainActor static weak var engine: Engine?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        DeviceLink.startLogger()
        _ = PairingStore.prepare()
        return true
    }

    /// The app really closing returns the real location, as every real stop does in the PC app.
    func applicationWillTerminate(_ application: UIApplication) {
        MainActor.assumeIsolated {
            AppDelegate.engine?.resetBeforeExit()
        }
    }
}
