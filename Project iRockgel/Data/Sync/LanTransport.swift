//
//  LanTransport.swift
//  Project iRockgel
//

import Foundation
import Network

/// Finds other phones running the app on the same Wi-Fi network and connects
/// to them directly; nothing goes through the internet ("Finding each
/// other", SRS R13). The phone listens on a free TCP port and announces a
/// DNS-SD service of type `_rockgel-sync._tcp` named `Rockgel-<i>`, with the
/// TXT attributes `t` (its tag) and `i` (a random value, new each time, so
/// it can skip its own service). The Android app's version is `LanTransport.kt`.
///
/// The system asks for local network access the first time this runs (SRS R13.1d).
final class LanTransport {
    static let serviceType = "_rockgel-sync._tcp"
    /// The TXT attribute holding a phone's random instance value.
    static let instanceAttribute = "i"
    private static let serviceName = "Rockgel"
    private static let connectTimeout = Duration.seconds(5)

    /// Random each time, so this phone can skip its own announcement
    /// without announcing anything that identifies it.
    let instanceID = GroupCrypto.randomBytes(6).map { String(format: "%02x", $0) }.joined()

    /// Called for each phone that connects, with its address; the stream is closed after.
    var onIncoming: (WifiStream, String) async -> Void = { _, _ in }
    /// Called with another phone's attributes and endpoint when it is found.
    var onFound: ([String: String], NWEndpoint) -> Void = { _, _ in }
    /// The most connections handled at once; each other phone gets at most one.
    var maxIncoming = 2

    private let queue = DispatchQueue(label: "rockgel.lan")
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var attributes: [String: String]?
    private var activeHosts: Set<String> = []
    /// Every connection made or taken, closed on `stop`.
    private var streams: [NetworkStream] = []

    /// Starts listening, announcing `attributes`, and looking for other phones.
    func start(attributes: [String: String]) throws {
        if self.attributes == attributes && listener != nil { return }
        // Announcing a new tag leaves connections under way alone.
        stop(closing: false)
        self.attributes = attributes
        var record = attributes
        record[Self.instanceAttribute] = instanceID

        let listener = try NWListener(using: .tcp)
        listener.service = NWListener.Service(name: "\(Self.serviceName)-\(instanceID)", type: Self.serviceType,
                                              domain: nil, txtRecord: NWTXTRecord(record))
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: queue)
        self.listener = listener

        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            let found: [NWBrowser.Result] = changes.compactMap { change in
                switch change {
                case .added(let result): return result
                case .changed(_, let result, _): return result
                default: return nil
                }
            }
            Task { @MainActor in found.forEach { self?.found($0) } }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    /// Stops announcing and looking. With `closing`, also ends every connection under way.
    func stop(closing: Bool = true) {
        listener?.cancel()
        browser?.cancel()
        listener = nil
        browser = nil
        attributes = nil
        guard closing else { return }
        streams.forEach { $0.close() }
        streams = []
    }

    /// Opens a connection to the phone at `endpoint`.
    ///
    /// - Throws: if it can't be reached within 5 seconds.
    func connect(to endpoint: NWEndpoint) async throws -> NetworkStream {
        let stream = NetworkStream(NWConnection(to: endpoint, using: .tcp), queue: queue)
        streams.removeAll(where: \.isEnded)
        streams.append(stream)
        try await stream.open(timeout: Self.connectTimeout)
        return stream
    }

    private func found(_ result: NWBrowser.Result) {
        guard listener != nil else { return }
        if case .service(let name, _, _, _) = result.endpoint, name == "\(Self.serviceName)-\(instanceID)" { return }
        guard case .bonjour(let record) = result.metadata else { return }
        let theirs = record.dictionary
        if theirs[Self.instanceAttribute] == instanceID { return }
        onFound(theirs, result.endpoint)
    }

    // One connection at a time from each phone, and a cap on all of them, so a
    // stranger on the network can't use up the phone, or keep a member out,
    // by opening many (SRS R13.6d).
    private func accept(_ connection: NWConnection) {
        let host = Self.host(of: connection.endpoint)
        guard listener != nil, activeHosts.count < maxIncoming, activeHosts.insert(host).inserted else {
            connection.cancel()
            return
        }
        let stream = NetworkStream(connection, queue: queue)
        streams.removeAll(where: \.isEnded)
        streams.append(stream)
        Task { @MainActor in
            defer {
                stream.close()
                activeHosts.remove(host)
            }
            do {
                try await stream.open(timeout: Self.connectTimeout)
            } catch {
                return
            }
            await onIncoming(stream, host)
        }
    }

    nonisolated static func host(of endpoint: NWEndpoint) -> String {
        if case .hostPort(let host, _) = endpoint {
            // Without an interface scope ("%en0"), so the same phone gives the same host.
            return "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
        }
        return "\(endpoint)"
    }
}

/// A TCP connection as a `WifiStream`.
nonisolated final class NetworkStream: WifiStream, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    /// True once the connection is closed or failed.
    var isEnded: Bool {
        switch connection.state {
        case .cancelled, .failed: true
        default: false
        }
    }

    /// The other phone's address once connected, e.g. "192.168.1.20".
    var remoteHost: String? {
        connection.currentPath?.remoteEndpoint.map(LanTransport.host(of:))
    }

    /// Waits until the connection is ready.
    func open(timeout: Duration) async throws {
        try await withTimeout(timeout) { [connection, queue] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let once = Once()
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        once.run { continuation.resume() }
                    case .failed(let error):
                        once.run { continuation.resume(throwing: error) }
                    case .cancelled:
                        once.run { continuation.resume(throwing: CancellationError()) }
                    default:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    /// Ends the connection if the other phone stops reading.
    private static let writeTimeout = Duration.seconds(30)

    func write(_ data: Data) async throws {
        try await withTimeout(Self.writeTimeout) { [connection] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                })
            }
        }
    }

    func read(exactly count: Int, timeout: Duration) async throws -> Data {
        guard count > 0 else { return Data() }
        return try await withTimeout(timeout) { [connection] in
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, data.count == count {
                        continuation.resume(returning: data)
                    } else {
                        // Ended before `count` bytes arrived.
                        _ = isComplete
                        continuation.resume(throwing: StreamEnded())
                    }
                }
            }
        }
    }

    func close() {
        connection.cancel()
    }

    struct StreamEnded: Error {}
    struct TimedOut: Error {}

    // Runs `work`; once `timeout` passes, cancels the connection, which ends it with an error.
    private func withTimeout<T: Sendable>(_ timeout: Duration,
                                         _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let fired = Once()
        let timer = Task { [connection] in
            try await Task.sleep(for: timeout)
            fired.run {}
            connection.cancel()
        }
        defer { timer.cancel() }
        do {
            return try await work()
        } catch {
            throw fired.hasRun ? TimedOut() : error
        }
    }
}

/// Runs a closure at most once, from any thread.
nonisolated private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    var hasRun: Bool {
        lock.lock()
        defer { lock.unlock() }
        return done
    }

    func run(_ action: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { action() }
    }
}
