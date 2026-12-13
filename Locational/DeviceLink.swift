// The link to this iPhone's own developer services, over idevice (github.com/jkcoxson/idevice).
//
// It is the method of the PC app (Locational, copied from iAnyGo 4.11.16), run from the phone itself:
//   1. lockdown over TCP to the target address (10.7.0.1 = this phone, through LocalDevVPN's loopback)
//      with the pairing record made once on the PC, then CoreDeviceProxy, a software TCP tunnel and RSD;
//   2. `com.apple.instruments.dtservicehub`: LocationSimulation `simulateLocationWithLatitude:longitude:`;
//   3. reset (RsdResetLocation): `stopLocationSimulation`, then deviceinfo → pid of locationd and
//      processcontrol `killPid:` — launchd restarts locationd and it reads the real GPS from scratch.
// iAnyGo's hold step (signal 19 to locationd through `sendSignal:toPid:`) has no binding in idevice's C API,
// so the session stays open and the point is re-sent every few seconds instead (StikDebug does the same).
//
// idevice handles are not thread safe: every call here runs on `DeviceLink.queue`, one at a time.

import Foundation
import Darwin
import IDevice

struct LinkError: LocalizedError {
    let step: String
    let detail: String
    let code: Int32

    var errorDescription: String? { detail.isEmpty ? step : "\(step): \(detail)" }

    /// The developer disk image is not mounted (the instruments service is missing).
    var serviceMissing: Bool {
        let d = detail.lowercased()
        return d.contains("servicenotfound") || d.contains("service not found") || d.contains("invalidservice")
    }
}

@inline(__always)
func ffiCheck(_ error: UnsafeMutablePointer<IdeviceFfiError>?, _ step: String) throws {
    guard let error else { return }
    let detail = error.pointee.message.map { String(cString: $0) } ?? ""
    let code = error.pointee.code
    idevice_error_free(error)
    throw LinkError(step: step, detail: detail, code: code)
}

struct RunningProcess {
    let pid: UInt64
    let name: String
    let path: String
}

final class DeviceSession {
    static let lockdownPort: UInt16 = 62078

    private var provider: OpaquePointer?
    private(set) var adapter: OpaquePointer?
    private(set) var handshake: OpaquePointer?
    private var server: OpaquePointer?
    private var simulation: OpaquePointer?
    private var deviceInfo: OpaquePointer?
    private var processControl: OpaquePointer?

    var instrumentsReady: Bool { simulation != nil }

    deinit { close() }

    /// Step 1: lockdown → CoreDeviceProxy → software tunnel → RSD handshake.
    static func open(ip: String, pairingPath: String) throws -> DeviceSession {
        let session = DeviceSession()
        do {
            try session.openTunnel(ip: ip, pairingPath: pairingPath)
        } catch {
            session.close()
            throw error
        }
        return session
    }

    private func openTunnel(ip: String, pairingPath: String) throws {
        var pairing: OpaquePointer?
        try ffiCheck(idevice_pairing_file_read(pairingPath, &pairing), "Reading the pairing file")

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = DeviceSession.lockdownPort.bigEndian
        guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else {
            idevice_pairing_file_free(pairing)
            throw LinkError(step: "The phone address is not valid", detail: ip, code: -1)
        }
        let providerError = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                idevice_tcp_provider_new($0, pairing, "Locational", &provider)   // consumes the pairing file
            }
        }
        try ffiCheck(providerError, "Preparing the connection")

        var proxy: OpaquePointer?
        try ffiCheck(core_device_proxy_connect(provider, &proxy), "Connecting to the phone (CoreDeviceProxy)")
        var rsdPort: UInt16 = 0
        if let error = core_device_proxy_get_server_rsd_port(proxy, &rsdPort) {
            core_device_proxy_free(proxy)
            try ffiCheck(error, "RSD port")
        }
        try ffiCheck(core_device_proxy_create_tcp_adapter(proxy, &adapter), "The tunnel")   // consumes the proxy

        var stream: OpaquePointer?
        try ffiCheck(adapter_connect(adapter, rsdPort, &stream), "Connecting to RSD")
        try ffiCheck(rsd_handshake_new(stream, &handshake), "RSD handshake")             // consumes the stream
    }

    /// Step 2's channels: instruments → LocationSimulation, deviceinfo, processcontrol.
    func openInstruments() throws {
        guard simulation == nil else { return }
        try ffiCheck(remote_server_connect_rsd(adapter, handshake, &server), "Developer service (instruments)")
        try ffiCheck(location_simulation_new(server, &simulation), "Location simulation channel")
        do {
            try ffiCheck(device_info_new(server, &deviceInfo), "Device info channel")
            try ffiCheck(process_control_new(server, &processControl), "Process control channel")
        } catch {
            // The reset's locationd step needs them; the simulation itself does not.
            NSLog("[Locational] optional channels: %@", error.localizedDescription)
        }
    }

    func setLocation(latitude: Double, longitude: Double) throws {
        try openInstruments()
        try ffiCheck(location_simulation_set(simulation, latitude, longitude), "Changing the location")
    }

    func clearLocation() throws {
        try openInstruments()
        try ffiCheck(location_simulation_clear(simulation), "Stopping the simulation")
    }

    func runningProcesses() throws -> [RunningProcess] {
        try openInstruments()
        guard let deviceInfo else { throw LinkError(step: "The device info channel is not available", detail: "", code: -1) }
        var list: UnsafeMutablePointer<UnsafeMutablePointer<IdeviceRunningProcess>?>?
        var count: UInt = 0
        try ffiCheck(device_info_running_processes(deviceInfo, &list, &count), "Process list")
        defer { device_info_running_processes_free(list, count) }
        guard let list else { return [] }
        var result: [RunningProcess] = []
        for i in 0..<Int(count) {
            guard let p = list[i]?.pointee else { continue }
            result.append(RunningProcess(
                pid: UInt64(p.pid),
                name: p.name.map { String(cString: $0) } ?? "",
                path: p.real_app_name.map { String(cString: $0) } ?? ""))
        }
        return result
    }

    /// Pid of locationd (matched by its real path, then by name), as the PC app does.
    func locationdPid() throws -> UInt64? {
        let all = try runningProcesses()
        if let p = all.first(where: { $0.path == "/usr/libexec/locationd" }) { return p.pid }
        return all.first(where: { $0.name == "locationd" })?.pid
    }

    func kill(pid: UInt64) throws {
        try openInstruments()
        guard let processControl else { throw LinkError(step: "The process control channel is not available", detail: "", code: -1) }
        try ffiCheck(process_control_kill_app(processControl, pid), "Restarting locationd")
    }

    func close() {
        if let p = simulation { location_simulation_free(p); simulation = nil }
        if let p = deviceInfo { device_info_free(p); deviceInfo = nil }
        if let p = processControl { process_control_free(p); processControl = nil }
        if let p = server { remote_server_free(p); server = nil }
        if let p = handshake { rsd_handshake_free(p); handshake = nil }
        if let p = adapter { adapter_free(p); adapter = nil }
        if let p = provider { idevice_provider_free(p); provider = nil }
    }
}

// MARK: - Developer disk image

enum DiskImageMethod: String {
    case cryptex        // iOS 26.4 and later
    case personalized   // iOS 17.0 – 26.3

    static var current: DiskImageMethod {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return (v.majorVersion > 26 || (v.majorVersion == 26 && v.minorVersion >= 4)) ? .cryptex : .personalized
    }
}

extension DeviceSession {
    /// Installs the developer disk image from `directory` (files from DiskImageStore).
    func mountDiskImage(directory: URL) throws {
        switch DiskImageMethod.current {
        case .cryptex:
            var assets: OpaquePointer?
            try ffiCheck(cryptex1_assets_load(directory.path, &assets), "Loading the developer disk image files")
            defer { cryptex1_assets_free(assets) }
            var installed: UnsafeMutablePointer<InstalledCryptexC>?
            try ffiCheck(cryptexd_install_ddi(adapter, handshake, assets, &installed), "Installing the developer disk image")
            cryptexd_free_installed_cryptex(installed)
        case .personalized:
            let image = try Data(contentsOf: directory.appendingPathComponent("Image.dmg"), options: .mappedIfSafe)
            let trust = try Data(contentsOf: directory.appendingPathComponent("Image.dmg.trustcache"), options: .mappedIfSafe)
            let manifest = try Data(contentsOf: directory.appendingPathComponent("BuildManifest.plist"), options: .mappedIfSafe)

            var lockdown: OpaquePointer?
            try ffiCheck(lockdownd_connect_rsd(adapter, handshake, &lockdown), "lockdownd")
            var chipPlist: plist_t?
            let chipError = lockdownd_get_value(lockdown, "UniqueChipID", nil, &chipPlist)
            lockdownd_client_free(lockdown)
            try ffiCheck(chipError, "UniqueChipID")
            var chipID: UInt64 = 0
            if let chipPlist { plist_get_uint_val(chipPlist, &chipID); plist_free(chipPlist) }
            guard chipID != 0 else { throw LinkError(step: "UniqueChipID", detail: "empty", code: -1) }

            var mounter: OpaquePointer?
            try ffiCheck(image_mounter_connect_rsd(adapter, handshake, &mounter), "Image mounter service")
            defer { image_mounter_free(mounter) }
            let error = image.withUnsafeBytes { i in
                trust.withUnsafeBytes { t in
                    manifest.withUnsafeBytes { m in
                        image_mounter_mount_personalized_rsd(
                            mounter, adapter, handshake,
                            i.bindMemory(to: UInt8.self).baseAddress, image.count,
                            t.bindMemory(to: UInt8.self).baseAddress, trust.count,
                            m.bindMemory(to: UInt8.self).baseAddress, manifest.count,
                            nil, chipID)
                    }
                }
            }
            try ffiCheck(error, "Mounting the developer disk image")
        }
    }
}

// MARK: - Logger

enum DeviceLink {
    static let queue = DispatchQueue(label: "io.github.ibnkabed.locational.link", qos: .userInitiated)

    static let logURL: URL = {
        URL.documentsDirectory.appendingPathComponent("idevice.log")
    }()

    static func startLogger() {
        var path = Array(logURL.path.utf8CString)
        path.withUnsafeMutableBufferPointer { buffer in
            // Info level: debug level would write the pairing record's keys into the log.
            _ = idevice_init_logger(Info, Info, buffer.baseAddress)
        }
    }
}
