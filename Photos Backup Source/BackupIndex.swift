import CryptoKit
import Darwin
import Foundation

struct BackupError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

fileprivate struct FileStamp: Codable, Equatable {
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ info: stat) {
        inode = info.st_ino
        size = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }

    static func read(_ url: URL) throws -> Self? {
        var info = stat()
        if lstat(url.path, &info) != 0 {
            if errno == ENOENT { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        return Self(info)
    }
}

struct IndexedFile: Codable {
    fileprivate let stamp: FileStamp
    let digest: String

    static func hash(_ url: URL) throws -> Self {
        guard let stamp = try FileStamp.read(url) else {
            throw BackupError("The original is missing, empty, or unreadable: \(url.lastPathComponent)")
        }
        return try hash(url, stamp: stamp)
    }

    fileprivate static func hash(_ url: URL, stamp: FileStamp, onRead: (Int) -> Void = { _ in }) throws -> Self {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
        }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, FileStamp(info) == stamp else {
            throw BackupError("The file changed during comparison: \(url.lastPathComponent)")
        }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: Int(min(stamp.size, 1024 * 1024)))
        try buffer.withUnsafeMutableBytes { bytes in
            while true {
                let count = Darwin.read(fd, bytes.baseAddress, bytes.count)
                if count == 0 { break }
                if count < 0 {
                    if errno == EINTR { continue }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
                }
                hasher.update(bufferPointer: UnsafeRawBufferPointer(start: bytes.baseAddress, count: count))
                onRead(count)
            }
        }
        guard fstat(fd, &info) == 0, FileStamp(info) == stamp, try FileStamp.read(url) == stamp else {
            throw BackupError("The file changed during comparison: \(url.lastPathComponent)")
        }
        return Self(stamp: stamp, digest: hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }
}

enum BackupScanProgress: Sendable {
    case counting(files: Int)
    case hashing(completed: Int, total: Int, bytesRead: Int64, totalBytes: Int64, elapsed: TimeInterval)
}

struct BackupIndex: Codable {
    private var files: [String: IndexedFile] = [:]
    var resources: [String: String] = [:]

    static func load(from url: URL) throws -> Self {
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return Self()
        } catch is DecodingError {
            return Self()
        }
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    mutating func scan(_ folder: URL, preview: Bool, onProgress: (BackupScanProgress) -> Void = { _ in }) throws -> [String: Set<String>] {
        var readError: Error?
        guard let entries = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, error in
            readError = error
            return false
        }) else { throw BackupError("Could not read the backup folder.") }
        let rootDepth = folder.pathComponents.count
        var current: [String: IndexedFile] = [:]
        var names: [String: Set<String>] = [:]
        var pending: [(url: URL, name: String, stamp: FileStamp)] = []
        var totalBytes: Int64 = 0
        var filesFound = 0
        var lastReport: TimeInterval = 0
        for case let url as URL in entries {
            guard let stamp = try FileStamp.read(url) else { continue }
            filesFound += 1
            let now = ProcessInfo.processInfo.systemUptime
            if filesFound == 1 || now - lastReport >= 0.25 {
                onProgress(.counting(files: filesFound))
                lastReport = now
            }
            let name = url.pathComponents.dropFirst(rootDepth).joined(separator: "/")
            if let cached = files[name], cached.stamp == stamp {
                current[name] = cached
                names[cached.digest, default: []].insert(name)
            } else if !preview {
                pending.append((url, name, stamp))
                totalBytes += stamp.size
            }
        }
        if let readError { throw readError }

        onProgress(.counting(files: filesFound))
        var bytesRead: Int64 = 0
        var completed = 0
        let started = ProcessInfo.processInfo.systemUptime
        func reportHashing(force: Bool = false) {
            let now = ProcessInfo.processInfo.systemUptime
            guard force || now - lastReport >= 0.25 else { return }
            lastReport = now
            onProgress(.hashing(completed: completed, total: pending.count, bytesRead: bytesRead,
                                totalBytes: totalBytes, elapsed: now - started))
        }
        if !pending.isEmpty { reportHashing(force: true) }
        for item in pending {
            let entry = try IndexedFile.hash(item.url, stamp: item.stamp) { count in
                bytesRead += Int64(count)
                reportHashing()
            }
            current[item.name] = entry
            names[entry.digest, default: []].insert(item.name)
            completed += 1
        }
        if !pending.isEmpty { reportHashing(force: true) }
        files = current
        return names
    }

    func contains(_ digest: String, names: [String: Set<String>], in folder: URL) throws -> Bool {
        for name in names[digest] ?? [] {
            if let file = files[name], try FileStamp.read(folder.appendingPathComponent(name)) == file.stamp {
                return true
            }
        }
        return false
    }

    func legacyFilesByAsset() -> [UUID: [String]] {
        var result: [UUID: [String]] = [:]
        for name in files.keys.sorted() where !name.contains("/") {
            guard let id = UUID(uuidString: String(name.prefix(36))),
                  name.dropFirst(36).range(of: #"^(-alternate)?(-[0-9]+)?(\.[a-z0-9]{1,12})?$"#, options: [.regularExpression, .caseInsensitive]) != nil
            else { continue }
            result[id, default: []].append(name)
        }
        return result
    }

    mutating func renameLegacy(_ candidates: [String], digest: String, originalFilename: String, timestamp: String, in folder: URL, names: inout [String: Set<String>]) throws -> String? {
        for name in candidates {
            guard let file = files[name], file.digest == digest else { continue }
            let source = folder.appendingPathComponent(name)
            guard try FileStamp.read(source) == file.stamp else { continue }
            try moveToNamedFile(source, digest: digest, originalFilename: originalFilename, timestamp: timestamp, in: folder, names: &names)
            files.removeValue(forKey: name)
            names[digest]?.remove(name)
            return name
        }
        return nil
    }

    mutating func store(_ temporary: URL, entry: IndexedFile, originalFilename: String, timestamp: String, in folder: URL, names: inout [String: Set<String>]) throws -> Bool {
        guard try FileStamp.read(temporary) == entry.stamp else {
            throw BackupError("The original changed during export.")
        }
        if try contains(entry.digest, names: names, in: folder) { return false }
        try moveToNamedFile(temporary, digest: entry.digest, originalFilename: originalFilename, timestamp: timestamp, in: folder, names: &names)
        return true
    }

    private mutating func moveToNamedFile(_ source: URL, digest: String, originalFilename: String, timestamp: String, in folder: URL, names: inout [String: Set<String>]) throws {
        let filename = (originalFilename as NSString).lastPathComponent as NSString
        let ext = filename.pathExtension.lowercased()
        let suffix = ext.range(of: "^[A-Za-z0-9]{1,12}$", options: .regularExpression) == nil ? "" : "." + ext
        var base = filename.deletingPathExtension
            .replacingOccurrences(of: #"\(.*?\)"#, with: "", options: .regularExpression)
            .components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: ":/")))
            .joined(separator: "_").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if base.isEmpty { base = "IMG" }
        // Reserve room for the timestamp, conflict number and extension.
        while base.utf8.count > 200 { base.removeLast() }
        if base.range(of: "_[0-9]{8}T[0-9]{6}(_dup[0-9]+)?$", options: .regularExpression) == nil {
            base += "_" + timestamp
        }
        var number = 0
        while true {
            let name = base + (number == 0 ? "" : "_dup\(number)") + suffix
            let target = folder.appendingPathComponent(name)
            do {
                try FileManager.default.moveItem(at: source, to: target)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                number += 1
                continue
            }
            guard let relocated = try FileStamp.read(target) else {
                throw BackupError("Could not verify the exported file: \(name)")
            }
            files[name] = IndexedFile(stamp: relocated, digest: digest)
            names[digest, default: []].insert(name)
            return
        }
    }
}
