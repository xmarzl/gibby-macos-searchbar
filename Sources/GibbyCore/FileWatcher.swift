import Foundation

/// Beobachtet eine Datei, auch bei atomarer Ersetzung (rename) und Neuanlage: Quelle auf dem Ordner
/// plus Quelle auf der Datei, die nach jedem Ereignis neu angemeldet wird. `onChange` läuft gebündelt (100 ms)
/// auf einer eigenen seriellen Queue.
final class FileWatcher: @unchecked Sendable {
    private let file: URL
    private let queue = DispatchQueue(label: "gibby.filewatcher")
    private let onChange: @Sendable () -> Void
    private var dirSource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var pending = false

    init(file: URL, onChange: @escaping @Sendable () -> Void) {
        self.file = file
        self.onChange = onChange
        let dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        queue.sync {
            dirSource = source(dir.path, [.write])
            fileSource = source(file.path, [.write, .delete, .rename, .extend])
        }
    }

    deinit {
        dirSource?.cancel()
        fileSource?.cancel()
    }

    private func source(_ path: String, _ mask: DispatchSource.FileSystemEvent) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: mask, queue: queue)
        s.setEventHandler { [weak self] in self?.fired() }
        s.setCancelHandler { close(fd) }
        s.resume()
        return s
    }

    private func fired() {
        // Datei neu anmelden: nach rename/delete zeigt der alte Deskriptor auf die ersetzte Datei
        fileSource?.cancel()
        fileSource = source(file.path, [.write, .delete, .rename, .extend])
        guard !pending else { return }
        pending = true
        queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.onChange()
        }
    }
}
