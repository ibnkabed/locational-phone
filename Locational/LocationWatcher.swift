import Foundation
import CoreLocation

/// Reads the location the phone reports now (so the change and the return can be seen), and keeps the app
/// running in the background while a timer is pending: background location updates hold the process alive.
@MainActor
final class LocationWatcher: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var current: CLLocation?
    @Published private(set) var simulated = false
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined

    private let manager = CLLocationManager()
    private var keepingAlive = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        authorization = manager.authorizationStatus
    }

    func start() {
        if manager.authorizationStatus == .notDetermined {
            manager.requestWhenInUseAuthorization()
        }
        manager.startUpdatingLocation()
    }

    /// While a change or a timed return is pending, the app must not be suspended.
    func keepAlive(_ on: Bool) {
        guard on != keepingAlive else { return }
        keepingAlive = on
        manager.allowsBackgroundLocationUpdates = on
        manager.showsBackgroundLocationIndicator = on
        if on { manager.startUpdatingLocation() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        let isSimulated = last.sourceInformation?.isSimulatedBySoftware ?? false
        Task { @MainActor in
            self.current = last
            self.simulated = isSimulated
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor in
            self.authorization = status
            if status == .authorizedWhenInUse || status == .authorizedAlways {
                self.manager.startUpdatingLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        NSLog("[Locational] location error: %@", error.localizedDescription)
    }
}
