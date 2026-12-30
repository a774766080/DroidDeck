import Darwin
import Foundation

/// Prevent two launches in this manager from selecting the same port before QEMU binds it.
actor LaunchPorts {
    static let shared = LaunchPorts()
    struct Lease {
        let console: Int
        let id = UUID()
        let ports: Set<Int>
        var expiry: ContinuousClock.Instant?
    }
    private var reservations: [String: Lease] = [:]
    private var active: [String: RunningProcessInfo] = [:]

    static func available(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    func reserve(avd: String, preferred: Int, native: Bool, busy: Set<Int>,
                 available: @Sendable (Int) -> Bool = { LaunchPorts.available($0) }) throws -> Lease {
        let now = ContinuousClock.now
        reservations = reservations.filter { $0.value.expiry.map { $0 > now } ?? true }
        guard reservations[avd] == nil else { throw EmulatorControllerError.alreadyRunning(avd) }
        active = active.filter { ProcessMonitor.current($0.value) }
        guard active[avd] == nil else { throw EmulatorControllerError.alreadyRunning(avd) }
        let used = active.values.flatMap { proc in
            [proc.port, proc.port + 1] + (proc.grpcPort.map { [$0] } ?? [])
        }
        let inUse = busy.union(reservations.values.flatMap(\.ports)).union(used)
        let candidates = Array(stride(from: 5554, through: 5680, by: 2))
        guard candidates.contains(preferred) else { throw EmulatorControllerError.portAlreadyInUse(preferred) }
        for port in [preferred] + candidates.filter({ $0 != preferred }) {
            var ports: Set<Int> = [port, port + 1]
            if native { ports.insert(port + 3000) }
            guard ports.isDisjoint(with: inUse), ports.allSatisfy(available) else { continue }
            let lease = Lease(console: port, ports: ports)
            reservations[avd] = lease
            return lease
        }
        throw EmulatorControllerError.noPorts
    }

    func finish(avd: String, lease: Lease, launched: Bool) {
        guard reservations[avd]?.id == lease.id else { return }
        if launched {
            reservations[avd]?.expiry = .now + .seconds(15)
        } else {
            reservations.removeValue(forKey: avd)
        }
    }

    func observed(_ processes: [String: RunningProcessInfo]) {
        active.merge(processes) { _, new in new }
        for (avd, proc) in processes where reservations[avd]?.expiry != nil && reservations[avd]?.console == proc.port {
            reservations.removeValue(forKey: avd)
        }
    }
}
