#!/usr/bin/env swift
import CoreFoundation
import Darwin
import Foundation

enum PlistToolError: Error, CustomStringConvertible {
    case usage(String)
    case io(String)
    case parse(String)
    case validation(String)
    case missingKey(String)

    var description: String {
        switch self {
        case .usage(let msg), .io(let msg), .parse(let msg), .validation(let msg), .missingKey(let msg):
            return msg
        }
    }

    var exitCode: Int32 {
        switch self {
        case .missingKey:
            return 1
        case .usage, .io, .parse, .validation:
            return 2
        }
    }
}

struct PlistTool {
    private static let commentMarker = Data("<!--".utf8)

    static func main() {
        do {
            let exitCode = try run(arguments: Array(CommandLine.arguments.dropFirst()))
            exit(exitCode)
        } catch let error as PlistToolError {
            writeStderr("ERROR: \(error.description)\n")
            exit(error.exitCode)
        } catch {
            writeStderr("ERROR: \(error.localizedDescription)\n")
            exit(2)
        }
    }

    static func run(arguments: [String]) throws -> Int32 {
        guard let command = arguments.first else {
            throw PlistToolError.usage(usageText)
        }

        switch command {
        case "-h", "--help":
            print(usageText)
            return 0

        case "validate":
            let (path, noComments) = try parsePathAndOptionalNoComments(
                Array(arguments.dropFirst()),
                usage: "plist_tool.swift validate <plist> [--no-comments]"
            )
            _ = try loadDictionary(atPath: path, rejectComments: noComments)
            return 0

        case "get":
            let rest = Array(arguments.dropFirst())
            guard rest.count == 2 else {
                throw PlistToolError.usage("Usage: plist_tool.swift get <plist> <key>")
            }
            let dict = try loadDictionary(atPath: rest[0], rejectComments: false)
            guard let raw = dict[rest[1]] else {
                throw PlistToolError.missingKey("Key '\(rest[1])' not found in \(rest[0]).")
            }
            if let boolVal = exactBool(from: raw) {
                writeStdout(boolVal ? "true\n" : "false\n")
            } else if let strVal = raw as? String {
                writeStdout("\(strVal)\n")
            } else {
                throw PlistToolError.validation(
                    "Key '\(rest[1])' in \(rest[0]) is not a string or boolean."
                )
            }
            return 0

        case "has":
            let rest = Array(arguments.dropFirst())
            guard rest.count == 2 else {
                throw PlistToolError.usage("Usage: plist_tool.swift has <plist> <key>")
            }
            let dict = try loadDictionary(atPath: rest[0], rejectComments: false)
            return dict[rest[1]] != nil ? 0 : 1

        case "set-values":
            let rest = Array(arguments.dropFirst())
            guard rest.count == 2,
                  let values = try? JSONSerialization.jsonObject(with: Data(rest[1].utf8)) as? [String: Any],
                  !values.isEmpty, values.allSatisfy({ !$0.key.isEmpty && ($0.value is String || exactBool(from: $0.value) != nil) })
            else {
                throw PlistToolError.usage("Expected a plist path and a JSON object with string or boolean values.")
            }
            var dict = try loadDictionary(atPath: rest[0], rejectComments: false)
            dict.merge(values) { _, new in new }
            try atomicWriteAndValidate(dict, toPath: rest[0], rejectComments: false)
            let verified = try loadDictionary(atPath: rest[0], rejectComments: false)
            for (key, expected) in values {
                let matches: Bool
                if let string = expected as? String {
                    matches = verified[key] as? String == string
                } else {
                    matches = verified[key].flatMap(exactBool(from:)) == exactBool(from: expected)
                }
                guard matches else { throw PlistToolError.validation("Read-back failed for key '\(key)'.") }
            }
            return 0

        case "set-string":
            let rest = Array(arguments.dropFirst())
            guard rest.count == 3 || (rest.count == 4 && rest[3] == "--no-comments") else {
                throw PlistToolError.usage("Usage: plist_tool.swift set-string <plist> <key> <value> [--no-comments]")
            }
            let path = rest[0]
            let key = rest[1]
            let value = rest[2]
            let noComments = rest.count == 4

            var dict = try loadDictionary(atPath: path, rejectComments: noComments)
            dict[key] = value
            try atomicWriteAndValidate(dict, toPath: path, rejectComments: noComments)

            let verified = try loadDictionary(atPath: path, rejectComments: noComments)
            guard let readBack = verified[key] as? String, readBack == value else {
                throw PlistToolError.validation(
                    "Read-back verification failed for string key '\(key)' in \(path)."
                )
            }
            return 0

        case "set-bool":
            let rest = Array(arguments.dropFirst())
            guard rest.count == 3 || (rest.count == 4 && rest[3] == "--no-comments") else {
                throw PlistToolError.usage("Usage: plist_tool.swift set-bool <plist> <key> <true|false> [--no-comments]")
            }
            let path = rest[0]
            let key = rest[1]
            let rawBool = rest[2]
            let noComments = rest.count == 4

            let boolValue: Bool
            switch rawBool {
            case "true": boolValue = true
            case "false": boolValue = false
            default:
                throw PlistToolError.usage(
                    "Boolean value for '\(key)' must be 'true' or 'false' (got '\(rawBool)')."
                )
            }

            var dict = try loadDictionary(atPath: path, rejectComments: noComments)
            dict[key] = boolValue
            try atomicWriteAndValidate(dict, toPath: path, rejectComments: noComments)

            let verified = try loadDictionary(atPath: path, rejectComments: noComments)
            guard let readBack = verified[key].flatMap(exactBool(from:)), readBack == boolValue else {
                throw PlistToolError.validation(
                    "Read-back verification failed for boolean key '\(key)' in \(path)."
                )
            }
            return 0

        case "delete":
            let rest = Array(arguments.dropFirst())
            guard rest.count == 2 || (rest.count == 3 && rest[2] == "--no-comments") else {
                throw PlistToolError.usage("Usage: plist_tool.swift delete <plist> <key> [--no-comments]")
            }
            let path = rest[0]
            let key = rest[1]
            let noComments = rest.count == 3

            var dict = try loadDictionary(atPath: path, rejectComments: noComments)
            dict.removeValue(forKey: key)
            try atomicWriteAndValidate(dict, toPath: path, rejectComments: noComments)

            let verified = try loadDictionary(atPath: path, rejectComments: noComments)
            if verified[key] != nil {
                throw PlistToolError.validation(
                    "Read-back verification failed: key '\(key)' still exists in \(path)."
                )
            }
            return 0

        default:
            throw PlistToolError.usage("Unknown subcommand '\(command)'.\n\(usageText)")
        }
    }

    private static var usageText: String {
        """
        Usage:
          plist_tool.swift validate <plist> [--no-comments]
          plist_tool.swift get <plist> <key>
          plist_tool.swift has <plist> <key>
          plist_tool.swift set-string <plist> <key> <value> [--no-comments]
          plist_tool.swift set-bool <plist> <key> <true|false> [--no-comments]
          plist_tool.swift set-values <plist> <json-object-of-strings-and-booleans>
          plist_tool.swift delete <plist> <key> [--no-comments]
        """
    }

    private static func parsePathAndOptionalNoComments(
        _ args: [String],
        usage: String
    ) throws -> (String, Bool) {
        if args.count == 1 {
            return (args[0], false)
        }
        if args.count == 2 && args[1] == "--no-comments" {
            return (args[0], true)
        }
        throw PlistToolError.usage("Usage: \(usage)")
    }

    private static func loadDictionary(atPath path: String, rejectComments: Bool) throws -> [String: Any] {
        let url = URL(fileURLWithPath: path)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PlistToolError.io("Cannot read plist at \(path): \(error.localizedDescription)")
        }

        if rejectComments && data.range(of: commentMarker) != nil {
            throw PlistToolError.validation(
                "\(path) contains an XML comment ('<!--'), which is forbidden (codesign rejects XML comments in entitlements)."
            )
        }

        let raw: Any
        do {
            raw = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw PlistToolError.parse("Malformed plist at \(path): \(error.localizedDescription)")
        }

        guard let dict = raw as? [String: Any] else {
            throw PlistToolError.parse("Plist root at \(path) must be a dictionary.")
        }
        return dict
    }

    private static func atomicWriteAndValidate(
        _ dict: [String: Any],
        toPath path: String,
        rejectComments: Bool
    ) throws {
        let data: Data
        do {
            data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        } catch {
            throw PlistToolError.parse("Failed to serialize plist for \(path): \(error.localizedDescription)")
        }

        let targetURL = URL(fileURLWithPath: path)
        let parentURL = targetURL.deletingLastPathComponent()
        let tempName = ".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)"
        let tempURL = parentURL.appendingPathComponent(tempName)

        var mode: mode_t = 0o644
        var st = stat()
        if lstat(path, &st) == 0 {
            mode = st.st_mode & 0o777
        }

        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY, mode)
        if fd < 0 {
            let errStr = String(cString: strerror(errno))
            throw PlistToolError.io("Failed to create temp file near \(path): \(errStr)")
        }

        var cleanupTemp = true
        defer {
            if cleanupTemp {
                unlink(tempURL.path)
            }
        }

        var fdOpen = true
        do {
            try data.withUnsafeBytes { rawBuffer in
                guard let base = rawBuffer.baseAddress else { return }
                var written = 0
                while written < rawBuffer.count {
                    let n = write(fd, base.advanced(by: written), rawBuffer.count - written)
                    if n < 0 {
                        if errno == EINTR { continue }
                        let errStr = String(cString: strerror(errno))
                        throw PlistToolError.io("Failed writing temp plist \(tempURL.path): \(errStr)")
                    }
                    written += n
                }
            }
            if fsync(fd) != 0 {
                let errStr = String(cString: strerror(errno))
                throw PlistToolError.io("Failed to fsync temp plist \(tempURL.path): \(errStr)")
            }
            fdOpen = false
            if close(fd) != 0 {
                let errStr = String(cString: strerror(errno))
                throw PlistToolError.io("Failed to close temp plist \(tempURL.path): \(errStr)")
            }
        } catch {
            if fdOpen {
                _ = close(fd)
            }
            throw error
        }

        _ = try loadDictionary(atPath: tempURL.path, rejectComments: rejectComments)

        if Darwin.rename(tempURL.path, path) != 0 {
            let errStr = String(cString: strerror(errno))
            throw PlistToolError.io("Failed to atomically replace \(path): \(errStr)")
        }
        cleanupTemp = false
    }

    // Foundation bridges NSNumber(1)/NSNumber(0) to Bool unless CFBoolean type ID is checked.
    private static func exactBool(from value: Any) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        guard CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    private static func writeStdout(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    private static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}

PlistTool.main()
