import Foundation
import Darwin

/// Vnode notifications cover repeated SQLite WAL writes that FSEvents can coalesce until close.
/// Parent directories are watched only to discover newly created target files (e.g. a fresh -wal),
/// never to trigger refreshes on unrelated files such as SQLite -shm or logs in the same directory.
final class AITopicFileWatcher {
    private var directories: Set<String>
    private var files: [String]
    private let queue: DispatchQueue
    private let handler: () -> Void
    private let lock = NSLock()
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var stopped = false

    init(directories: [String], files: [String], queue: DispatchQueue, handler: @escaping () -> Void) {
        self.directories = Set(directories)
        self.files = files
        self.queue = queue
        self.handler = handler
        rescan()
    }
    func rescan(directories updatedDirs: [String]? = nil, files updatedFiles: [String]? = nil) {
        lock.lock(); defer { lock.unlock() }
        guard !stopped else { return }
        if let updatedDirs { directories = Set(updatedDirs) }
        if let updatedFiles { files = updatedFiles }
        if updatedDirs != nil || updatedFiles != nil {
            let active = directories.union(files)
            for path in Array(sources.keys) where !active.contains(path) {
                sources.removeValue(forKey: path)?.cancel()
            }
        }
        _ = installMissing()
    }
    @discardableResult
    private func installMissing() -> Int {
        var addedFiles = 0
        for path in directories where sources[path] == nil {
            installSource(for: path)
        }
        for path in files where sources[path] == nil {
            if installSource(for: path) { addedFiles += 1 }
        }
        return addedFiles
    }
    @discardableResult
    private func installSource(for path: String) -> Bool {
        let descriptor = Darwin.open(path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: queue)
        source.setEventHandler { [weak self] in self?.changed(path) }
        source.setCancelHandler { Darwin.close(descriptor) }
        sources[path] = source; source.resume()
        return true
    }
    private func changed(_ path: String) {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        let isDir = directories.contains(path)
        let rotated = sources[path].map { !$0.data.intersection([.rename, .delete]).isEmpty } ?? false
        if rotated {
            sources.removeValue(forKey: path)?.cancel()
        }
        let addedFiles = installMissing()
        lock.unlock()
        // Directory writes fire for unrelated sibling files (e.g. -shm, logs); only notify if a watched file appeared or the directory rotated.
        if !isDir || rotated || addedFiles > 0 {
            handler()
        }
    }
    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopped = true
        for source in sources.values { source.cancel() }
        sources.removeAll()
    }
    deinit { stop() }
}
