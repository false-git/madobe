import Foundation
import GRDB
import Testing
@testable import Madobe

@Suite("Metadata storage and v3 migration")
struct MetadataStorageTests {
    private let parameters = #"""
    masterpiece, best quality, 1girl, <lora:my_char_v1:0.8>
    Negative prompt: lowres, bad anatomy
    Steps: 20, Sampler: Euler a, CFG scale: 7, Seed: 1234567890, Model: example_model, Lora hashes: "my_char_v1: 0123456789ab"
    """#

    @Test("v2 database is backed up before v3 and keeps its data")
    func migratesV2WithBackup() async throws {
        let directory = try makeTemporaryDirectory(prefix: "madobe-v3-migration")
        defer { try? FileManager.default.removeItem(at: directory) }

        let databaseURL = directory.appending(path: "library.sqlite")
        try makeV2Database(at: databaseURL)
        let backupDirectory = directory.appending(
            path: DatabaseBackup.directoryName,
            directoryHint: .isDirectory
        )

        let database = try LibraryDatabase(
            url: databaseURL,
            backupDirectory: backupDirectory
        )
        defer { try? database.pool.close() }

        let applied = try await database.pool.read { db in
            try Migrations.migrator.appliedIdentifiers(db).sorted()
        }
        #expect(applied == ["v1", "v2", "v3", "v4", "v5", "v6"])
        #expect(try await countRows(database, table: "images") == 2)
        #expect(try await countRows(database, table: "image_files") == 2)

        let states = try await database.fetchMetadataStateCounts()
        #expect(states[.pending] == 2)

        let backups = try backupFiles(in: backupDirectory)
        #expect(backups.count == 1)
        let backupURL = try #require(backups.first)
        #expect(try integrityCheck(at: backupURL) == "ok")
    }

    @Test("scan stores parameters and indexes them in FTS")
    func scanStoresParameters() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "images")
        let imageURL = folderURL.appending(path: "a.png")
        try PNGChunkFixtures.writePNG(
            at: imageURL,
            chunks: [.tEXt(keyword: "parameters", text: parameters)]
        )

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        let metadata = try #require(try await temporary.database.fetchMetadata(imageID: item.imageID))

        #expect(metadata.state == .parsed)
        #expect(metadata.parserVersion == MetadataParserVersion.current)
        #expect(metadata.prompt?.contains("1girl") == true)
        #expect(metadata.negativePrompt == "lowres, bad anatomy")
        #expect(metadata.seed == 1_234_567_890)
        #expect(metadata.model == "example_model")
        #expect(metadata.sampler == "Euler a")
        #expect(metadata.steps == 20)
        #expect(metadata.cfgScale == 7)
        #expect(metadata.loras == [
            LoraEntry(name: "my_char_v1", weight: 0.8, hash: "0123456789ab"),
        ])
        #expect(metadata.rawParameters == parameters)

        let ftsCount = try await temporary.database.pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM images_fts WHERE images_fts MATCH ?",
                arguments: ["\"masterpiece\""]
            )
        }
        #expect(ftsCount == 1)
    }

    @Test("scan marks PNG without parameters and non-PNG as none")
    func scanWithoutParameters() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "mixed")
        try TestImageFactory.writePNG(at: folderURL.appending(path: "plain.png"))
        try TestImageFactory.writeJPEG(
            at: folderURL.appending(path: "photo.jpg"),
            orientation: 1
        )

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let items = try await temporary.database.fetchItems(filter: .all)
        #expect(items.count == 2)
        for item in items {
            let metadata = try #require(
                try await temporary.database.fetchMetadata(imageID: item.imageID)
            )
            #expect(metadata.state == .none)
            #expect(metadata.prompt == nil)
        }
    }

    @Test("malformed parameters mark metadata as failed without losing the image")
    func malformedParameters() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "broken")
        var payload = Data("parameters".utf8)
        payload.append(0)
        payload.append(1) // unsupported zTXt compression method
        payload.append(contentsOf: [0x78, 0x9C, 0x00])
        try PNGChunkFixtures.writePNG(
            at: folderURL.appending(path: "broken.png"),
            chunks: [.raw(type: "zTXt", payload: payload)]
        )

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        let summary = try await scanFolder(folder, database: temporary.database)
        #expect(summary.insertedImages == 1)

        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        let metadata = try #require(
            try await temporary.database.fetchMetadata(imageID: item.imageID)
        )
        #expect(metadata.state == .failed)
        #expect(metadata.rawParameters == nil)
    }

    @Test("rescans keep stored metadata")
    func rescanKeepsMetadata() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "rescan")
        try PNGChunkFixtures.writePNG(
            at: folderURL.appending(path: "a.png"),
            chunks: [.tEXt(keyword: "parameters", text: parameters)]
        )

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)
        let first = try #require(try await temporary.database.fetchItems(filter: .all).first)
        let before = try #require(
            try await temporary.database.fetchMetadata(imageID: first.imageID)
        )

        _ = try await scanFolder(folder, database: temporary.database)
        let after = try #require(
            try await temporary.database.fetchMetadata(imageID: first.imageID)
        )
        #expect(after == before)
    }

    @Test("backfill fills pending rows and updates FTS")
    func backfillFillsPendingRows() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "backfill")
        try PNGChunkFixtures.writePNG(
            at: folderURL.appending(path: "a.png"),
            chunks: [.tEXt(keyword: "parameters", text: parameters)]
        )

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)
        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)

        // M3までに登録済みの画像を模す。
        try await temporary.database.pool.write { db in
            try db.execute(
                sql: """
                    UPDATE images
                    SET prompt = NULL, negative_prompt = NULL, seed = NULL,
                        model = NULL, sampler = NULL, steps = NULL, cfg_scale = NULL,
                        loras = NULL, raw_parameters = NULL,
                        metadata_state = 0, metadata_parser_version = 0
                    WHERE id = ?
                    """,
                arguments: [item.imageID]
            )
        }

        let reachable = Set([try #require(folder.id)])
        let engine = MetadataBackfillEngine(database: temporary.database, batchSize: 10)
        let stats = try await engine.run(reachableFolderIDs: reachable)

        #expect(stats.processed == 1)
        #expect(stats.updated == 1)
        let metadata = try #require(
            try await temporary.database.fetchMetadata(imageID: item.imageID)
        )
        #expect(metadata.state == .parsed)
        #expect(metadata.seed == 1_234_567_890)

        let ftsCount = try await temporary.database.pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM images_fts WHERE images_fts MATCH ?",
                arguments: ["\"1girl\""]
            )
        }
        #expect(ftsCount == 1)
    }

    @Test("backfill skips missing files and continues with later images")
    func backfillSkipsMissingFiles() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "backfill-cursor")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let realURL = folderURL.appending(path: "real.png")
        try PNGChunkFixtures.writePNG(
            at: realURL,
            chunks: [.tEXt(keyword: "parameters", text: parameters)]
        )

        let missingA = try await insertImage(temporary.database, sha256: "missing-a")
        let missingB = try await insertImage(temporary.database, sha256: "missing-b")
        let real = try await insertImage(temporary.database, sha256: "real-c")
        _ = try await insertFile(
            temporary.database,
            imageID: missingA,
            path: folderURL.appending(path: "missing-a.png").path,
            folderID: folderID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: missingB,
            path: folderURL.appending(path: "missing-b.png").path,
            folderID: folderID
        )
        _ = try await insertFile(
            temporary.database,
            imageID: real,
            path: realURL.path,
            folderID: folderID
        )

        let engine = MetadataBackfillEngine(database: temporary.database, batchSize: 2)
        let stats = try await engine.run(reachableFolderIDs: [folderID])

        #expect(stats.processed == 1)
        #expect(stats.skipped == 2)
        #expect(try await temporary.database.fetchMetadata(imageID: missingA)?.state == .pending)
        #expect(try await temporary.database.fetchMetadata(imageID: missingB)?.state == .pending)
        #expect(try await temporary.database.fetchMetadata(imageID: real)?.state == .parsed)
    }

    @Test("scan stores ComfyUI prompt metadata and indexes it")
    func scanStoresComfyMetadata() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "comfy")
        let imageURL = folderURL.appending(path: "krea.png")
        try PNGChunkFixtures.writePNG(
            at: imageURL,
            chunks: [.tEXt(keyword: "prompt", text: comfyPrompt)]
        )

        let folder = try await temporary.database.addFolder(path: folderURL.path)
        _ = try await scanFolder(folder, database: temporary.database)

        let item = try #require(try await temporary.database.fetchItems(filter: .all).first)
        let metadata = try #require(
            try await temporary.database.fetchMetadata(imageID: item.imageID)
        )

        #expect(metadata.state == .parsed)
        #expect(metadata.parserVersion == MetadataParserVersion.current)
        #expect(metadata.prompt == "krea portrait")
        #expect(metadata.negativePrompt == nil)
        #expect(metadata.model == "krea2.safetensors")
        #expect(metadata.seed == 777)
        #expect(metadata.steps == 25)
        #expect(metadata.cfgScale == 5.5)
        #expect(metadata.sampler == "euler")
        #expect(metadata.loras == [LoraEntry(name: "krea_style.safetensors", weight: 0.8)])

        let search = try await temporary.database.fetchItems(
            query: LibraryQuery(searchText: "krea")
        )
        #expect(search.map(\.imageID) == [item.imageID])
        let model = try await temporary.database.fetchItems(
            query: LibraryQuery(model: "krea2.safetensors")
        )
        #expect(model.map(\.imageID) == [item.imageID])
        let lora = try await temporary.database.fetchItems(
            query: LibraryQuery(loraName: "krea_style")
        )
        #expect(lora.map(\.imageID) == [item.imageID])
        let seed = try await temporary.database.fetchItems(
            query: LibraryQuery(seed: 777)
        )
        #expect(seed.map(\.imageID) == [item.imageID])
    }

    @Test("reanalysis fills an old-version Comfy image")
    func reanalysisFillsComfyImage() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "reanalysis")
        let imageURL = folderURL.appending(path: "krea.png")
        try PNGChunkFixtures.writePNG(
            at: imageURL,
            chunks: [.tEXt(keyword: "prompt", text: comfyPrompt)]
        )

        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "reanalysis-krea")
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: imageURL.path,
            folderID: folderID
        )
        try await temporary.database.pool.write { db in
            try db.execute(
                sql: """
                    UPDATE images
                    SET metadata_state = 2, metadata_parser_version = 1
                    WHERE id = ?
                    """,
                arguments: [imageID]
            )
        }

        let engine = MetadataBackfillEngine(database: temporary.database, batchSize: 10)
        #expect(try await temporary.database.fetchPendingMetadataCount(
            reachableFolderIDs: [folderID]
        ) == 1)
        let stats = try await engine.run(reachableFolderIDs: [folderID])

        #expect(stats.processed == 1)
        let metadata = try #require(
            try await temporary.database.fetchMetadata(imageID: imageID)
        )
        #expect(metadata.state == .parsed)
        #expect(metadata.parserVersion == MetadataParserVersion.current)
        #expect(metadata.prompt == "krea portrait")
        #expect(metadata.model == "krea2.safetensors")
    }

    @Test("failed reanalysis keeps existing values and parser version")
    func failedReanalysisKeepsExistingValues() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "reanalysis-failure")
        let imageURL = folderURL.appending(path: "a.png")
        try PNGChunkFixtures.writePNG(
            at: imageURL,
            chunks: [.tEXt(keyword: "parameters", text: parameters)]
        )

        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "reanalysis-failure")
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: imageURL.path,
            folderID: folderID
        )
        try await temporary.database.pool.write { db in
            try db.execute(
                sql: """
                    UPDATE images
                    SET prompt = 'keep prompt', negative_prompt = 'keep negative',
                        seed = 111, model = 'keep model', sampler = 'keep sampler',
                        steps = 10, cfg_scale = 5, loras = '[]',
                        raw_parameters = 'keep raw',
                        metadata_state = 1, metadata_parser_version = 1
                    WHERE id = ?
                    """,
                arguments: [imageID]
            )
        }

        // 読み取りに失敗するPNGへ差し替える（未対応のzTXt圧縮方式）。
        var payload = Data("parameters".utf8)
        payload.append(0)
        payload.append(1)
        payload.append(contentsOf: [0x78, 0x9C, 0x00])
        try PNGChunkFixtures.writePNG(
            at: imageURL,
            chunks: [.raw(type: "zTXt", payload: payload)]
        )

        let engine = MetadataBackfillEngine(database: temporary.database, batchSize: 10)
        let first = try await engine.run(reachableFolderIDs: [folderID])

        #expect(first.processed == 0)
        #expect(first.skipped == 1)

        let kept = try #require(
            try await temporary.database.fetchMetadata(imageID: imageID)
        )
        #expect(kept.prompt == "keep prompt")
        #expect(kept.negativePrompt == "keep negative")
        #expect(kept.seed == 111)
        #expect(kept.model == "keep model")
        #expect(kept.sampler == "keep sampler")
        #expect(kept.steps == 10)
        #expect(kept.cfgScale == 5)
        #expect(kept.rawParameters == "keep raw")
        #expect(kept.state == .parsed)
        #expect(kept.parserVersion == 1)

        // 失敗した行は候補に残り、次の実行でも再試行される。
        let second = try await engine.run(reachableFolderIDs: [folderID])
        #expect(second.processed == 0)
        #expect(second.skipped == 1)

        // 読める状態に戻れば、同じ行が再解析されて版数2になる。
        try PNGChunkFixtures.writePNG(
            at: imageURL,
            chunks: [.tEXt(keyword: "prompt", text: comfyPrompt)]
        )
        let third = try await engine.run(reachableFolderIDs: [folderID])
        #expect(third.processed == 1)

        let updated = try #require(
            try await temporary.database.fetchMetadata(imageID: imageID)
        )
        #expect(updated.state == .parsed)
        #expect(updated.parserVersion == MetadataParserVersion.current)
        #expect(updated.prompt == "krea portrait")
        #expect(updated.model == "krea2.safetensors")
    }

    @Test("current parser version rows are not reanalysis candidates")
    func currentVersionIsNotCandidate() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "candidate-version")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(temporary.database, sha256: "candidate-current")
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: folderURL.appending(path: "missing.png").path,
            folderID: folderID
        )
        try await temporary.database.pool.write { db in
            try db.execute(
                sql: """
                    UPDATE images
                    SET metadata_state = 2, metadata_parser_version = ?
                    WHERE id = ?
                    """,
                arguments: [MetadataParserVersion.current, imageID]
            )
        }

        let candidates = try await temporary.database.fetchMetadataCandidates(
            limit: 10,
            reachableFolderIDs: [folderID]
        )
        #expect(candidates.isEmpty)
        #expect(try await temporary.database.fetchPendingMetadataCount(
            reachableFolderIDs: [folderID]
        ) == 0)
    }

    @Test("old non-PNG rows are marked none with the current parser version")
    func oldNonPNGBecomesNone() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "old-jpeg")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let imageID = try await insertImage(
            temporary.database,
            sha256: "old-jpeg",
            format: "jpeg"
        )
        _ = try await insertFile(
            temporary.database,
            imageID: imageID,
            path: folderURL.appending(path: "photo.jpg").path,
            folderID: folderID
        )
        try await temporary.database.pool.write { db in
            try db.execute(
                sql: """
                    UPDATE images
                    SET metadata_state = 2, metadata_parser_version = 1
                    WHERE id = ?
                    """,
                arguments: [imageID]
            )
        }

        let engine = MetadataBackfillEngine(database: temporary.database)
        let stats = try await engine.run(reachableFolderIDs: [folderID])

        #expect(stats.processed == 1)
        let metadata = try #require(
            try await temporary.database.fetchMetadata(imageID: imageID)
        )
        #expect(metadata.state == .none)
        #expect(metadata.parserVersion == MetadataParserVersion.current)
    }

    private var comfyPrompt: String {
        #"""
        {"1":{"class_type":"UNETLoader","inputs":{"unet_name":"krea2.safetensors"}},
         "2":{"class_type":"KreaTextEncode","inputs":{"text":"krea portrait"}},
         "3":{"class_type":"LoraLoaderModelOnly","inputs":{"lora_name":"krea_style.safetensors","strength_model":0.8,"model":["1",0]}},
         "4":{"class_type":"KSampler","inputs":{"seed":777,"steps":25,"cfg":5.5,"sampler_name":"euler","model":["3",0],"positive":["2",0]}},
         "5":{"class_type":"VAEDecode","inputs":{"samples":["4",0]}},
         "6":{"class_type":"SaveImage","inputs":{"images":["5",0]}}}
        """#
    }

    @Test("reanalysis candidates are processed newest first")
    func candidatesNewestFirst() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let folderURL = try makeFolder(temporary, name: "candidate-order")
        let folderID = try await insertFolder(temporary.database, path: folderURL.path)
        let older = try await insertImage(temporary.database, sha256: "candidate-older")
        let newer = try await insertImage(temporary.database, sha256: "candidate-newer")
        for (imageID, name) in [(older, "older.png"), (newer, "newer.png")] {
            _ = try await insertFile(
                temporary.database,
                imageID: imageID,
                path: folderURL.appending(path: name).path,
                folderID: folderID
            )
        }
        try await temporary.database.pool.write { db in
            try db.execute(
                sql: """
                    UPDATE images
                    SET metadata_state = 2, metadata_parser_version = 1
                    WHERE id IN (?, ?)
                    """,
                arguments: [older, newer]
            )
        }

        let candidates = try await temporary.database.fetchMetadataCandidates(
            limit: 10,
            reachableFolderIDs: [folderID]
        )
        #expect(candidates.map(\.imageID) == [newer, older])
    }

    @Test("metadata updates through the batch API refresh FTS")
    func batchUpdateRefreshesFTS() async throws {
        let temporary = try TemporaryLibrary()
        defer { temporary.cleanup() }

        let imageID = try await insertImage(temporary.database, sha256: "fts-update")
        let metadata = ParsedMetadata(
            prompt: "new prompt token",
            rawParameters: "new prompt token"
        )
        _ = try await temporary.database.updateMetadata([
            MetadataUpdate(imageID: imageID, metadata: metadata, state: .parsed),
        ])

        let ftsCount = try await temporary.database.pool.read { db in
            try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM images_fts WHERE images_fts MATCH ?",
                arguments: ["\"token\""]
            )
        }
        #expect(ftsCount == 1)
    }

    private func makeTemporaryDirectory(prefix: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "\(prefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func makeV2Database(at url: URL) throws {
        let queue = try DatabaseQueue(path: url.path)
        try Migrations.v2OnlyMigrator.migrate(queue)

        try queue.write { db in
            try db.execute(
                sql: "INSERT INTO folders (path, added_at) VALUES (?, ?)",
                arguments: ["/tmp/madobe-v2-folder", "2026-01-01T00:00:00.000Z"]
            )
            let folderID = db.lastInsertedRowID

            for (sha, name) in [("v2-a", "a.png"), ("v2-b", "b.png")] {
                try db.execute(
                    sql: """
                        INSERT INTO images
                          (sha256, width, height, format, rating, is_favorite, added_at, view_count)
                        VALUES (?, 10, 10, 'png', 0, 0, '2026-01-01T00:00:00.000Z', 0)
                        """,
                    arguments: [sha]
                )
                let imageID = db.lastInsertedRowID
                let path = "/tmp/madobe-v2-folder/\(name)"
                try db.execute(
                    sql: """
                        INSERT INTO image_files
                          (image_id, path, folder_id, file_name, size, mtime,
                           is_missing, sort_key, name_sort_key)
                        VALUES (?, ?, ?, ?, 100, 1, 0, ?, ?)
                        """,
                    arguments: [
                        imageID, path, folderID, name,
                        SortKey.make(from: path), SortKey.make(fromName: name),
                    ]
                )
            }
        }
        try queue.close()
    }

    private func backupFiles(in directory: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        .filter { $0.lastPathComponent.hasPrefix("library-") && $0.pathExtension == "sqlite" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func integrityCheck(at url: URL) throws -> String? {
        let queue = try DatabaseQueue(path: url.path)
        defer { try? queue.close() }
        return try queue.read { db in
            try String.fetchOne(db, sql: "PRAGMA integrity_check")
        }
    }
}
