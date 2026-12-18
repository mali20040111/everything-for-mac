import Foundation

/// Reads one immutable .jsonl.zst without creating a plaintext file. As with Harness, decoding
/// is optional and uses only known local zstd installations, never a shell or downloaded binary.
final class CodexZstdRollout {
    enum Failure: Error { case unavailable, unreadable, invalidFrame, changed }
    static var executableOverride: (() -> String?)?
    static var executable: String? {
        if let executableOverride { return executableOverride() }
        return ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/opt/local/bin/zstd", "/usr/bin/zstd"].first(where: FileManager.default.isExecutableFile)
    }
    static func isCompressed(_ url: URL) -> Bool { url.lastPathComponent.hasSuffix(".jsonl.zst") }
    private let process: Process
    private let output: FileHandle
    private var prefetched = Data()
    private var closed = false

    init(_ url: URL) throws {
        guard let exe = Self.executable else { throw Failure.unavailable }
        process = Process()
        let pipe = Pipe()
        output = pipe.fileHandleForReading
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = ["-qdc", "-M64MB", "--", url.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.unavailable }
    }

    deinit { close() }

    func close() {
        guard !closed else { return }
        closed = true
        try? output.close()
        // Abandoned prefix reads need not decode the rest of a large skipped transcript.
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    private func read(_ size: Int) throws -> Data {
        do { return try output.read(upToCount: size) ?? Data() } catch { throw Failure.unreadable }
    }

    func header() throws -> (line: Data, bytesRead: Int) {
        let limit = 128 * 1024
        while prefetched.count < limit {
            let chunk = try read(min(4096, limit - prefetched.count))
            if chunk.isEmpty {
                process.waitUntilExit()
                guard process.terminationReason == .exit && process.terminationStatus == 0 else { throw Failure.invalidFrame }
                break
            }
            let previous = prefetched.count
            prefetched.append(chunk)
            if let end = chunk.firstIndex(of: 10) {
                return (prefetched.prefix(previous + chunk.distance(from: chunk.startIndex, to: end)), prefetched.count)
            }
        }
        return (prefetched, prefetched.count)
    }

    /// Only a single record plus a fixed-size pipe chunk is buffered. Ignore oversized records
    /// (typically embedded assets), retaining subsequent messages and their actual byte offsets.
    func forEachRecord(checkpoint: () throws -> Void, _ consume: (Data, Int64) throws -> Void) throws {
        let maxRecord = 8 * 1024 * 1024
        var partial = Data(), oversized = false, position: Int64 = 0, lineStart: Int64 = 0
        var chunk = prefetched
        prefetched = Data()
        while true {
            try checkpoint()
            if chunk.isEmpty { chunk = try read(64 * 1024) }
            if chunk.isEmpty { break }
            var start = chunk.startIndex
            while start < chunk.endIndex {
                let end = chunk[start...].firstIndex(of: 10) ?? chunk.endIndex
                if !oversized {
                    if partial.count + end - start <= maxRecord { partial.append(chunk[start..<end]) }
                    else { oversized = true; partial = Data() }
                }
                position += Int64(end - start)
                guard end < chunk.endIndex else { break }
                if !oversized { try consume(partial, lineStart) }
                partial.removeAll(keepingCapacity: true)
                oversized = false; position += 1; lineStart = position; start = end + 1
            }
            chunk = Data()
        }
        process.waitUntilExit()
        guard process.terminationReason == .exit && process.terminationStatus == 0 else { throw Failure.invalidFrame }
        if !oversized && !partial.isEmpty { try consume(partial, lineStart) }
    }
}
