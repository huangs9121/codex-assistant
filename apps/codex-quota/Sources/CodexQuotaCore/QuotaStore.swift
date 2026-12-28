import Darwin
import Foundation
import os

public struct QuotaStore: Sendable {
    private static let maximumFileCount = 50
    private static let initialBytesPerFile = 64 * 1024
    private static let maximumBytesPerFile = 4 * 1024 * 1024

    private struct Signature: Hashable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init?(_ handle: FileHandle) {
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0,
                  let length = Int(exactly: info.st_size), length >= 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = length
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    // A successful scan with no reading is cacheable. Never retain log bytes or paths.
    private typealias Cache = [Signature: QuotaSnapshot?]
    private let cache = OSAllocatedUnfairLock(initialState: Cache())
    private let read: @Sendable (FileHandle, Int) throws -> Data?

    public init() {
        self.init { try $0.read(upToCount: $1) }
    }

    package init(read: @escaping @Sendable (FileHandle, Int) throws -> Data?) {
        self.read = read
    }

    public func latestSnapshot(in root: URL) -> QuotaSnapshot? {
        cache.withLock { previous in
            var next = Cache()
            let snapshots = candidateFiles(in: root)
                .prefix(Self.maximumFileCount)
                .compactMap { latestSnapshotInFile($0, previous: previous, next: &next) }
            previous = next
            return snapshots.max { $0.observedAt < $1.observedAt }
        }
    }

    private func candidateFiles(in root: URL) -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys)
        ) else {
            return []
        }

        var files: [(url: URL, modificationDate: Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            guard
                let values = try? url.resourceValues(forKeys: keys),
                values.isRegularFile == true
            else {
                continue
            }
            files.append((url, values.contentModificationDate ?? .distantPast))
        }

        return files
            .sorted {
                if $0.modificationDate != $1.modificationDate {
                    return $0.modificationDate > $1.modificationDate
                }
                return $0.url.standardizedFileURL.path
                    < $1.url.standardizedFileURL.path
            }
            .map(\.url)
    }

    private func latestSnapshotInFile(_ file: URL, previous: Cache, next: inout Cache) -> QuotaSnapshot? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }

        do {
            let before = Signature(handle)
            if let before, let cached = previous[before] {
                next.updateValue(cached, forKey: before)
                return cached
            }

            let size = try before?.size ?? Int(exactly: handle.seekToEnd())
            guard let size else { return nil }
            let snapshot = try scanTail(of: handle, size: size)
            // An append during the scan must not mark the new bytes as already read.
            if let before, before == Signature(handle) {
                next.updateValue(snapshot, forKey: before)
            }
            return snapshot
        } catch {
            return nil
        }
    }

    private func scanTail(of handle: FileHandle, size: Int) throws -> QuotaSnapshot? {
        let limit = min(size, Self.maximumBytesPerFile)
        var window = min(Self.initialBytesPerFile, limit)
        var end = size
        var fragment = Data()
        while end > size - limit {
            // Only extend the window backwards. At the hard limit include one
            // extra byte to tell a whole first record from a truncated prefix.
            let start = size - window - (window == limit && size > limit ? 1 : 0)
            let count = end - start
            try handle.seek(toOffset: UInt64(start))
            guard var chunk = try read(handle, count), chunk.count == count else {
                throw CocoaError(.fileReadUnknown)
            }

            chunk.append(fragment)
            if window == size { return latestSnapshot(in: chunk) }
            if let newline = chunk.firstIndex(of: 0x0A) {
                if let found = latestSnapshot(in: chunk[(newline + 1)...]) { return found }
                fragment = chunk[..<newline]
            } else {
                fragment = chunk
            }
            end = start
            window = min(window * 2, limit)
        }
        return nil
    }

    private func latestSnapshot(in contents: Data) -> QuotaSnapshot? {
        var remaining = contents
        while !remaining.isEmpty {
            let newline = remaining.lastIndex(of: 0x0A)
            let start = newline.map { $0 + 1 } ?? remaining.startIndex
            if start < remaining.endIndex,
               let line = String(data: remaining[start...], encoding: .utf8),
               let snapshot = QuotaParser.snapshot(from: line) {
                return snapshot
            }
            guard let newline else { break }
            remaining = remaining[..<newline]
        }
        return nil
    }
}
