import Darwin
import Foundation

/// Watches Orca's local SQLite WAL and companion-plugin bridge directory for near-real-time refreshes.
final class OrcaActivityWatcher {
    private let queue = DispatchQueue(label: "huantai.orca-watcher", qos: .utility)
    private var sources: [DispatchSourceFileSystemObject] = []
    private var debounceWorkItem: DispatchWorkItem?
    private var watchedRoot: URL?
    private let debounceInterval: TimeInterval
    private let onChange: () -> Void

    init(debounceInterval: TimeInterval = 0.25, onChange: @escaping () -> Void) {
        self.debounceInterval = debounceInterval
        self.onChange = onChange
    }

    func update(root: URL?) {
        let normalized = root?.resolvingSymlinksInPath().standardizedFileURL
        queue.async { [weak self] in
            guard let self else { return }
            if self.watchedRoot == normalized && !self.sources.isEmpty { return }
            self.watchedRoot = normalized
            self.rebuildSources()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.watchedRoot = nil
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
            self.cancelSources()
        }
    }

    private func cancelSources() {
        for source in sources { source.cancel() }
        sources.removeAll()
    }

    private func rebuildSources() {
        cancelSources()
        guard let root = watchedRoot else { return }
        let targets = [
            root,
            root.appendingPathComponent("agent-session-domain.db"),
            root.appendingPathComponent("agent-session-domain.db-wal"),
            root.appendingPathComponent("huantai-bridge", isDirectory: true),
        ]
        for url in targets {
            attach(to: url)
        }
    }

    private func attach(to url: URL) {
        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let mask: DispatchSource.FileSystemEvent = [.write, .extend, .rename, .delete, .attrib]
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: mask, queue: queue)
        source.setEventHandler { [weak self, weak source] in
            guard let self, let source else { return }
            let flags = source.data
            if flags.contains(.delete) || flags.contains(.rename) {
                // Re-attach after SQLite WAL rotation or directory creation/replacement.
                self.scheduleNotify(reattach: true)
            } else {
                self.scheduleNotify(reattach: false)
            }
        }
        source.setCancelHandler { Darwin.close(fd) }
        source.resume()
        sources.append(source)
    }

    private func scheduleNotify(reattach: Bool) {
        debounceWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.watchedRoot != nil else { return }
            if reattach { self.rebuildSources() }
            self.onChange()
        }
        debounceWorkItem = work
        queue.asyncAfter(deadline: .now() + debounceInterval, execute: work)
    }

    deinit {
        debounceWorkItem?.cancel()
        for source in sources { source.cancel() }
    }
}
