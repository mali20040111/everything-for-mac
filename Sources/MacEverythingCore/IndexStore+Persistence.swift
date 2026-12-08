import Foundation
import Darwin
import CMacEverything

public enum IndexPersistenceError: Error { case noSpace, io(Int32) }
extension IndexStore {
    // Counts are bounded to the file format's 32-bit limits on our 64-bit targets.
    private static func fileLength(root: Int, count: Int, names: Int, alternatives: Int, keys: Int, coverage: Int) -> Int {
        256 + root + (count + 1) * 4 + count * 15 + names + (alternatives + 1) * 4 + alternatives * 4 + keys + coverage
    }
    public func save(to path: String) throws {
        try read { try saveLocked(to: path) }
    }
    internal func saveSnapshot(to path: String) throws -> (version: UInt64, metadataVersion: UInt64) {
        try read { try saveLocked(to: path); return (version, metadataVersion) }
    }
    private func saveLocked(to path: String) throws {
        let coverageData = try JSONEncoder().encode(coverage)
        let dir = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        var fs = statfs()
        if statfs(dir, &fs) != 0 { throw IndexPersistenceError.io(errno) }
        let fileLength = Self.fileLength(root: rootPath.utf8.count, count: count, names: namesLen, alternatives: altCount, keys: altLen, coverage: coverageData.count)
        if UInt64(fs.f_bavail) * UInt64(fs.f_bsize) < UInt64(fileLength) * 2 { throw IndexPersistenceError.noSpace }
        let tmp = path + ".tmp." + UUID().uuidString
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if fd < 0 { throw IndexPersistenceError.io(errno) }
        // Bypass OS page cache when persisting large index files to avoid evicting hot data.
        _ = fcntl(fd, F_NOCACHE, 1)
        defer { close(fd); unlink(tmp) }
        func writeBytes(_ pointer: UnsafeRawPointer, _ length: Int) throws {
            var offset = 0
            while offset < length {
                let n = Darwin.write(fd, pointer.advanced(by: offset), length - offset)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { throw IndexPersistenceError.io(errno) }
                offset += n
            }
        }
        var header = [UInt8](repeating: 0, count: 256)
        header.replaceSubrange(0..<8, with: Array("SIFTIDX\0".utf8))
        func put32(_ n: UInt32, _ pos: Int) { for i in 0..<4 { header[pos+i] = UInt8(truncatingIfNeeded: n >> (i*8)) } }
        func put64(_ n: UInt64, _ pos: Int) { for i in 0..<8 { header[pos+i] = UInt8(truncatingIfNeeded: n >> (i*8)) } }
        put32(3, 8); put32(UInt32(coverageData.count), 116); put32(UInt32(count), 12); put64(UInt64(namesLen), 16); put32(UInt32(altCount), 24); put32(UInt32(rootPath.utf8.count), 28)
        put64(UInt64(altLen), 32); put64(lastEventId, 40); put64(configFingerprint, 48); put64(scanFinishedAt, 56)
        for (i,b) in fsEventsUUID.utf8.prefix(40).enumerated() { header[64+i] = b }
        put64(scopeFingerprint, 120)
        put32(homeIndex, 104); put32(deletedCount, 108); header[112] = caseSensitiveNames ? 1 : 0
        try header.withUnsafeBytes { try writeBytes($0.baseAddress!, 256) }
        let root = Array(rootPath.utf8); try root.withUnsafeBytes { try writeBytes($0.baseAddress!, root.count) }
        try writeBytes(nameOff, (count+1)*4); try writeBytes(parent, count*4); try writeBytes(sizeC, count*4); try writeBytes(mtime, count*4)
        try writeBytes(flags, count); try writeBytes(depth, count); try writeBytes(kind, count); try writeBytes(names, namesLen)
        try writeBytes(altOff, (altCount+1)*4); try writeBytes(altOwner, altCount*4); try writeBytes(altNames, altLen)
        try coverageData.withUnsafeBytes { try writeBytes($0.baseAddress!, $0.count) }
        if fsync(fd) != 0 { throw IndexPersistenceError.io(errno) }
        if rename(tmp, path) != 0 { throw IndexPersistenceError.io(errno) }
    }
    public static func load(from path: String) -> IndexStore? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 256 else { return nil }

        // Read directly into the mutable columns used by searches and FSEvents.
        func readBytes(_ destination: UnsafeMutableRawPointer, _ length: Int) -> Bool {
            var offset = 0
            while offset < length {
                let n = Darwin.read(fd, destination.advanced(by: offset), min(length - offset, Int(Int32.max)))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { return false }
                offset += n
            }
            return true
        }
        var header = [UInt8](repeating: 0, count: 256)
        guard header.withUnsafeMutableBytes({ readBytes($0.baseAddress!, $0.count) }),
              header.prefix(8).elementsEqual("SIFTIDX\0".utf8) else { return nil }
        return header.withUnsafeBytes { raw -> IndexStore? in
            func u32(_ at: Int) -> UInt32 { UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt32.self)) }
            func u64(_ at: Int) -> UInt64 { UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: at, as: UInt64.self)) }
            let format = u32(8), count = Int(u32(12)), altCount = Int(u32(24)), rootLen = Int(u32(28))
            let coverageLength = format == 3 ? Int(u32(116)) : 0
            guard format == 2 || format == 3, header[112] <= 1,
                  count > 0, count <= 20_000_000, altCount <= 40_000_000, rootLen < 4096,
                  u64(16) <= UInt32.max, u64(32) <= UInt32.max, coverageLength <= 200_000 else { return nil }
            let namesLen = Int(u64(16)), altLen = Int(u64(32))
            guard fileLength(root: rootLen, count: count, names: namesLen, alternatives: altCount, keys: altLen, coverage: coverageLength) == info.st_size else { return nil }
            var root = [UInt8](repeating: 0, count: rootLen)
            guard root.isEmpty || root.withUnsafeMutableBytes({ readBytes($0.baseAddress!, $0.count) }) else { return nil }
            let homeIndex = u32(104), deletedCount = u32(108)
            let s = IndexStore(rootPath: String(decoding: root, as: UTF8.self), count: count, namesLen: namesLen,
                               altCount: altCount, altLen: altLen, fingerprint: u64(48), homeIndex: homeIndex,
                               finishedAt: u64(56), caseSensitiveNames: header[112] == 1)
            guard readBytes(s.nameOff, (count + 1) * 4), readBytes(s.parent, count * 4),
                  readBytes(s.sizeC, count * 4), readBytes(s.mtime, count * 4),
                  readBytes(s.flags, count), readBytes(s.depth, count), readBytes(s.kind, count),
                  readBytes(s.names, namesLen), readBytes(s.altOff, (altCount + 1) * 4),
                  readBytes(s.altOwner, altCount * 4), readBytes(s.altNames, altLen) else { return nil }
            if coverageLength > 0 {
                var bytes = Data(count: coverageLength)
                guard bytes.withUnsafeMutableBytes({ readBytes($0.baseAddress!, $0.count) }),
                      let coverage = try? JSONDecoder().decode(CoverageStats.self, from: bytes),
                      coverage.buckets.values.allSatisfy({ $0.examples.count <= 5 && $0.examples.allSatisfy { $0.utf8.count <= 4096 } }) else { return nil }
                s.coverage = coverage
            }
            guard sift_validate_index(s.nameOff, s.parent, s.kind, s.flags, count, namesLen, s.altOff, s.altOwner, altCount, altLen, homeIndex, deletedCount) != 0 else { return nil }
            s.scopeFingerprint = u64(120)
            s.lastEventId = u64(40); s.deletedCount = deletedCount; s.liveCount = count - Int(deletedCount)
            s.fsEventsUUID = String(decoding: header[64..<104].prefix(while: { $0 != 0 }), as: UTF8.self)
            return s
        }
    }
}
