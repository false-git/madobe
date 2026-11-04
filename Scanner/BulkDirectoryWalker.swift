import Darwin
import Foundation

/// `getattrlistbulk` でディレクトリを列挙する。
/// 属性は4バイト境界で詰められるため、`loadUnaligned` で読む。
struct BulkDirectoryWalker: Sendable {
    private static let attributeBufferSize = 128 * 1024
    private static let maximumDepth = 128

    static func isSupported(at folder: URL) -> Bool {
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }

        var attrList = makeAttrList()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 16 * 1024, alignment: 8)
        defer { buffer.deallocate() }

        let count = getattrlistbulk(fd, &attrList, buffer.baseAddress, buffer.count, 0)
        return count >= 0
    }

    func walk(folder: URL) -> AsyncThrowingStream<FolderWalkEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .utility) {
                let clock = ContinuousClock()
                let start = clock.now
                var filesSeen = 0
                var errorCount = 0

                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) else {
                    continuation.finish(throwing: FolderWalkerError.folderUnavailable(folder.path))
                    return
                }
                guard isDirectory.boolValue else {
                    continuation.finish(throwing: FolderWalkerError.notDirectory(folder.path))
                    return
                }

                var stack: [(url: URL, depth: Int)] = [(folder, 0)]

                while let (directory, depth) = stack.popLast() {
                    if Task.isCancelled { break }
                    if depth > Self.maximumDepth {
                        errorCount += 1
                        continue
                    }

                    let entries = Self.readDirectory(directory, errorCount: &errorCount)

                    for entry in entries {
                        if entry.type == VREG.rawValue {
                            guard !ScanRules.isHiddenName(entry.name),
                                  ScanRules.isSupportedFileName(entry.name) else {
                                continue
                            }

                            let url = directory.appending(path: entry.name, directoryHint: .notDirectory)
                            let path = PathNormalizer.filePath(url)
                            let file = ScannedFile(
                                url: url,
                                path: path,
                                fileName: entry.name.precomposedStringWithCanonicalMapping,
                                size: entry.size,
                                mtime: entry.mtime,
                                sortKey: SortKey.make(from: path)
                            )
                            filesSeen += 1
                            continuation.yield(.file(file))

                        } else if entry.type == VDIR.rawValue {
                            guard !ScanRules.isHiddenName(entry.name),
                                  !ScanRules.isPackageDirectory(entry.name) else {
                                continue
                            }
                            let url = directory.appending(path: entry.name, directoryHint: .isDirectory)
                            stack.append((url, depth + 1))
                        }
                        // シンボリックリンク等は追わない。
                    }
                }

                continuation.yield(.completed(FolderWalkSummary(
                    filesSeen: filesSeen,
                    errorCount: errorCount,
                    completed: !Task.isCancelled,
                    duration: start.duration(to: clock.now)
                )))
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Directory reading

    private struct BulkEntry {
        let name: String
        let type: fsobj_type_t
        let size: Int64
        let mtime: Double
    }

    private static func readDirectory(
        _ directory: URL,
        errorCount: inout Int
    ) -> [BulkEntry] {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else {
            errorCount += 1
            return []
        }
        defer { _ = close(fd) }

        var attrList = makeAttrList()
        let buffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: attributeBufferSize,
            alignment: 8
        )
        defer { buffer.deallocate() }

        var entries: [BulkEntry] = []

        while true {
            if Task.isCancelled { break }

            let count = getattrlistbulk(fd, &attrList, buffer.baseAddress, buffer.count, 0)
            if count < 0 {
                if errno == EINTR { continue }
                errorCount += 1
                break
            }
            if count == 0 { break }

            entries.append(contentsOf: parseEntries(
                buffer,
                count: Int(count),
                errorCount: &errorCount
            ))
        }

        return entries
    }

    private static func makeAttrList() -> attrlist {
        var attrList = attrlist()
        attrList.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        attrList.commonattr =
            ATTR_CMN_RETURNED_ATTRS
            | attrgroup_t(bitPattern: ATTR_CMN_NAME)
            | attrgroup_t(bitPattern: ATTR_CMN_ERROR)
            | attrgroup_t(bitPattern: ATTR_CMN_OBJTYPE)
            | attrgroup_t(bitPattern: ATTR_CMN_MODTIME)
        attrList.fileattr = attrgroup_t(bitPattern: ATTR_FILE_DATALENGTH)
        return attrList
    }

    private static func parseEntries(
        _ buffer: UnsafeMutableRawBufferPointer,
        count: Int,
        errorCount: inout Int
    ) -> [BulkEntry] {
        guard let base = buffer.baseAddress else { return [] }

        var entries: [BulkEntry] = []
        var offset = 0

        for _ in 0..<count {
            guard offset + MemoryLayout<UInt32>.size <= buffer.count else {
                errorCount += 1
                break
            }

            let recordStart = base.advanced(by: offset)
            let recordLength = Int(recordStart.loadUnaligned(as: UInt32.self))
            guard recordLength >= MemoryLayout<UInt32>.size,
                  offset + recordLength <= buffer.count else {
                errorCount += 1
                break
            }
            let recordEnd = recordStart.advanced(by: recordLength)
            offset += recordLength

            var field = recordStart.advanced(by: MemoryLayout<UInt32>.size)

            guard field.advanced(by: MemoryLayout<attribute_set_t>.size) <= recordEnd else {
                errorCount += 1
                continue
            }
            let returned = field.loadUnaligned(as: attribute_set_t.self)
            field = field.advanced(by: MemoryLayout<attribute_set_t>.size)

            var entryError: UInt32 = 0
            if returned.commonattr & attrgroup_t(bitPattern: ATTR_CMN_ERROR) != 0 {
                guard field.advanced(by: MemoryLayout<UInt32>.size) <= recordEnd else {
                    errorCount += 1
                    continue
                }
                entryError = field.loadUnaligned(as: UInt32.self)
                field = field.advanced(by: MemoryLayout<UInt32>.size)
            }

            var name = ""
            if returned.commonattr & attrgroup_t(bitPattern: ATTR_CMN_NAME) != 0 {
                guard field.advanced(by: MemoryLayout<attrreference_t>.size) <= recordEnd else {
                    errorCount += 1
                    continue
                }
                let nameBase = field
                let nameInfo = field.loadUnaligned(as: attrreference_t.self)
                field = field.advanced(by: MemoryLayout<attrreference_t>.size)

                let nameStart = nameBase.advanced(by: Int(nameInfo.attr_dataoffset))
                let nameLength = Int(nameInfo.attr_length)
                guard nameStart >= recordStart,
                      nameLength >= 0,
                      nameStart.advanced(by: nameLength) <= recordEnd else {
                    errorCount += 1
                    continue
                }

                let data = Data(bytes: nameStart, count: nameLength)
                name = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
            }

            if entryError != 0 {
                errorCount += 1
                continue
            }

            var objectType: fsobj_type_t = 0
            if returned.commonattr & attrgroup_t(bitPattern: ATTR_CMN_OBJTYPE) != 0 {
                guard field.advanced(by: MemoryLayout<fsobj_type_t>.size) <= recordEnd else {
                    errorCount += 1
                    continue
                }
                objectType = field.loadUnaligned(as: fsobj_type_t.self)
                field = field.advanced(by: MemoryLayout<fsobj_type_t>.size)
            }

            var mtime: Double = 0
            if returned.commonattr & attrgroup_t(bitPattern: ATTR_CMN_MODTIME) != 0 {
                guard field.advanced(by: MemoryLayout<timespec>.size) <= recordEnd else {
                    errorCount += 1
                    continue
                }
                let value = field.loadUnaligned(as: timespec.self)
                mtime = Double(value.tv_sec) + Double(value.tv_nsec) / 1_000_000_000
                field = field.advanced(by: MemoryLayout<timespec>.size)
            }

            var size: Int64 = 0
            if returned.fileattr & attrgroup_t(bitPattern: ATTR_FILE_DATALENGTH) != 0 {
                guard field.advanced(by: MemoryLayout<off_t>.size) <= recordEnd else {
                    errorCount += 1
                    continue
                }
                size = field.loadUnaligned(as: off_t.self)
            }

            if !name.isEmpty {
                entries.append(BulkEntry(
                    name: name,
                    type: objectType,
                    size: size,
                    mtime: mtime
                ))
            }
        }

        return entries
    }
}
