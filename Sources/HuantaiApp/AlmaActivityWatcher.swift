import Darwin
import Foundation

/// Watch the directory, since atomic replacement changes the file's inode.
final class AlmaActivityWatcher {
    private let directory: URL
    private let queue: DispatchQueue
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(directory: URL, queue: DispatchQueue, onChange: @escaping () -> Void) {
        self.directory = directory
        self.queue = queue
        self.onChange = onChange
        queue.async { [weak self] in self?.attach() }
    }

    private func attach() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = Darwin.open(directory.path, O_EVTONLY | O_DIRECTORY)
        guard fd >= 0 else {
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.attach() }
            return
        }
        let watcher = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: queue)
        watcher.setCancelHandler { Darwin.close(fd) }
        watcher.setEventHandler { [weak self] in
            guard let self, let source = self.source else { return }
            if !source.data.isDisjoint(with: [.rename, .delete]) {
                source.cancel()
                self.source = nil
                self.attach()
            } else {
                self.scheduleRefresh()
            }
        }
        source = watcher
        watcher.resume()
        // Catch any replacement between the initial index read and registration.
        scheduleRefresh()
    }

    private func scheduleRefresh() {
        guard pending == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            self.onChange()
        }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }
}
