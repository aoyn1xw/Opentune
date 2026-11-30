import Foundation
#if canImport(Network)
import Network
#endif

public enum NetworkConnectionType: String, Codable, Hashable, Sendable {
    case wifi
    case cellular
    case wired
    case other
    case none
}

public struct NetworkStatus: Codable, Hashable, Sendable {
    public var isConnected: Bool
    public var connectionType: NetworkConnectionType
    public var isExpensive: Bool
    public var isConstrained: Bool

    public init(
        isConnected: Bool = true,
        connectionType: NetworkConnectionType = .wifi,
        isExpensive: Bool = false,
        isConstrained: Bool = false
    ) {
        self.isConnected = isConnected
        self.connectionType = connectionType
        self.isExpensive = isExpensive
        self.isConstrained = isConstrained
    }

    public var isWiFi: Bool { isConnected && connectionType == .wifi }
    public var isCellular: Bool { isConnected && connectionType == .cellular }

    public static let offline = NetworkStatus(
        isConnected: false,
        connectionType: .none,
        isExpensive: false,
        isConstrained: false
    )
}

/**
 * Monitors network reachability and interface type (Wi-Fi, cellular, offline).
 * Backed by `NWPathMonitor` on Apple platforms.
 */
public actor NetworkMonitor {
    public static let shared = NetworkMonitor()

    public private(set) var status: NetworkStatus
    private var continuations: [UUID: AsyncStream<NetworkStatus>.Continuation] = [:]

    #if canImport(Network)
    private var monitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "opentune.network.monitor")
    #endif

    public init(initialStatus: NetworkStatus = NetworkStatus()) {
        self.status = initialStatus
    }

    public var isOnline: Bool { status.isConnected }
    public var isWiFi: Bool { status.isWiFi }
    public var isCellular: Bool { status.isCellular }

    public func start() {
        #if canImport(Network)
        guard monitor == nil else { return }
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let next = Self.status(from: path)
            Task {
                await self?.updateStatus(next)
            }
        }
        pathMonitor.start(queue: monitorQueue)
        self.monitor = pathMonitor
        #endif
    }

    public func stop() {
        #if canImport(Network)
        monitor?.cancel()
        monitor = nil
        #endif
        for (_, continuation) in continuations {
            continuation.finish()
        }
        continuations.removeAll()
    }

    public func updates() -> AsyncStream<NetworkStatus> {
        let id = UUID()
        let current = status
        return AsyncStream { continuation in
            continuation.yield(current)
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeContinuation(id)
                }
            }
        }
    }

    public func updateStatus(_ newStatus: NetworkStatus) {
        guard newStatus != status else { return }
        status = newStatus
        for continuation in continuations.values {
            continuation.yield(newStatus)
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations.removeValue(forKey: id)
    }

    #if canImport(Network)
    private static func status(from path: NWPath) -> NetworkStatus {
        let connected = path.status == .satisfied
        let type: NetworkConnectionType
        if !connected {
            type = .none
        } else if path.usesInterfaceType(.wifi) {
            type = .wifi
        } else if path.usesInterfaceType(.cellular) {
            type = .cellular
        } else if path.usesInterfaceType(.wiredEthernet) {
            type = .wired
        } else {
            type = .other
        }
        return NetworkStatus(
            isConnected: connected,
            connectionType: type,
            isExpensive: path.isExpensive,
            isConstrained: path.isConstrained
        )
    }
    #endif
}

/**
 * Deduplicates concurrent in-flight async operations sharing the same key so
 * multiple callers share a single underlying network/compute task.
 */
public actor AsyncRequestDeduplicator<Key: Hashable & Sendable, Value: Sendable> {
    private var inFlight: [Key: Task<Value, Error>] = [:]

    public init() {}

    public var inFlightCount: Int { inFlight.count }

    public func execute(
        key: Key,
        operation: @Sendable @escaping () async throws -> Value
    ) async throws -> Value {
        if let existing = inFlight[key] {
            return try await existing.value
        }

        let task = Task<Value, Error> {
            try await operation()
        }
        inFlight[key] = task

        do {
            let value = try await task.value
            inFlight.removeValue(forKey: key)
            return value
        } catch {
            inFlight.removeValue(forKey: key)
            throw error
        }
    }

    public func cancelAll() {
        for task in inFlight.values {
            task.cancel()
        }
        inFlight.removeAll()
    }
}
