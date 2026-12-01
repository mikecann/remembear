import Foundation

/// Appends events to `events/<window>.jsonl`, one file per 10-minute window.
/// Its state is only touched on `queue`.
public final class EventStore: @unchecked Sendable {
    public let folder: URL
    private let queue: DispatchQueue
    private let encoder = EventCoding.encoder()
    private var handle: FileHandle?
    private var handleWindow: TimeWindow?
    /// What Forget the Last Hour cleared. Memory is enough: a window read
    /// still running ends with the app.
    private var forgotten: [ForgetCut] = []

    /// `queue` is only passed in by tests.
    public init(folder: URL, queue: DispatchQueue = DispatchQueue(label: "remembear.store")) {
        self.folder = folder
        self.queue = queue
    }

    /// `written` runs on the main thread with whether the line reached the
    /// file, so the health check only counts what really landed.
    public func append(_ event: RecordedEvent, written: ((Bool) -> Void)? = nil) {
        let written = written.map(MainThreadCallback.init)
        queue.async { [self] in
            let ok = write(event)
            if let written { DispatchQueue.main.async { written.run(ok) } }
        }
    }

    /// The app's callback only ever runs on the main thread, where it came from.
    private struct MainThreadCallback: @unchecked Sendable {
        let run: (Bool) -> Void
    }

    private func write(_ event: RecordedEvent) -> Bool {
        // Left out on purpose, so it counts as handled for the health check.
        if forgotten.contains(where: { $0.covers(event.at) }) { return true }
        do {
            let window = TimeWindow.containing(event.at, .tenMinutes)
            guard var line = try? encoder.encode(event) else { return false }
            line.append(UInt8(ascii: "\n"))
            if handleWindow != window {
                try? handle?.close()
                handle = nil
                let url = self.url(window)
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                handle = try? FileHandle(forWritingTo: url)
                _ = try? handle?.seekToEnd()
                handleWindow = window
            }
            guard let handle else { handleWindow = nil; return false }
            try handle.write(contentsOf: line)
            return true
        } catch {
            // Opened again next time, in case the file went away.
            try? handle?.close()
            handle = nil
            handleWindow = nil
            return false
        }
    }

    public func url(_ window: TimeWindow) -> URL {
        folder.appendingPathComponent(window.segmentID + ".jsonl")
    }

    /// Windows with a non-empty event file.
    public func segments() -> Set<TimeWindow> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return Set(names.compactMap { name -> TimeWindow? in
            guard name.hasSuffix(".jsonl"), let w = TimeWindow.parseSegmentID(String(name.dropLast(6))) else { return nil }
            let size = (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? Int) ?? 0
            return size > 0 ? w : nil
        })
    }

    public func read(_ window: TimeWindow) -> [RecordedEvent] {
        queue.sync {}  // let queued writes land first
        guard let data = try? Data(contentsOf: url(window)) else { return [] }
        return EventCoding.decodeLines(data)
    }

    public func delete(_ window: TimeWindow) {
        queue.sync {
            if handleWindow == window { try? handle?.close(); handle = nil; handleWindow = nil }
            try? FileManager.default.removeItem(at: url(window))
        }
    }

    /// Forget the Last Hour, from the click: an event captured inside the
    /// cut is dropped, so a window read that finishes later can't write the
    /// hour back.
    public func forget(_ cut: ForgetCut) {
        queue.async { [self] in if !forgotten.contains(cut) { forgotten.append(cut) } }
    }

    /// Deletes the raw events of every window the cut overlaps (Forget the
    /// Last Hour), once writes already queued have landed: a file not yet
    /// created, or created and still empty, would otherwise be missed.
    public func deleteAll(_ cut: ForgetCut) {
        queue.sync { if !forgotten.contains(cut) { forgotten.append(cut) } }
        for w in segments() where cut.overlaps(w) { delete(w) }
    }
}
