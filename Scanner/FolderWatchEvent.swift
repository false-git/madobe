import CoreServices
import Foundation

struct FolderWatchEvent: Sendable, Equatable {
    let path: String
    let flags: FSEventStreamEventFlags
}

struct FolderChangeSet: Sendable, Equatable {
    var files: Set<String> = []
    var directories: Set<String> = []
    var missingFiles: Set<String> = []
    var missingDirectories: Set<String> = []
    var requiresFullScan = false
    var eventCount = 0

    var isEmpty: Bool {
        !requiresFullScan
            && files.isEmpty
            && directories.isEmpty
            && missingFiles.isEmpty
            && missingDirectories.isEmpty
    }

    mutating func merge(_ other: FolderChangeSet) {
        files.formUnion(other.files)
        directories.formUnion(other.directories)
        missingFiles.formUnion(other.missingFiles)
        missingDirectories.formUnion(other.missingDirectories)
        requiresFullScan = requiresFullScan || other.requiresFullScan
        eventCount += other.eventCount
    }
}

enum FolderWatchClassifier {
    static func classify(
        folderPath: String,
        events: [FolderWatchEvent]
    ) -> FolderChangeSet? {
        let root = PathNormalizer.path(folderPath)
        var change = FolderChangeSet()

        for event in events {
            change.eventCount += 1
            let flags = event.flags

            if hasAny(flags, [
                kFSEventStreamEventFlagMustScanSubDirs,
                kFSEventStreamEventFlagUserDropped,
                kFSEventStreamEventFlagKernelDropped,
                kFSEventStreamEventFlagEventIdsWrapped,
                kFSEventStreamEventFlagRootChanged,
            ]) {
                change.requiresFullScan = true
                continue
            }

            let path = PathNormalizer.path(event.path)
            guard path == root || path.hasPrefix(root + "/") else { continue }

            if path == root {
                change.requiresFullScan = true
                continue
            }

            let isDirectory = hasFlag(flags, kFSEventStreamEventFlagItemIsDir)
            let isRemoved = hasFlag(flags, kFSEventStreamEventFlagItemRemoved)
            let isRenamed = hasFlag(flags, kFSEventStreamEventFlagItemRenamed)

            if isDirectory {
                if isRemoved || isRenamed {
                    change.missingDirectories.insert(path)
                }
                if !isRemoved {
                    change.directories.insert(path)
                }
            } else if ScanRules.isSupportedFileName(path) {
                if isRemoved || isRenamed {
                    change.missingFiles.insert(path)
                }
                if !isRemoved {
                    change.files.insert(path)
                }
            }
        }

        if change.files.count > 200 || change.directories.count > 20 {
            change.requiresFullScan = true
        }

        return change.isEmpty ? nil : change
    }

    private static func hasAny(
        _ flags: FSEventStreamEventFlags,
        _ candidates: [Int]
    ) -> Bool {
        candidates.contains { hasFlag(flags, $0) }
    }

    private static func hasFlag(_ flags: FSEventStreamEventFlags, _ value: Int) -> Bool {
        (flags & FSEventStreamEventFlags(value)) != 0
    }
}
