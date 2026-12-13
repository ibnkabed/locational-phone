import SwiftUI

/// The favorites (one pinned in the main view) and the places used before.
struct PlacesView: View {
    @EnvironmentObject private var places: PlaceStore
    @Environment(\.dismiss) private var dismiss
    let onPick: (Place) -> Void

    @State private var renaming: Place?
    @State private var newName = ""

    init(onPick: @escaping (Place) -> Void) {
        self.onPick = onPick
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Favorites") {
                    if places.favorites.isEmpty {
                        Text("No favorites yet: tap the star beside the chosen place.").foregroundStyle(.secondary)
                    }
                    ForEach(places.favorites) { place in row(place) }
                }
                Section("Recent places") {
                    if places.recents.isEmpty {
                        Text("Every place you use is saved here.").foregroundStyle(.secondary)
                    }
                    ForEach(places.recents) { place in row(place) }
                }
            }
            .navigationTitle("Places")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .alert("Place name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $newName)
                Button("Save") {
                    if let p = renaming, !newName.trimmingCharacters(in: .whitespaces).isEmpty {
                        places.rename(p, to: newName.trimmingCharacters(in: .whitespaces))
                    }
                    renaming = nil
                }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
    }

    private func row(_ place: Place) -> some View {
        Button { onPick(place) } label: {
            HStack {
                Image(systemName: place.pinned ? "pin.fill" : (place.favorite ? "star.fill" : "clock"))
                    .foregroundStyle(place.pinned ? brandBlue : (place.favorite ? Color.yellow : Color.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name).foregroundStyle(.primary)
                    Text(Engine.format(place.coordinate)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { places.delete(place) } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            if place.favorite && !place.pinned {
                Button { places.pin(place) } label: { Label("Pin", systemImage: "pin") }.tint(brandBlue)
            }
            Button { newName = place.name; renaming = place } label: { Label("Rename", systemImage: "pencil") }.tint(.orange)
        }
    }
}
