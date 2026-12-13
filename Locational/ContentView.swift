import SwiftUI
import MapKit
import CoreLocation

let brandBlue = Color(red: 10 / 255, green: 132 / 255, blue: 1)

struct ContentView: View {
    @EnvironmentObject private var engine: Engine
    @EnvironmentObject private var places: PlaceStore
    @EnvironmentObject private var watcher: LocationWatcher

    @State private var camera: MapCameraPosition = .automatic
    @State private var selected: CLLocationCoordinate2D?
    @State private var selectedName = ""
    @State private var query = ""
    @State private var searching = false
    @State private var results: [MKMapItem] = []
    @State private var showResults = false
    @State private var searchError = ""
    @State private var showPlaces = false
    @State private var showSettings = false
    @AppStorage("delaySeconds") private var delaySeconds = 5
    @AppStorage("durationSeconds") private var durationSeconds = 5
    @AppStorage("autoReturn") private var autoReturn = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                map
                    .frame(maxHeight: .infinity)
                panel
            }
            .ignoresSafeArea(edges: .top)
            .overlay(alignment: .top) { searchBar }
            .sheet(isPresented: $showResults) { resultsSheet }
            .sheet(isPresented: $showPlaces) {
                PlacesView { place in
                    choose(place.coordinate, name: place.name, move: true)
                    showPlaces = false
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView().environment(\.layoutDirection, .leftToRight)
            }
            .onAppear {
                if selected == nil, let pin = places.pinned {
                    choose(pin.coordinate, name: pin.name, move: true)
                }
            }
        }
    }

    // MARK: - Map

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let selected {
                    Marker(selectedName.isEmpty ? "Chosen place" : selectedName, coordinate: selected)
                        .tint(.red)
                }
                if let sim = engine.simulatedPoint {
                    Annotation("Changed location", coordinate: sim) {
                        Image(systemName: "location.circle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.white, brandBlue)
                            .shadow(radius: 3)
                    }
                }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
            }
            .onTapGesture { point in
                guard let c = proxy.convert(point, from: .local) else { return }
                choose(c, name: "", move: false)
            }
        }
    }

    // MARK: - Search

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search a place, paste a map link or coordinates", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await search() } }
                .accessibilityIdentifier("search")
            if searching { ProgressView() }
            if !query.isEmpty {
                Button { query = ""; searchError = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            }
            Button { showSettings = true } label: {
                Image(systemName: "gearshape.fill").foregroundStyle(brandBlue)
            }
            .accessibilityIdentifier("settings")
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(alignment: .bottomLeading) {
            if !searchError.isEmpty {
                Text(searchError).font(.footnote).foregroundStyle(.red)
                    .padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .offset(y: 36)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 54)
    }

    private var resultsSheet: some View {
        NavigationStack {
            List(results, id: \.self) { item in
                Button {
                    choose(item.placemark.coordinate, name: item.name ?? query, move: true)
                    showResults = false
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name ?? "Place").font(.body)
                        Text(item.placemark.title ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Search results")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
        .environment(\.layoutDirection, .leftToRight)
    }

    private func search() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        searchError = ""
        searching = true
        defer { searching = false }
        if MapLinks.isLink(text) {
            do {
                let (c, name) = try await MapLinks.resolve(text)
                choose(c, name: name, move: true)
                query = ""
            } catch {
                searchError = error.localizedDescription
            }
            return
        }
        if let c = MapLinks.coordinates(in: "@" + text.replacingOccurrences(of: " ", with: "")) {
            choose(c, name: "", move: true)
            query = ""
            return
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        if let here = watcher.current?.coordinate {
            request.region = MKCoordinateRegion(center: here, latitudinalMeters: 300_000, longitudinalMeters: 300_000)
        }
        do {
            let response = try await MKLocalSearch(request: request).start()
            results = response.mapItems
            if results.count == 1, let only = results.first {
                choose(only.placemark.coordinate, name: only.name ?? text, move: true)
            } else if results.isEmpty {
                searchError = "No results"
            } else {
                showResults = true
            }
        } catch {
            searchError = "No results"
        }
    }

    private func choose(_ c: CLLocationCoordinate2D, name: String, move: Bool) {
        selected = c
        if let saved = places.same(as: c), name.isEmpty || saved.favorite {
            selectedName = saved.name
        } else {
            selectedName = name
        }
        if move {
            withAnimation {
                camera = .region(MKCoordinateRegion(center: c, latitudinalMeters: 1200, longitudinalMeters: 1200))
            }
        }
        if selectedName.isEmpty {
            Task {
                let geocoder = CLGeocoder()
                let marks = try? await geocoder.reverseGeocodeLocation(CLLocation(latitude: c.latitude, longitude: c.longitude),
                                                                    preferredLocale: Locale(identifier: "en_US"))
                guard selected?.latitude == c.latitude, selected?.longitude == c.longitude else { return }
                let m = marks?.first
                selectedName = m?.name ?? m?.locality ?? "Point \(Engine.format(c))"
            }
        }
    }

    // MARK: - Panel

    private var panel: some View {
        ScrollView {
            VStack(spacing: 12) {
                statusCard
                placeRow
                favoritesRow
                timerCard
                buttons
                reportedRow
            }
            .padding(14)
        }
        .frame(maxHeight: 430)
        .background(Color(.systemGroupedBackground))
    }

    private var statusCard: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            HStack(alignment: .top, spacing: 10) {
                Circle().fill(statusColor).frame(width: 12, height: 12).padding(.top, 5)
                VStack(alignment: .leading, spacing: 4) {
                    Text(statusLine(now: context.date)).font(.headline)
                        .accessibilityIdentifier("status")
                    if !engine.lastError.isEmpty {
                        Text(engine.lastError).font(.footnote).foregroundStyle(.red)
                    }
                }
                Spacer()
            }
            .padding(12)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var statusColor: Color {
        switch engine.phase {
        case .idle: return engine.lastError.isEmpty ? .gray : .red
        case .waiting, .changing: return .orange
        case .changed: return brandBlue
        case .returning: return .orange
        }
    }

    private func statusLine(now: Date) -> String {
        switch engine.phase {
        case .idle:
            return engine.status
        case .waiting(let until):
            let s = max(0, Int(ceil(until.timeIntervalSince(now))))
            return s > 0 ? "The location changes in \(s) s" : "Changing the location…"
        case .changing:
            return "Changing the location…"
        case .changed(let returnAt):
            let name = engine.simulatedName.isEmpty ? "" : " to \(engine.simulatedName)"
            guard let returnAt else { return "Location changed\(name)" }
            let s = max(0, Int(ceil(returnAt.timeIntervalSince(now))))
            return "Location changed\(name) — back in \(s) s"
        case .returning:
            return "Returning the real location…"
        }
    }

    private var placeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "mappin.circle.fill").font(.title2).foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(selected == nil ? "Tap the map or search to choose a place" : (selectedName.isEmpty ? "Chosen place" : selectedName))
                    .font(.subheadline.weight(.semibold))
                if let selected {
                    Text(Engine.format(selected)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityIdentifier("coordinates")
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            Spacer()
            if let selected {
                let fav = places.same(as: selected)?.favorite ?? false
                Button {
                    places.toggleFavorite(selected, name: selectedName.isEmpty ? "Point \(Engine.format(selected))" : selectedName)
                } label: {
                    Image(systemName: fav ? "star.fill" : "star").font(.title3).foregroundStyle(fav ? Color.yellow : Color.secondary)
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    private var favoritesRow: some View {
        HStack(spacing: 8) {
            if let pin = places.pinned {
                Button {
                    choose(pin.coordinate, name: pin.name, move: true)
                } label: {
                    Label(pin.name, systemImage: "pin.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(brandBlue.opacity(0.12), in: Capsule())
                        .foregroundStyle(brandBlue)
                }
            }
            Spacer()
            Button { showPlaces = true } label: {
                Label("Favorites and recent", systemImage: "star.circle")
                    .font(.subheadline)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            }
            .accessibilityIdentifier("places")
        }
    }

    private var timerCard: some View {
        VStack(spacing: 10) {
            SecondsField(title: "Change after", value: $delaySeconds, range: 0...3600)
            Toggle("Return the real location automatically", isOn: $autoReturn).tint(brandBlue)
            if autoReturn {
                SecondsField(title: "Return the real location after", value: $durationSeconds, range: 1...86_400)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .disabled(engine.isPending)
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button {
                guard let selected else { return }
                let name = selectedName.isEmpty ? "Point \(Engine.format(selected))" : selectedName
                engine.start(selected, name: name, delay: delaySeconds, duration: autoReturn ? durationSeconds : nil)
            } label: {
                Text(engine.isPending ? "In progress…" : "Change the location")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(.borderedProminent)
            .tint(brandBlue)
            .disabled(selected == nil || engine.isPending)
            .accessibilityIdentifier("start")

            Button {
                engine.returnNow()
            } label: {
                Text("Return the real location")
                    .font(.headline)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.red.opacity(0.35), lineWidth: 1))
            }
            .disabled(engine.phase == .returning)
            .accessibilityIdentifier("return")
        }
    }

    private var reportedRow: some View {
        HStack(spacing: 8) {
            Image(systemName: watcher.simulated ? "location.fill.viewfinder" : "location.fill")
                .foregroundStyle(watcher.simulated ? brandBlue : .green)
            if let here = watcher.current?.coordinate {
                Text("The phone reads now: ").font(.caption)
                + Text(Engine.format(here)).font(.caption.monospacedDigit())
                + Text(watcher.simulated ? " (changed)" : " (real)").font(.caption.weight(.semibold))
            } else {
                Text(watcher.authorization == .denied ? "Location permission denied: allow it in Settings" : "Waiting for a location reading…")
                    .font(.caption)
            }
            Spacer()
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }
}

/// Seconds with − / + and quick picks.
struct SecondsField: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    private let picks = [5, 10, 30, 60, 300]

    init(title: String, value: Binding<Int>, range: ClosedRange<Int>) {
        self.title = title
        self._value = value
        self.range = range
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline)
                Spacer()
                Button { value = max(range.lowerBound, value - 1) } label: { Image(systemName: "minus.circle.fill") }
                Text(Self.describe(value)).font(.body.monospacedDigit().weight(.semibold)).frame(minWidth: 70)
                Button { value = min(range.upperBound, value + 1) } label: { Image(systemName: "plus.circle.fill") }
            }
            .font(.title3)
            .foregroundStyle(brandBlue)
            HStack(spacing: 6) {
                ForEach(picks.filter { range.contains($0) }, id: \.self) { s in
                    Button(Self.describe(s)) { value = s }
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(value == s ? brandBlue.opacity(0.18) : Color(.tertiarySystemFill), in: Capsule())
                        .foregroundStyle(value == s ? brandBlue : .primary)
                }
            }
        }
    }

    static func describe(_ s: Int) -> String {
        if s < 60 { return "\(s) s" }
        if s % 60 == 0 { return "\(s / 60) min" }
        return "\(s / 60) min \(s % 60) s"
    }
}
