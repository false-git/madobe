import CoreServices
import Darwin
import Foundation

/// ローカルボリューム上の登録フォルダをFSEventsで監視する。
/// NAS/SMB上のフォルダは対象外。
final class FolderWatcher: @unchecked Sendable {
    typealias EventHandler = @MainActor @Sendable (Int64, String, [FolderWatchEvent]) -> Void

    var onEvents: EventHandler?

    private struct StreamEntry {
        let stream: FSEventStreamRef
        let context: StreamContext
    }

    private final class StreamContext: @unchecked Sendable {
        let folderID: Int64
        let folderPath: String
        weak var watcher: FolderWatcher?

        init(folderID: Int64, folderPath: String, watcher: FolderWatcher) {
            self.folderID = folderID
            self.folderPath = folderPath
            self.watcher = watcher
        }
    }

    private let queue = DispatchQueue(label: "net.wizard-limit.madobe.folder-watcher")
    private var streams: [Int64: StreamEntry] = [:]

    deinit {
        stop()
    }

    func update(folders: [FolderRecord]) {
        let localFolders = folders.filter { folder in
            guard let id = folder.id else { return false }
            return Self.isLocalPath(folder.path)
        }
        let localIDs = Set(localFolders.compactMap(\.id))

        for (id, entry) in streams where !localIDs.contains(id) {
            stop(entry)
            streams.removeValue(forKey: id)
        }

        for folder in localFolders {
            guard let id = folder.id, streams[id] == nil else { continue }
            start(folder)
        }
    }

    func stop() {
        for entry in streams.values {
            stop(entry)
        }
        streams.removeAll()
    }

    static func isLocalPath(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        if let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey]),
           let isLocal = values.volumeIsLocal {
            return isLocal
        }

        var info = Darwin.statfs()
        let result = path.withCString { statfs($0, &info) }
        guard result == 0 else { return false }
        return (info.f_flags & UInt32(MNT_LOCAL)) != 0
    }

    private func start(_ folder: FolderRecord) {
        guard let id = folder.id else { return }

        let context = StreamContext(folderID: id, folderPath: folder.path, watcher: self)
        var streamContext = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(context).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagWatchRoot
        )
        let paths = [folder.path] as CFArray

        guard let stream = FSEventStreamCreate(
            nil,
            Self.eventCallback,
            &streamContext,
            paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            1.0,
            flags
        ) else {
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }

        streams[id] = StreamEntry(stream: stream, context: context)
    }

    private func stop(_ entry: StreamEntry) {
        FSEventStreamStop(entry.stream)
        FSEventStreamInvalidate(entry.stream)
        FSEventStreamRelease(entry.stream)
    }

    private func receive(
        folderID: Int64,
        folderPath: String,
        paths: [String],
        flags: [FSEventStreamEventFlags]
    ) {
        let count = min(paths.count, flags.count)
        guard count > 0 else { return }
        let events = (0..<count).map { index in
            FolderWatchEvent(path: paths[index], flags: flags[index])
        }

        Task { @MainActor [weak self] in
            self?.onEvents?(folderID, folderPath, events)
        }
    }

    private static let eventCallback: FSEventStreamCallback = {
        _, info, eventCount, eventPaths, eventFlags, _ in
        guard let info else { return }
        let context = Unmanaged<StreamContext>.fromOpaque(info).takeUnretainedValue()
        let paths = unsafeBitCast(eventPaths, to: NSArray.self) as? [String] ?? []
        let flags = Array(UnsafeBufferPointer(start: eventFlags, count: eventCount))
        context.watcher?.receive(
            folderID: context.folderID,
            folderPath: context.folderPath,
            paths: paths,
            flags: flags
        )
    }
}
