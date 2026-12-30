import Foundation

public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public var succeeded: Bool { exitCode == 0 }

    public var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

public enum ShellRunner {
    @discardableResult
    public static func run(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        timeoutSeconds: TimeInterval = 30
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let result = runSync(
                    executable: executable,
                    arguments: arguments,
                    environment: environment,
                    currentDirectoryURL: currentDirectoryURL,
                    timeoutSeconds: timeoutSeconds
                )
                continuation.resume(returning: result)
            }
        }
    }

    public static func runSync(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectoryURL: URL? = nil,
        timeoutSeconds: TimeInterval = 30
    ) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let currentDirectoryURL {
            process.currentDirectoryURL = currentDirectoryURL
        }
        if let environment {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in environment {
                merged[k] = v
            }
            process.environment = merged
        }

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outGroup = DispatchGroup()
        var outData = Data()
        var errData = Data()

        do {
            try process.run()
        } catch {
            return CommandResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }

        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            outGroup.leave()
        }
        outGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            outGroup.leave()
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if process.isRunning {
            process.terminate()
            Thread.sleep(forTimeInterval: 0.2)
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        process.waitUntilExit()
        outGroup.wait()

        let stdout = String(data: outData, encoding: .utf8) ?? ""
        let stderr = String(data: errData, encoding: .utf8) ?? ""
        return CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr)
    }

    /// Launch a long-lived child process detached from the manager so closing the manager does not kill it.
    public static func launchDetached(
        executable: String,
        arguments: [String],
        environment: [String: String],
        logFilePath: String
    ) throws -> Int32 {
        let logURL = URL(fileURLWithPath: logFilePath)
        try FileManager.default.createDirectory(
            at: logURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // Use /bin/zsh with `nohup ... </dev/null >>log 2>&1 &!` for reliable session detachment on macOS.
        let quotedExec = shellQuote(executable)
        let quotedArgs = arguments.map(shellQuote).joined(separator: " ")
        let quotedLog = shellQuote(logFilePath)
        let header = "=== Launch \(ISO8601DateFormatter().string(from: Date())) ===\n\(executable) \(arguments.joined(separator: " "))\n"
        if let data = header.data(using: .utf8) {
            try data.write(to: logURL, options: .atomic)
        }

        let cmd = "nohup \(quotedExec) \(quotedArgs) </dev/null >>\(quotedLog) 2>&1 &! print -r -- $!"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        let output = Pipe()
        process.standardOutput = output
        process.arguments = ["-fc", cmd]
        var merged = ProcessInfo.processInfo.environment
        for (k, v) in environment {
            merged[k] = v
        }
        process.environment = merged
        try process.run()
        process.waitUntilExit()
        let child = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        guard process.terminationStatus == 0, let pid = Int32(child.trimmingCharacters(in: .whitespacesAndNewlines)),
              pid > 0 else {
            throw NSError(domain: "ShellRunner", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "启动命令失败（退出码 \(process.terminationStatus)）"
            ])
        }
        return pid
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func splitExtraArguments(_ raw: String) -> [String] {
        var args: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false

        for ch in raw {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            if ch.isWhitespace && !inSingle && !inDouble {
                if !current.isEmpty {
                    args.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty {
            args.append(current)
        }
        return args
    }
}
