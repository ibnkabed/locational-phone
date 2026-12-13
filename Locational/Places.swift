import Foundation
import CoreLocation

struct Place: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var lat: Double
    var lon: Double
    var favorite: Bool = false
    var pinned: Bool = false
    var used: Date = .distantPast

    var coordinate: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }

    func distance(to other: CLLocationCoordinate2D) -> CLLocationDistance {
        CLLocation(latitude: lat, longitude: lon).distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude))
    }
}

/// Saved places: the favorites (one pinned) and every place used, as in the PC app.
/// A place within 50 m of a saved one is the same place.
@MainActor
final class PlaceStore: ObservableObject {
    @Published private(set) var places: [Place] = []

    /// A fresh install starts with no saved places.
    static let seed: [Place] = []

    private let key = "places.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([Place].self, from: data) {
            places = saved
        } else {
            places = Self.seed
            save()
        }
    }

    var pinned: Place? { places.first(where: { $0.pinned }) }
    var favorites: [Place] { places.filter { $0.favorite }.sorted { ($0.pinned ? 0 : 1, $0.name) < ($1.pinned ? 0 : 1, $1.name) } }
    var recents: [Place] { places.filter { !$0.favorite }.sorted { $0.used > $1.used }.prefix(12).map { $0 } }

    func same(as c: CLLocationCoordinate2D) -> Place? {
        places.first(where: { $0.distance(to: c) <= 50 })
    }

    /// Every place used is saved at once.
    func markUsed(_ c: CLLocationCoordinate2D, name: String) {
        if let i = places.firstIndex(where: { $0.distance(to: c) <= 50 }) {
            places[i].used = Date()
            if places[i].name.isEmpty || places[i].name.hasPrefix("Point ") { places[i].name = name }
        } else {
            places.append(Place(name: name, lat: c.latitude, lon: c.longitude, used: Date()))
        }
        save()
    }

    func toggleFavorite(_ c: CLLocationCoordinate2D, name: String) {
        if let i = places.firstIndex(where: { $0.distance(to: c) <= 50 }) {
            places[i].favorite.toggle()
            if !places[i].favorite { places[i].pinned = false }
        } else {
            places.append(Place(name: name, lat: c.latitude, lon: c.longitude, favorite: true))
        }
        save()
    }

    func pin(_ place: Place) {
        for i in places.indices { places[i].pinned = places[i].id == place.id }
        if let i = places.firstIndex(where: { $0.id == place.id }) { places[i].favorite = true }
        save()
    }

    func rename(_ place: Place, to name: String) {
        guard let i = places.firstIndex(where: { $0.id == place.id }) else { return }
        places[i].name = name
        save()
    }

    func delete(_ place: Place) {
        places.removeAll { $0.id == place.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(places) { UserDefaults.standard.set(data, forKey: key) }
    }
}

// MARK: - Map links

/// Google Maps and Apple Maps links (ported from the PC app's `locational/maplinks.py`).
/// Coordinates already in a link are used as they are; a short link is followed and its page read.
enum MapLinks {
    private static let num = #"(-?\d{1,3}\.\d+)"#
    private static let patterns: [NSRegularExpression] = [
        "!3d" + num + "!4d" + num,
        "@" + num + "," + num,
        #"[?&](?:q|ll|sll|query|center|destination|daddr|coordinate)="# + num + #"(?:,|%2C)\+?"# + num,
        "center=" + num + "%2C" + num,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let hosts = ["maps.app.goo.gl", "goo.gl", "maps.google.com", "www.google.com", "google.com",
                                "maps.apple.com", "maps.apple", "www.google.com.sa", "google.com.sa"]

    static func isLink(_ text: String) -> Bool {
        guard let u = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = u.host?.lowercased() else { return false }
        return hosts.contains(host)
    }

    static func coordinates(in text: String) -> CLLocationCoordinate2D? {
        let range = NSRange(text.startIndex..., in: text)
        for p in patterns {
            guard let m = p.firstMatch(in: text, range: range),
                  let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text),
                  let lat = Double(text[r1]), let lon = Double(text[r2]) else { continue }
            if (-90...90).contains(lat), (-180...180).contains(lon), !(lat == 0 && lon == 0) {
                return .init(latitude: lat, longitude: lon)
            }
        }
        return nil
    }

    static func name(in url: URL) -> String {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if let q = comps?.queryItems?.first(where: { $0.name == "q" || $0.name == "name" })?.value,
           coordinates(in: "?q=" + q.replacingOccurrences(of: " ", with: "")) == nil {
            return String(q.split(separator: ",").first ?? "").trimmingCharacters(in: .whitespaces)
        }
        let parts = url.pathComponents
        if let i = parts.firstIndex(of: "place"), i + 1 < parts.count {
            return String(parts[i + 1].replacingOccurrences(of: "+", with: " ").split(separator: ",").first ?? "")
        }
        return ""
    }

    static func resolve(_ link: String) async throws -> (CLLocationCoordinate2D, String) {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLink(text), let url = URL(string: text) else {
            throw LinkError(step: "Not a map link", detail: "", code: -1)
        }
        if let c = coordinates(in: text) { return (c, name(in: url)) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Safari/537.36",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await URLSession.shared.data(for: request)
        let final = response.url ?? url
        let page = String(decoding: data.prefix(600_000), as: UTF8.self)
        if let c = coordinates(in: final.absoluteString) ?? coordinates(in: page) {
            return (c, name(in: final))
        }
        throw LinkError(step: "No coordinates found in the link", detail: "", code: -1)
    }
}
