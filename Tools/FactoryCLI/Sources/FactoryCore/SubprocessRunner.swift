import Darwin
import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum SubprocessRunner {
    // Uses posix_spawn with raw UTF-8 C strings because Foundation.Process converts arguments via
    // NSString.fileSystemRepresentation on macOS, silently decomposing NFC Unicode (e.g. "Café") to NFD.
    public static func run(
        executable: String,
        arguments: [String],
        workingDirectory: String? = nil,
        environment: [String: String]? = nil
    ) throws -> ProcessResult {
        var outPipe: [Int32] = [0, 0]
        var errPipe: [Int32] = [0, 0]
        guard pipe(&outPipe) == 0 else {
            throw FactoryFailure(code: "subprocess.pipe_failed", message: "Failed to create stdout pipe.")
        }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw FactoryFailure(code: "subprocess.pipe_failed", message: "Failed to create stderr pipe.")
        }

        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }

        posix_spawn_file_actions_addclose(&actions, outPipe[0])
        posix_spawn_file_actions_addclose(&actions, errPipe[0])
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], STDERR_FILENO)
        posix_spawn_file_actions_addclose(&actions, outPipe[1])
        posix_spawn_file_actions_addclose(&actions, errPipe[1])

        if let workingDirectory {
            workingDirectory.withCString { cPath in
                _ = posix_spawn_file_actions_addchdir_np(&actions, cPath)
            }
        }

        let allArgs = [executable] + arguments
        var cArgs: [UnsafeMutablePointer<CChar>?] = allArgs.map { strdup($0) }
        cArgs.append(nil)
        defer {
            for ptr in cArgs {
                if let ptr { free(ptr) }
            }
        }

        let effectiveEnv = environment ?? ProcessInfo.processInfo.environment
        var cEnv: [UnsafeMutablePointer<CChar>?] = effectiveEnv.map { strdup("\($0.key)=\($0.value)") }
        cEnv.append(nil)
        defer {
            for ptr in cEnv {
                if let ptr { free(ptr) }
            }
        }

        var pid: pid_t = 0
        let spawnRC = executable.withCString { cExec in
            posix_spawn(&pid, cExec, &actions, nil, &cArgs, &cEnv)
        }

        close(outPipe[1])
        close(errPipe[1])

        guard spawnRC == 0 else {
            close(outPipe[0])
            close(errPipe[0])
            let errStr = String(cString: strerror(spawnRC))
            throw FactoryFailure(
                code: "subprocess.launch_failed",
                message: "Failed to launch '\(executable)': \(errStr)"
            )
        }

        let outHandle = FileHandle(fileDescriptor: outPipe[0], closeOnDealloc: true)
        let errHandle = FileHandle(fileDescriptor: errPipe[0], closeOnDealloc: true)

        let group = DispatchGroup()
        let outBox = LockedDataBox()
        let errBox = LockedDataBox()

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.set(outHandle.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.set(errHandle.readDataToEndOfFile())
            group.leave()
        }

        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno == EINTR { continue }
            break
        }
        group.wait()

        let exitCode: Int32
        if (status & 0x7f) == 0 {
            exitCode = (status >> 8) & 0xff
        } else {
            exitCode = 128 + (status & 0x7f)
        }

        let stdout = String(data: outBox.get(), encoding: .utf8) ?? ""
        let stderr = String(data: errBox.get(), encoding: .utf8) ?? ""
        return ProcessResult(exitCode: exitCode, stdout: stdout, stderr: stderr)
    }

    @discardableResult
    public static func runPlistTool(root: String, arguments: [String]) throws -> String {
        let toolPath = (root as NSString).appendingPathComponent("Scripts/lib/plist_tool.swift")
        guard FileSystemSafe.isRealRegularFile(toolPath) else {
            throw FactoryFailure(
                code: "tool.missing_plist_tool",
                message: "Required helper 'Scripts/lib/plist_tool.swift' is missing."
            )
        }
        let result = try run(
            executable: "/usr/bin/env",
            arguments: ["swift", toolPath] + arguments
        )
        if result.exitCode != 0 {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw FactoryFailure(
                code: "plist.operation_failed",
                message: detail.isEmpty ? "plist_tool.swift exited with status \(result.exitCode)." : detail
            )
        }
        return result.stdout.hasSuffix("\n") ? String(result.stdout.dropLast()) : result.stdout
    }

    public static func plistToolHasKey(root: String, plistPath: String, key: String) throws -> Bool {
        let toolPath = (root as NSString).appendingPathComponent("Scripts/lib/plist_tool.swift")
        guard FileSystemSafe.isRealRegularFile(toolPath) else {
            throw FactoryFailure(
                code: "tool.missing_plist_tool",
                message: "Required helper 'Scripts/lib/plist_tool.swift' is missing."
            )
        }
        let result = try run(
            executable: "/usr/bin/env",
            arguments: ["swift", toolPath, "has", plistPath, key]
        )
        if result.exitCode == 0 {
            return true
        }
        if result.exitCode == 1 {
            return false
        }
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw FactoryFailure(
            code: "plist.operation_failed",
            message: detail.isEmpty ? "plist_tool.swift has failed with status \(result.exitCode)." : detail
        )
    }

    public static func privacyToolPath(projectRoot: String, templateRoot: String?) -> String? {
        let projectCandidate = (projectRoot as NSString).appendingPathComponent("Scripts/lib/privacy_tool.swift")
        if FileSystemSafe.isRealRegularFile(projectCandidate) {
            return projectCandidate
        }
        if let templateRoot {
            let templateCandidate = (templateRoot as NSString).appendingPathComponent("Scripts/lib/privacy_tool.swift")
            if FileSystemSafe.isRealRegularFile(templateCandidate) {
                return templateCandidate
            }
        }
        return nil
    }
}

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ newData: Data) {
        lock.lock()
        data = newData
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
