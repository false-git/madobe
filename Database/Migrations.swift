import Foundation
import GRDB

/// スキーマのマイグレーション。v1はM2、v2はM3の範囲。
/// 既存DBを壊さないよう、適用済みの版は変更しない。
enum Migrations {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        registerV1(&migrator)
        registerV2(&migrator)
        return migrator
    }

    /// テストでv1のDBを作るときだけ使う。
    static var v1OnlyMigrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        registerV1(&migrator)
        return migrator
    }

    private static func registerV1(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v1") { db in
            try db.execute(sql: v1SQL)
        }
    }

    private static func registerV2(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("v2") { db in
            try db.execute(sql: v2SQL)
            try backfillNameSortKeys(db)
        }
    }

    /// v2で追加した `name_sort_key` を既存行へ埋める。
    /// 21,622行程度なら1トランザクションで十分速い。
    private static func backfillNameSortKeys(_ db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT id, file_name FROM image_files")
        let statement = try db.makeStatement(
            sql: "UPDATE image_files SET name_sort_key = ? WHERE id = ?"
        )

        for row in rows {
            let id: Int64 = row["id"]
            let fileName: String = row["file_name"]
            try statement.execute(arguments: [SortKey.make(fromName: fileName), id])
        }
    }

    private static let v1SQL = """
    CREATE TABLE folders (
      id              INTEGER PRIMARY KEY AUTOINCREMENT,
      path            TEXT NOT NULL UNIQUE,
      label           TEXT,
      added_at        TEXT NOT NULL,
      last_scanned_at TEXT,
      last_scan_error TEXT
    );

    CREATE TABLE images (
      id             INTEGER PRIMARY KEY AUTOINCREMENT,
      sha256         TEXT NOT NULL UNIQUE,
      width          INTEGER NOT NULL,
      height         INTEGER NOT NULL,
      format         TEXT NOT NULL,
      rating         INTEGER NOT NULL DEFAULT 0 CHECK (rating BETWEEN 0 AND 5),
      is_favorite    INTEGER NOT NULL DEFAULT 0 CHECK (is_favorite IN (0, 1)),
      added_at       TEXT NOT NULL,
      last_viewed_at TEXT,
      view_count     INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE image_files (
      id         INTEGER PRIMARY KEY AUTOINCREMENT,
      image_id   INTEGER NOT NULL REFERENCES images(id) ON DELETE RESTRICT,
      path       TEXT NOT NULL UNIQUE,
      folder_id  INTEGER REFERENCES folders(id) ON DELETE SET NULL,
      file_name  TEXT NOT NULL,
      size       INTEGER NOT NULL,
      mtime      REAL NOT NULL,
      is_missing INTEGER NOT NULL DEFAULT 0 CHECK (is_missing IN (0, 1)),
      sort_key   TEXT NOT NULL
    );

    CREATE TABLE tags (
      id   INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL UNIQUE
    );

    CREATE TABLE image_tags (
      image_id INTEGER NOT NULL REFERENCES images(id) ON DELETE CASCADE,
      tag_id   INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
      PRIMARY KEY (image_id, tag_id)
    );

    CREATE INDEX idx_image_files_image  ON image_files(image_id, is_missing);
    CREATE INDEX idx_image_files_folder ON image_files(folder_id, is_missing, sort_key);
    CREATE INDEX idx_image_files_sort   ON image_files(sort_key);
    CREATE INDEX idx_images_rating      ON images(rating);
    CREATE INDEX idx_images_favorite    ON images(is_favorite);
    CREATE INDEX idx_images_added       ON images(added_at);
    CREATE INDEX idx_images_last_viewed ON images(last_viewed_at);
    CREATE INDEX idx_image_tags_tag     ON image_tags(tag_id, image_id);
    """

    private static let v2SQL = """
    CREATE TABLE collections (
      id         INTEGER PRIMARY KEY AUTOINCREMENT,
      name       TEXT NOT NULL,
      created_at TEXT NOT NULL
    );

    CREATE TABLE collection_items (
      collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
      image_id      INTEGER NOT NULL REFERENCES images(id) ON DELETE CASCADE,
      position      INTEGER NOT NULL,
      added_at      TEXT NOT NULL,
      PRIMARY KEY (collection_id, image_id)
    );

    CREATE UNIQUE INDEX idx_collection_items_position
      ON collection_items(collection_id, position);
    CREATE INDEX idx_collection_items_image
      ON collection_items(image_id);
    CREATE INDEX idx_collections_name
      ON collections(name);

    ALTER TABLE image_files ADD COLUMN name_sort_key TEXT NOT NULL DEFAULT '';
    CREATE INDEX idx_image_files_name_sort
      ON image_files(name_sort_key);
    """
}
