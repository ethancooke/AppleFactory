import CryptoKit
import Darwin
import Foundation

public enum FileSystemSafe {
    public static func pathExistsNoFollow(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0
    }

    public static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    public static func isRealDirectory(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    public static func isRealRegularFile(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    public static func filePermissions(_ path: String) -> mode_t? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        return st.st_mode & 0o777
    }

    public static func assertSafeRelativePath(_ relPath: String) throws {
        guard !relPath.isEmpty, !relPath.hasPrefix("/") else {
            throw FactoryFailure(
                code: "path.invalid_relative",
                message: "Invalid relative path '\(relPath)'."
            )
        }
        let parts = relPath.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                throw FactoryFailure(
                    code: "path.traversal",
                    message: "Unsafe path traversal component in '\(relPath)'."
                )
            }
        }
    }

    public static func assertNoSymlink(root: String, relativePath: String) throws {
        try assertSafeRelativePath(relativePath)
        let components = relativePath.split(separator: "/").map(String.init)
        var current = root
        for component in components {
            current = (current as NSString).appendingPathComponent(component)
            var st = stat()
            if lstat(current, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw FactoryFailure(
                        code: "path.symlink_forbidden",
                        message: "Refusing to operate through symbolic link at '\(relativePath)'."
                    )
                }
            } else if errno != ENOENT {
                let errStr = String(cString: strerror(errno))
                throw FactoryFailure(
                    code: "io.stat_failed",
                    message: "Cannot inspect '\(relativePath)': \(errStr)"
                )
            }
        }
    }

    public static func validateDestinationPath(
        _ rawDestination: String,
        templateRoot: String
    ) throws -> URL {
        let trimmed = rawDestination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FactoryFailure(
                code: "destination.empty",
                field: "destination",
                message: "Destination path must not be empty."
            )
        }
        if rawDestination.unicodeScalars.contains(where: { $0.value == 0 || $0 == "\r" || $0 == "\n" }) {
            throw FactoryFailure(
                code: "destination.invalid_characters",
                field: "destination",
                message: "Destination path contains illegal control characters."
            )
        }

        let rawParts = rawDestination.split(separator: "/", omittingEmptySubsequences: false)
        if rawParts.contains("..") {
            throw FactoryFailure(
                code: "destination.path_traversal",
                field: "destination",
                message: "Destination path must not contain '..' traversal segments."
            )
        }

        let expanded = (rawDestination as NSString).expandingTildeInPath
        let destURL: URL
        if expanded.hasPrefix("/") {
            destURL = URL(fileURLWithPath: expanded).standardizedFileURL
        } else {
            let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            destURL = cwd.appendingPathComponent(expanded).standardizedFileURL
        }

        if isSymlink(destURL.path) {
            throw FactoryFailure(
                code: "destination.symlink_forbidden",
                field: "destination",
                message: "Refusing to generate into symbolic link destination '\(destURL.path)'."
            )
        }

        if pathExistsNoFollow(destURL.path) {
            throw FactoryFailure(
                code: "destination.already_exists",
                field: "destination",
                message: "Destination '\(destURL.path)' already exists. Choose a new destination path."
            )
        }

        let resolvedTemplate = URL(fileURLWithPath: templateRoot)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path

        let resolvedDest = resolveWithExistingAncestor(destURL).path

        if resolvedDest == resolvedTemplate {
            throw FactoryFailure(
                code: "destination.inside_template",
                field: "destination",
                message: "Refusing to generate directly over the upstream template repository root."
            )
        }
        let templatePrefix = resolvedTemplate.hasSuffix("/") ? resolvedTemplate : resolvedTemplate + "/"
        if resolvedDest.hasPrefix(templatePrefix) {
            throw FactoryFailure(
                code: "destination.inside_template",
                field: "destination",
                message: "Destination must be outside the upstream template directory."
            )
        }
        let destPrefix = resolvedDest.hasSuffix("/") ? resolvedDest : resolvedDest + "/"
        if resolvedTemplate.hasPrefix(destPrefix) {
            throw FactoryFailure(
                code: "destination.encloses_template",
                field: "destination",
                message: "Destination cannot be an ancestor directory of the upstream template."
            )
        }

        // Reject if any non-directory or user-created symlink sits on an ancestor path.
        // Permit standard macOS root symlinks (/tmp, /var, /etc -> /private/...).
        let allowedSystemSymlinks: Set<String> = ["/tmp", "/var", "/etc"]
        var ancestor = destURL.deletingLastPathComponent()
        while ancestor.path != "/" && !ancestor.path.isEmpty {
            if pathExistsNoFollow(ancestor.path) {
                if isSymlink(ancestor.path) && !allowedSystemSymlinks.contains(ancestor.path) {
                    throw FactoryFailure(
                        code: "destination.symlink_forbidden",
                        field: "destination",
                        message: "Refusing to generate through symbolic link ancestor '\(ancestor.path)'."
                    )
                }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: ancestor.path, isDirectory: &isDir), !isDir.boolValue {
                    throw FactoryFailure(
                        code: "destination.parent_not_directory",
                        field: "destination",
                        message: "Parent path '\(ancestor.path)' exists and is not a directory."
                    )
                }
            }
            let next = ancestor.deletingLastPathComponent()
            if next.path == ancestor.path { break }
            ancestor = next
        }

        return destURL
    }

    // Resolves macOS system symlinks (/var -> /private/var, /tmp -> /private/tmp) on the nearest
    // existing ancestor so containment checks compare canonical paths even before destination exists.
    private static func resolveWithExistingAncestor(_ url: URL) -> URL {
        var missingComponents: [String] = []
        var cursor = url.standardizedFileURL
        while !FileManager.default.fileExists(atPath: cursor.path) {
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            missingComponents.append(cursor.lastPathComponent)
            cursor = parent
        }
        var resolved = cursor.resolvingSymlinksInPath().standardizedFileURL
        for component in missingComponents.reversed() {
            resolved = resolved.appendingPathComponent(component)
        }
        return resolved.standardizedFileURL
    }

    public static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func atomicWriteData(_ data: Data, toPath path: String, mode: mode_t? = nil) throws {
        let targetURL = URL(fileURLWithPath: path)
        let parentURL = targetURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentURL, withIntermediateDirectories: true)

        let tempURL = parentURL.appendingPathComponent(".\(targetURL.lastPathComponent).tmp.\(UUID().uuidString)")
        var fileMode: mode_t = mode ?? 0o644
        if mode == nil {
            if let existingMode = filePermissions(path) {
                fileMode = existingMode
            }
        }

        let fd = open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY, fileMode)
        if fd < 0 {
            let errStr = String(cString: strerror(errno))
            throw FactoryFailure(
                code: "io.write_failed",
                message: "Failed to create temporary file near '\(path)': \(errStr)"
            )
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
                        throw FactoryFailure(
                            code: "io.write_failed",
                            message: "Failed writing '\(path)': \(errStr)"
                        )
                    }
                    written += n
                }
            }
            if fsync(fd) != 0 {
                let errStr = String(cString: strerror(errno))
                throw FactoryFailure(
                    code: "io.fsync_failed",
                    message: "Failed fsyncing '\(path)': \(errStr)"
                )
            }
            fdOpen = false
            if close(fd) != 0 {
                let errStr = String(cString: strerror(errno))
                throw FactoryFailure(
                    code: "io.close_failed",
                    message: "Failed closing '\(path)': \(errStr)"
                )
            }
        } catch {
            if fdOpen {
                _ = close(fd)
            }
            throw error
        }

        if Darwin.rename(tempURL.path, path) != 0 {
            let errStr = String(cString: strerror(errno))
            throw FactoryFailure(
                code: "io.rename_failed",
                message: "Failed atomically replacing '\(path)': \(errStr)"
            )
        }
        cleanupTemp = false
    }

    public static func collectRegularFilesSafely(root: String, relativeDir: String) throws -> [String] {
        try assertNoSymlink(root: root, relativePath: relativeDir)
        let fullDir = (root as NSString).appendingPathComponent(relativeDir)
        guard isRealDirectory(fullDir) else {
            throw FactoryFailure(
                code: "io.missing_directory",
                message: "Expected directory '\(relativeDir)' is missing or not a directory."
            )
        }

        var results: [String] = []
        func walk(_ rel: String) throws {
            let abs = (root as NSString).appendingPathComponent(rel)
            let entries: [String]
            do {
                entries = try FileManager.default.contentsOfDirectory(atPath: abs).sorted()
            } catch {
                throw FactoryFailure(
                    code: "io.list_failed",
                    message: "Failed listing '\(rel)': \(error.localizedDescription)"
                )
            }
            for entry in entries {
                let childRel = (rel as NSString).appendingPathComponent(entry)
                let childAbs = (root as NSString).appendingPathComponent(childRel)
                var st = stat()
                if lstat(childAbs, &st) != 0 {
                    let errStr = String(cString: strerror(errno))
                    throw FactoryFailure(
                        code: "io.stat_failed",
                        message: "Cannot stat '\(childRel)': \(errStr)"
                    )
                }
                let kind = st.st_mode & S_IFMT
                if kind == S_IFLNK {
                    throw FactoryFailure(
                        code: "path.symlink_forbidden",
                        message: "Refusing to traverse symbolic link at '\(childRel)'."
                    )
                } else if kind == S_IFDIR {
                    try walk(childRel)
                } else if kind == S_IFREG {
                    results.append(childRel)
                }
            }
        }
        try walk(relativeDir)
        return results.sorted()
    }

    public static func readUTF8(_ path: String, displayPath: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        guard let text = String(data: data, encoding: .utf8) else {
            throw FactoryFailure(
                code: "io.invalid_utf8",
                message: "File '\(displayPath)' is not valid UTF-8."
            )
        }
        return text
    }

    public static func swiftStringEscape(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\t": out += "\\t"
            default: out.append(ch)
            }
        }
        return out
    }
}
