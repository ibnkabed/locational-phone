import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var engine: Engine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var ip = Settings.deviceIP
    @State private var pairingReady = PairingStore.exists
    @State private var importing = false
    @State private var importError = ""
    @State private var diskReady = DiskImageStore.ready

    private let localDevVPN = URL(string: "https://apps.apple.com/app/id6755608044")!

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("1. Open LocalDevVPN and press Connect (no internet traffic goes through it).\n2. Open Locational, choose the place and the timer, and press «Change the location».\n3. «Return the real location» brings the real location back at once.")
                        .font(.footnote)
                    Button("Open LocalDevVPN in the App Store") { openURL(localDevVPN) }
                } header: { Text("How it works") }

                Section {
                    HStack {
                        Text("Pairing file")
                        Spacer()
                        Text(pairingReady ? "Present" : "Missing").foregroundStyle(pairingReady ? Color.green : Color.red)
                    }
                    Button(pairingReady ? "Replace the pairing file" : "Import a pairing file") { importing = true }
                    if !importError.isEmpty { Text(importError).font(.footnote).foregroundStyle(.red) }
                    Text("Locational Phone for Windows puts it inside the app when it installs it. If the phone’s passcode changes or Trust is removed, install the app again from Locational Phone for Windows.")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: { Text("Pairing") }

                Section {
                    HStack {
                        Text("Phone address")
                        Spacer()
                        TextField(Settings.defaultIP, text: $ip)
                            .multilineTextAlignment(.leading)
                            .keyboardType(.numbersAndPunctuation)
                            .environment(\.layoutDirection, .leftToRight)
                            .frame(maxWidth: 160)
                            .onSubmit { Settings.deviceIP = ip }
                    }
                    if ip != Settings.defaultIP {
                        Button("Reset to \(Settings.defaultIP)") { ip = Settings.defaultIP; Settings.deviceIP = ip }
                    }
                } header: { Text("Connection") } footer: { Text("10.7.0.1 is this phone itself, through LocalDevVPN.") }

                Section {
                    HStack {
                        Text("Developer disk image files")
                        Spacer()
                        Text(diskReady ? "Downloaded" : "Downloaded when needed").foregroundStyle(.secondary)
                    }
                    if !engine.diskImageNote.isEmpty { Text(engine.diskImageNote).font(.footnote) }
                    Button("Check the connection (mounts the developer disk image if needed)") {
                        Settings.deviceIP = ip
                        engine.test()
                    }
                    .disabled(engine.isPending)
                    Text(engine.status).font(.footnote).foregroundStyle(.secondary)
                    if !engine.lastError.isEmpty { Text(engine.lastError).font(.footnote).foregroundStyle(.red) }
                } header: { Text("Check") } footer: {
                    Text("After each restart of the phone, the developer disk image is mounted once by itself (needs the internet).")
                }

                Section {
                    if engine.log.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
                    ForEach(engine.log) { line in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.time.formatted(date: .omitted, time: .standard)).font(.caption2).foregroundStyle(.secondary)
                            Text(line.text).font(.footnote).foregroundStyle(line.isError ? Color.red : Color.primary)
                        }
                    }
                } header: { Text("Log") }

                Section {
                    Text("Locational \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { Settings.deviceIP = ip; dismiss() }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: PairingStore.contentTypes) { result in
                switch result {
                case .success(let url):
                    do {
                        try PairingStore.importFile(url)
                        importError = ""
                        pairingReady = true
                    } catch {
                        importError = error.localizedDescription
                    }
                case .failure(let error):
                    importError = error.localizedDescription
                }
            }
            .onChange(of: engine.diskImageNote) { diskReady = DiskImageStore.ready }
        }
    }
}
