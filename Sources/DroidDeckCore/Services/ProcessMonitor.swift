import Foundation

public struct ProcessSnapshot: Sendable {
    public let valid: Bool
    public let runningByAvd: [String: RunningProcessInfo]
    public let adbStates: [String: String] // serial -> "device" / "offline"
    public let bootCompletedSerials: Set<String>
    public let hostStats: HostStats
}

public final class ProcessMonitor: Sendable {
    public init() {}

    public func poll(adbPath: String) async -> ProcessSnapshot {
        async let psResult = ShellRunner.run(
            executable: "/bin/ps",
            arguments: ["-axww", "-o", "pid=,ppid=,rss=,%cpu=,command="],
            timeoutSeconds: 5
        )
        async let adbResult = ShellRunner.run(
            executable: adbPath,
            arguments: ["devices"],
            timeoutSeconds: 5
        )

        let ps = await psResult
        let psOut = ps.stdout
        let adbOut = await adbResult.stdout

        let processes = Self.parseQemuProcesses(from: psOut).filter { Self.isEmulator($0.pid) }
        let adbStates = Self.parseADBDevices(from: adbOut)

        var runningByAvd: [String: RunningProcessInfo] = [:]
        var guiCount = 0
        var headlessCount = 0
        var totalMemMB = 0

        let counts = Dictionary(grouping: processes, by: \.avdId)
        for proc in processes {
            if counts[proc.avdId]?.count == 1 {
                runningByAvd[proc.avdId] = proc
            } else {
                runningByAvd[proc.avdId] = RunningProcessInfo(pid: proc.pid, ppid: proc.ppid,
                    avdId: proc.avdId, port: 0, isHeadless: proc.isHeadless, rssMB: proc.rssMB,
                    cpuPercent: proc.cpuPercent, commandLine: proc.commandLine)
            }
            totalMemMB += proc.rssMB
            if proc.isHeadless {
                headlessCount += 1
            } else {
                guiCount += 1
            }
        }

        await LaunchPorts.shared.observed(runningByAvd)

        // Check sys.boot_completed concurrently for online emulator serials
        var bootCompleted = Set<String>()
        let activeSerials = processes.compactMap { proc -> String? in
            guard proc.port > 0 else { return nil }
            let serial = "emulator-\(proc.port)"
            return adbStates[serial] == "device" ? serial : nil
        }

        await withTaskGroup(of: (String, Bool).self) { group in
            for serial in activeSerials {
                group.addTask {
                    let res = await ShellRunner.run(
                        executable: adbPath,
                        arguments: ["-s", serial, "shell", "getprop", "sys.boot_completed"],
                        timeoutSeconds: 3
                    )
                    let ready = res.succeeded && res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
                    return (serial, ready)
                }
            }
            for await (serial, ready) in group where ready {
                bootCompleted.insert(serial)
            }
        }

        let totalRamGB = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
        let stats = HostStats(
            totalMemoryGB: totalRamGB,
            runningCount: processes.count,
            guiCount: guiCount,
            headlessCount: headlessCount,
            totalEmulatorMemoryMB: totalMemMB
        )

        return ProcessSnapshot(
            valid: ps.succeeded && !psOut.isEmpty,
            runningByAvd: runningByAvd,
            adbStates: adbStates,
            bootCompletedSerials: bootCompleted,
            hostStats: stats
        )
    }

    public static func parseQemuProcesses(from psOutput: String) -> [RunningProcessInfo] {
        var results: [RunningProcessInfo] = []
        for rawLine in psOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.contains("qemu-system-"), line.contains("-avd") else { continue }

            // Format: PID PPID RSS %CPU COMMAND...
            let parts = line.split(maxSplits: 4, omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            guard parts.count == 5,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  let rssKB = Int(parts[2]),
                  let cpu = Double(parts[3]) else {
                continue
            }
            let command = String(parts[4])
            guard command.range(of: #"^(?:/[^\n]*?/)?qemu-system-[^\s]+\s"#, options: .regularExpression) != nil,
                  let avdId = extractFlagValue("-avd", from: command) else { continue }
            // A portless process still owns its AVD. Keep it visible but read-only.
            let parsed = extractFlagValue("-port", from: command).flatMap(Int.init) ?? 0
            let port = (1...65534).contains(parsed) ? parsed : 0
            let isHeadless = command.contains("qemu-system-aarch64-headless")
                || command.contains("qemu-system-x86_64-headless")
                || hasStandaloneFlag("-no-window", in: command)

            results.append(RunningProcessInfo(
                pid: pid,
                ppid: ppid,
                avdId: avdId,
                port: port,
                isHeadless: isHeadless,
                rssMB: rssKB / 1024,
                cpuPercent: cpu,
                commandLine: command
            ))
        }
        return results
    }

    private static func isEmulator(_ pid: Int32) -> Bool {
        var path = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            return URL(fileURLWithPath: String(cString: path)).lastPathComponent.hasPrefix("qemu-system-")
        }
        // Replacing the app unlinks its old executable while detached QEMU keeps
        // running. Only recover ENOENT using the kernel's process name, never argv.
        guard errno == ENOENT, proc_name(pid, &path, UInt32(path.count)) > 0 else { return false }
        return String(cString: path) == "qemu-system-aarch64-headless"
    }

    public static func current(_ process: RunningProcessInfo) -> Bool {
        guard process.port > 0, let started = process.started else { return false }
        return isEmulator(process.pid) && RunningProcessInfo.startTime(process.pid) == started
    }

    public static func matchesGuest(_ process: RunningProcessInfo, adbPath: String) async -> Bool {
        guard current(process) else { return false }
        let listener = await ShellRunner.run(executable: "/usr/sbin/lsof", arguments:
            ["-nP", "-a", "-p", "\(process.pid)", "-iTCP:\(process.port + 1)", "-sTCP:LISTEN", "-Fn"], timeoutSeconds: 3)
        guard listener.succeeded else { return false }
        let result = await ShellRunner.run(executable: adbPath,
            arguments: ["-s", "emulator-\(process.port)", "shell", "getprop", "ro.kernel.qemu.avd_name"],
            timeoutSeconds: 3)
        return result.succeeded && result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == process.avdId
            && current(process)
    }

    public static func parseADBDevices(from adbOutput: String) -> [String: String] {
        var states: [String: String] = [:]
        for rawLine in adbOutput.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("List of devices") || line.hasPrefix("*") { continue }
            let cols = line.split(whereSeparator: { $0.isWhitespace })
            if cols.count >= 2 {
                states[String(cols[0])] = String(cols[1])
            }
        }
        return states
    }

    private static func extractFlagValue(_ flag: String, from command: String) -> String? {
        let tokens = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let idx = tokens.firstIndex(of: flag), idx + 1 < tokens.count else { return nil }
        return tokens[idx + 1]
    }

    private static func hasStandaloneFlag(_ flag: String, in command: String) -> Bool {
        let tokens = command.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return tokens.contains(flag)
    }
}
