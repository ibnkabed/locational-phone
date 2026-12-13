import Foundation
import UniformTypeIdentifiers

// MARK: - Pairing record

/// The lockdown pairing record of this iPhone with the PC (the same one the PC app uses).
/// `tools\prepare-ipa.ps1` puts it inside the app as `pairing.plist`; it can also be imported from Files.
enum PairingStore {
    static var url: URL {
        let dir = URL.applicationSupportDirectory.appendingPathComponent("Pairing", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pairing.plist")
    }

    static let contentTypes: [UTType] = [
        .propertyList,
        UTType(filenameExtension: "mobiledevicepairing", conformingTo: .data) ?? .data,
        UTType(filenameExtension: "plist", conformingTo: .data) ?? .data,
    ]

    /// Path of a usable pairing record, copying the bundled one on first use.
    static func prepare() -> URL? {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { return url }
        if let bundled = Bundle.main.url(forResource: "pairing", withExtension: "plist") {
            try? fm.copyItem(at: bundled, to: url)
            protect()
            if fm.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    static var exists: Bool { prepare() != nil }

    static func importFile(_ source: URL) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)
        guard let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["HostCertificate"] != nil, plist["HostPrivateKey"] != nil else {
            throw LinkError(step: "This is not a pairing file", detail: "HostCertificate or HostPrivateKey is missing", code: -1)
        }
        try data.write(to: url, options: .atomic)
        protect()
    }

    static func remove() { try? FileManager.default.removeItem(at: url) }

    private static func protect() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: - Developer disk image files

/// The developer disk image files, downloaded once from doronz88/DeveloperDiskImage (as StikDebug does).
/// iOS 26.4+ uses the cryptex image; iOS 17.0–26.3 the personalized one.
enum DiskImageStore {
    static var directory: URL {
        URL.documentsDirectory.appendingPathComponent("DDI-\(DiskImageMethod.current.rawValue)", isDirectory: true)
    }

    private static let base = "https://github.com/doronz88/DeveloperDiskImage/raw/refs/heads/main/PersonalizedImages/"

    private static var files: [(name: String, folder: String)] {
        switch DiskImageMethod.current {
        case .cryptex:
            return ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache", "Image.dmg.cryptex_info", "Image.dmg.root_hash"]
                .map { (name: $0, folder: "Xcode_iOS_DDI_Cryptex") }
        case .personalized:
            return ["BuildManifest.plist", "Image.dmg", "Image.dmg.trustcache"]
                .map { (name: $0, folder: "Xcode_iOS_DDI_Personalized") }
        }
    }

    static var ready: Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.name).path) }
    }

    static func download(progress: @escaping (String) -> Void) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (index, file) in files.enumerated() {
            let target = directory.appendingPathComponent(file.name)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            progress("Downloading the developer disk image files \(index + 1) of \(files.count)…")
            guard let url = URL(string: base + file.folder + "/" + file.name) else { continue }
            let (temp, response) = try await URLSession.shared.download(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw LinkError(step: "Could not download \(file.name)", detail: "HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)", code: -1)
            }
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temp, to: target)
        }
    }
}

// MARK: - Settings

enum Settings {
    static let defaultIP = "10.7.0.1"

    static var deviceIP: String {
        get {
            let v = UserDefaults.standard.string(forKey: "deviceIP")?.trimmingCharacters(in: .whitespaces) ?? ""
            return v.isEmpty ? defaultIP : v
        }
        set { UserDefaults.standard.set(newValue, forKey: "deviceIP") }
    }
}
