import Foundation

/// A cask upgrade can move the app while its old event tap is still running (#222).
/// Watch both the bundle and the executable. Moving a parent directory doesn't rename its children.
final class InstallationMonitor {
    private var sources: [DispatchSourceFileSystemObject] = []

    init(bundle: URL, executable: URL?, queue: DispatchQueue = .main, onRemoval: @escaping () -> Void) {
        for url in [bundle, executable].compactMap({ $0 }) {
            let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.rename, .delete, .revoke], queue: queue
            )
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                guard let self, !self.sources.isEmpty else { return }
                self.stop()
                onRemoval()
            }
            sources.append(source)
        }
        for source in sources { source.resume() }
    }

    private func stop() {
        for source in sources { source.cancel() }
        sources.removeAll()
    }

    deinit { stop() }
}
