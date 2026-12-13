import SwiftUI
import UIKit

@main
struct LocationalApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var engine = Engine()
    @StateObject private var places = PlaceStore()
    @StateObject private var watcher = LocationWatcher()
    @StateObject private var pass = Pass.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            Group {
                if pass.ok { ContentView() } else { LockedView() }
            }
                .environmentObject(engine)
                .environmentObject(places)
                .environmentObject(watcher)
                .environment(\.layoutDirection, .leftToRight)
                .environment(\.locale, Locale(identifier: "en_US"))
                .onAppear {
                    engine.watcher = watcher
                    engine.places = places
                    AppDelegate.engine = engine
                    watcher.start()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await pass.renewIfDue() } }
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
