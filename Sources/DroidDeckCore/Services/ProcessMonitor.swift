import Foundation

public struct ProcessSnapshot: Sendable {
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
            arguments: ["-axo", "pid=,ppid=,rss=,%cpu=,command="],
            timeoutSeconds: 5
        )
        async let adbResult = ShellRunner.run(
            executable: adbPath,
            arguments: ["devices"],
            timeoutSeconds: 5
        )

        let psOut = await psResult.stdout
        let adbOut = await adbResult.stdout

        let processes = Self.parseQemuProcesses(from: psOut)
        let adbStates = Self.parseADBDevices(from: adbOut)

        var runningByAvd: [String: RunningProcessInfo] = [:]
        var guiCount = 0
        var headlessCount = 0
        var totalMemMB = 0

        for proc in processes {
            runningByAvd[proc.avdId] = proc
            totalMemMB += proc.rssMB
            if proc.isHeadless {
                headlessCount += 1
            } else {
                guiCount += 1
            }
        }

        // Check sys.boot_completed concurrently for online emulator serials
        var bootCompleted = Set<String>()
        let activeSerials = processes.compactMap { proc -> String? in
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
            guard let avdId = extractFlagValue("-avd", from: command) else { continue }
            let port = extractFlagValue("-port", from: command).flatMap(Int.init) ?? 5554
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
