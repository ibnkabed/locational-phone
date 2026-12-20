import Foundation
import CoreLocation
import UIKit

/// Owns the one device session; every call runs on `DeviceLink.queue`.
final class LinkWorker: @unchecked Sendable {
    private var session: DeviceSession?

    func run<T>(_ body: @escaping (LinkWorker) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DeviceLink.queue.async {
                do { continuation.resume(returning: try body(self)) } catch { continuation.resume(throwing: error) }
            }
        }
    }

    /// Runs on the queue and waits at most `timeout` seconds (used when the app is closing).
    func runBlocking(timeout: TimeInterval, _ body: @escaping (LinkWorker) -> Void) {
        let done = DispatchSemaphore(value: 0)
        DeviceLink.queue.async { body(self); done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    var connected: Bool { session != nil }

    /// The tunnel (step 1). Instruments are opened separately so a missing disk image can be told apart.
    func tunnel(ip: String) throws -> DeviceSession {
        if let session { return session }
        guard let pairing = PairingStore.prepare() else {
            throw LinkError(step: "The pairing file is missing", detail: "import it in Settings", code: -17)
        }
        let s = try DeviceSession.open(ip: ip, pairingPath: pairing.path)
        session = s
        return s
    }

    func instruments(ip: String) throws -> DeviceSession {
        let s = try tunnel(ip: ip)
        do {
            try s.openInstruments()
        } catch {
            close()
            throw error
        }
        return s
    }

    func mountDiskImage(ip: String) throws {
        let s = try tunnel(ip: ip)
        defer { close() }      // a fresh RSD handshake is needed to see the newly mounted services
        try s.mountDiskImage(directory: DiskImageStore.directory)
    }

    func set(ip: String, _ c: CLLocationCoordinate2D) throws {
        do {
            try instruments(ip: ip).setLocation(latitude: c.latitude, longitude: c.longitude)
        } catch {
            close()   // one reconnect, as the PC app does
            try instruments(ip: ip).setLocation(latitude: c.latitude, longitude: c.longitude)
        }
    }

    /// Step 3 (RsdResetLocation): stop the simulation, restart locationd, close everything.
    func reset(ip: String) -> [String] {
        var problems: [String] = []
        do {
            let s = try instruments(ip: ip)
            do { try s.clearLocation() } catch { problems.append(error.localizedDescription) }
            do {
                if let pid = try s.locationdPid() { try s.kill(pid: pid) }
                else { problems.append("locationd was not found") }
            } catch { problems.append(error.localizedDescription) }
        } catch {
            problems.append(error.localizedDescription)
        }
        close()
        return problems
    }

    func close() {
        session?.close()
        session = nil
    }
}

struct LogLine: Identifiable {
    let id = UUID()
    let time = Date()
    let text: String
    let isError: Bool
}

@MainActor
final class Engine: ObservableObject {
    enum Phase: Equatable {
        case idle
        case waiting(until: Date)                 // the change starts at `until`
        case changing
        case changed(returnAt: Date?)             // nil: stays until «Return the real location»
        case returning
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var status = "Ready"
    @Published private(set) var lastError = ""
    @Published private(set) var simulatedPoint: CLLocationCoordinate2D?
    @Published private(set) var simulatedName = ""
    @Published private(set) var log: [LogLine] = []
    @Published private(set) var diskImageNote = ""

    let worker = LinkWorker()
    weak var watcher: LocationWatcher?
    weak var places: PlaceStore?

    private var plan: Task<Void, Never>?
    private var resend: Task<Void, Never>?

    var busy: Bool {
        switch phase { case .changing, .returning: return true; default: return false }
    }
    var isChanged: Bool { if case .changed = phase { return true } else { return false } }
    var isPending: Bool { phase != .idle }

    // MARK: - Public actions

    /// Changes the location after `delay` seconds and, when `duration` is given, returns it `duration` seconds later.
    func start(_ c: CLLocationCoordinate2D, name: String, delay: Int, duration: Int?) {
        plan?.cancel()
        resend?.cancel()
        lastError = ""
        guard Pass.shared.check() else {
            status = "Failed"
            lastError = Pass.shared.explanation
            note(lastError, error: true)
            return
        }
        watcher?.keepAlive(true)
        places?.markUsed(c, name: name)
        let startAt = Date().addingTimeInterval(TimeInterval(max(0, delay)))
        phase = .waiting(until: startAt)
        status = delay > 0 ? "The location changes in \(delay) s" : "Changing the location…"
        note("Plan: \(name) — in \(delay) s" + (duration.map { ", then back after \($0) s" } ?? ", no automatic return"))

        plan = Task { [weak self] in
            guard let self else { return }
            // Connect during the wait, so the change happens on time.
            do { try await self.prepare() } catch {
                self.fail(error)
                return
            }
            let wait = startAt.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            if Task.isCancelled { return }

            self.phase = .changing
            self.status = "Changing the location…"
            do {
                let ip = Settings.deviceIP
                try await self.worker.run { try $0.set(ip: ip, c) }
            } catch {
                self.fail(error)
                return
            }
            self.simulatedPoint = c
            self.simulatedName = name
            let returnAt = duration.map { Date().addingTimeInterval(TimeInterval(max(1, $0))) }
            self.phase = .changed(returnAt: returnAt)
            self.status = "Location changed to \(name)"
            self.note("Location changed to \(name) (\(Self.format(c)))")
            self.startResending(c)

            guard let returnAt else { return }
            let left = returnAt.timeIntervalSinceNow
            if left > 0 { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
            if Task.isCancelled { return }
            await self.performReset(reason: "the change time ended")
        }
    }

    /// «Return the real location»: cancels any plan and returns the real location at once.
    func returnNow() {
        plan?.cancel()
        plan = Task { [weak self] in
            await self?.performReset(reason: "returned by hand")
        }
    }

    /// Checks the whole chain (tunnel, disk image, instruments) without changing anything.
    func test() {
        guard !isPending else { return }
        Task {
            status = "Checking the connection…"
            lastError = ""
            do {
                try await prepare()
                let ip = Settings.deviceIP
                let pid = try await worker.run { try $0.instruments(ip: ip).locationdPid() }
                note("The connection works" + (pid.map { ", locationd pid \($0)" } ?? ""))
                status = "The connection works"
                if !isPending { try await worker.run { $0.close() } }
            } catch {
                fail(error, keepPhase: true)
            }
        }
    }

    /// Called when the app is being terminated: the real location must come back (PC rule).
    func resetBeforeExit() {
        guard simulatedPoint != nil || isPending else { return }
        let ip = Settings.deviceIP
        worker.runBlocking(timeout: 4) { _ = $0.reset(ip: ip) }
    }

    // MARK: - Steps

    /// Tunnel + instruments; mounts the developer disk image when the instruments service is missing.
    private func prepare() async throws {
        let ip = Settings.deviceIP
        do {
            _ = try await worker.run { try $0.instruments(ip: ip) }
        } catch let error as LinkError where error.serviceMissing {
            note("The developer service is not mounted; mounting the developer disk image (\(DiskImageMethod.current.rawValue))")
            if !DiskImageStore.ready {
                try await DiskImageStore.download { [weak self] text in
                    Task { @MainActor in self?.status = text }
                }
            }
            status = "Mounting the developer disk image…"
            try await worker.run { try $0.mountDiskImage(ip: ip) }
            diskImageNote = "Developer disk image mounted \(Date().formatted(date: .omitted, time: .shortened))"
            note(diskImageNote)
            _ = try await worker.run { try $0.instruments(ip: ip) }
        }
    }

    private func performReset(reason: String) async {
        resend?.cancel()
        phase = .returning
        status = "Returning the real location…"
        let ip = Settings.deviceIP
        let problems = (try? await worker.run { $0.reset(ip: ip) }) ?? ["The phone could not be reached"]
        simulatedPoint = nil
        simulatedName = ""
        phase = .idle
        watcher?.keepAlive(false)
        if problems.isEmpty {
            status = "The real location is back"
            lastError = ""
            note("The real location is back (\(reason))")
        } else {
            status = "The location is back, with a warning"
            lastError = "Part of the return failed: " + problems.joined(separator: "; ")
            note(lastError, error: true)
        }
    }

    /// Re-sends the point every 4 seconds while changed (in place of iAnyGo's hold signal).
    private func startResending(_ c: CLLocationCoordinate2D) {
        resend?.cancel()
        resend = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self, !Task.isCancelled, self.isChanged else { return }
                tick += 1
                if tick % 15 == 0 {
                    // About once a minute: a pass that ends (or is refused) returns the real location.
                    if tick % 900 == 0 { Task { await Pass.shared.renewIfDue() } }
                    if !Pass.shared.check() {
                        self.plan?.cancel()
                        await self.performReset(reason: "the subscription pass ended")
                        return
                    }
                }
                let ip = Settings.deviceIP
                do { try await self.worker.run { try $0.set(ip: ip, c) } }
                catch { self.note("Resend: \(error.localizedDescription)", error: true) }
            }
        }
    }

    private func fail(_ error: Error, keepPhase: Bool = false) {
        let text = Self.explain(error)
        lastError = text
        status = "Failed"
        note(text, error: true)
        if !keepPhase {
            resend?.cancel()
            if simulatedPoint == nil {
                phase = .idle
                watcher?.keepAlive(false)
            }
        }
    }

    private func note(_ text: String, error: Bool = false) {
        log.insert(LogLine(text: text, isError: error), at: 0)
        if log.count > 200 { log.removeLast(log.count - 200) }
    }

    static func format(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.6f, %.6f", c.latitude, c.longitude)
    }

    /// The error with what to do about it.
    static func explain(_ error: Error) -> String {
        let text = error.localizedDescription
        let lower = text.lowercased()
        if let e = error as? LinkError, e.code == -17 { return text }
        if lower.contains("connection refused") || lower.contains("timed out") || lower.contains("network is unreachable")
            || lower.contains("no route") || lower.contains("preparing the connection") || lower.contains("cannot connect") {
            return text + "\nTurn on LocalDevVPN (Connect), make sure Wi-Fi is on, then try again."
        }
        if lower.contains("passwordprotected") || lower.contains("password") {
            return text + "\nUnlock the phone, then try again."
        }
        if lower.contains("invalidhostid") || lower.contains("pairing") || lower.contains("ssl") || lower.contains("tls") {
            return text + "\nThe pairing is no longer valid (the passcode changed or Trust was removed): install the app again from Locational Phone for Windows."
        }
        if lower.contains("developer mode") || lower.contains("developermode") {
            return text + "\nTurn on Developer Mode: Settings → Privacy & Security → Developer Mode."
        }
        return text
    }
}
