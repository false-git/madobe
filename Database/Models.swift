import Foundation
import GRDB

struct FolderRecord: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "folders"

    var id: Int64?
    var path: String
    var label: String?
    var addedAt: String
    var lastScannedAt: String?
    var lastScanError: String?

    enum CodingKeys: String, CodingKey {
        case id
        case path
        case label
        case addedAt = "added_at"
        case lastScannedAt = "last_scanned_at"
        case lastScanError = "last_scan_error"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct ImageRecord: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "images"

    var id: Int64?
    var sha256: String
    var width: Int
    var height: Int
    var format: String
    var mediaType: String
    var durationMS: Int64?
    var rating: Int
    var isFavorite: Bool
    var addedAt: String
    var lastViewedAt: String?
    var viewCount: Int
    var prompt: String?
    var negativePrompt: String?
    var seed: Int64?
    var model: String?
    var sampler: String?
    var steps: Int?
    var cfgScale: Double?
    var loras: String?
    var rawParameters: String?
    var metadataState: Int
    var metadataParserVersion: Int

    enum CodingKeys: String, CodingKey {
        case id
        case sha256
        case width
        case height
        case format
        case mediaType = "media_type"
        case durationMS = "duration_ms"
        case rating
        case isFavorite = "is_favorite"
        case addedAt = "added_at"
        case lastViewedAt = "last_viewed_at"
        case viewCount = "view_count"
        case prompt
        case negativePrompt = "negative_prompt"
        case seed
        case model
        case sampler
        case steps
        case cfgScale = "cfg_scale"
        case loras
        case rawParameters = "raw_parameters"
        case metadataState = "metadata_state"
        case metadataParserVersion = "metadata_parser_version"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct ImageFileRecord: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "image_files"

    var id: Int64?
    var imageID: Int64
    var path: String
    var folderID: Int64?
    var fileName: String
    var size: Int64
    var mtime: Double
    var isMissing: Bool
    var sortKey: String

    enum CodingKeys: String, CodingKey {
        case id
        case imageID = "image_id"
        case path
        case folderID = "folder_id"
        case fileName = "file_name"
        case size
        case mtime
        case isMissing = "is_missing"
        case sortKey = "sort_key"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct CollectionRecord: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "collections"

    var id: Int64?
    var name: String
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case createdAt = "created_at"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

struct TagRecord: Codable, FetchableRecord, MutablePersistableRecord, Identifiable, Sendable {
    static let databaseTableName = "tags"

    var id: Int64?
    var name: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
