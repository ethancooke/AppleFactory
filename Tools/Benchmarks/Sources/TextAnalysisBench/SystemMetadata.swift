import Darwin
import Foundation

struct HostMetadata: Codable, Sendable {
    let cpuBrand: String
    let architecture: String
    let logicalCPUs: Int
    let physicalMemoryBytes: UInt64
    let macOSVersion: String
    let swiftVersion: String
    let xcodeVersion: String
    let buildConfiguration: String
}

struct MemorySnapshot: Codable, Sendable {
    let residentBytes: UInt64
    let peakRSSBytes: UInt64
}

enum SystemMetadata {
    static func collectHostMetadata() -> HostMetadata {
        #if DEBUG
        let buildConfig = "debug"
        #else
        let buildConfig = "release"
        #endif

        return HostMetadata(
            cpuBrand: sysctlString("machdep.cpu.brand_string") ?? "unknown",
            architecture: machineArchitecture(),
            logicalCPUs: ProcessInfo.processInfo.processorCount,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            macOSVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            swiftVersion: firstLineOfCommand("/usr/bin/swift", arguments: ["--version"]) ?? "unknown",
            xcodeVersion: joinedLinesOfCommand("/usr/bin/xcodebuild", arguments: ["-version"]) ?? "unknown",
            buildConfiguration: buildConfig
        )
    }

    static func collectMemorySnapshot() -> MemorySnapshot {
        MemorySnapshot(
            residentBytes: currentMachResidentBytes(),
            peakRSSBytes: currentPeakRSSBytes()
        )
    }

    private static func sysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func machineArchitecture() -> String {
        var info = utsname()
        guard uname(&info) == 0 else {
            return "unknown"
        }
        let capacity = MemoryLayout.size(ofValue: info.machine)
        return withUnsafePointer(to: &info.machine) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: capacity) { cStr in
                String(cString: cStr)
            }
        }
    }

    private static func currentMachResidentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size) : 0
    }

    private static func currentPeakRSSBytes() -> UInt64 {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else {
            return 0
        }
        // On Darwin/macOS, rusage.ru_maxrss is reported in bytes.
        return UInt64(max(0, usage.ru_maxrss))
    }

    private static func firstLineOfCommand(_ path: String, arguments: [String]) -> String? {
        guard let output = runCommand(path, arguments: arguments) else { return nil }
        return output.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    private static func joinedLinesOfCommand(_ path: String, arguments: [String]) -> String? {
        guard let output = runCommand(path, arguments: arguments) else { return nil }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.isEmpty ? nil : lines.joined(separator: " / ")
    }

    private static func runCommand(_ path: String, arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        } catch {
            return nil
        }
    }
}
