# M2 実装プラン：ライブラリ層

- 対象SPEC：`docs/SPEC.md` v0.1（§4 技術スタック、§6 データモデル、§7 走査、§12 M2）
- 前提：M1完了・mainへマージ済み（2026-11-04）。作業ツリーはクリーン
- 作成日：2026-11-04
- 状態：計画（実装未着手）

## 1. ゴールと受け入れ

フォルダ直読みをDBベースのライブラリに置き換え、複数フォルダ・差分スキャン・内容ハッシュ・★・タグ・お気に入り・サイドバー絞り込みを成立させる。

受け入れ（SPEC §12 M2）：

1. ファイルを移動しても、再スキャン後に★・タグ・お気に入りが付いてくる
2. NASを外してもライブラリが壊れず、生成済みサムネイルで一覧できる
3. 起動時はDBから即座に一覧を出し、走査はバックグラウンドで進む（21,622枚でも起動待ちをしない）
4. 変更のない21,622枚の再スキャンでハッシュ再計算が0件であること

M2で追加する非機能目標は §10 に置く。M1の「21,622枚の列挙に約66秒」は、起動時はDB参照で回避し、再スキャン側は高速列挙で短縮する。

## 2. このプランで決めたこと

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| DB | GRDB.swift の最新安定版を `exactVersion` で固定。追加依存はこれのみ | SPEC §4・ユーザー指示 |
| DB接続 | `DatabasePool`（WAL）。書き込みは単一writer、読みは並行 | SPEC §4 |
| DB配置 | `~/Library/Application Support/Madobe/library.sqlite`。`MADOBE_DATA_ROOT` で開発時のみ上書き | DBはユーザーデータ。キャッシュと分離 |
| スキーマ | v1でM2に必要なテーブル・列のみ作成。M3のコレクション、M4の生成メタデータ列・FTSは作らない | 「先取りしない」・SPEC §6.2 |
| 同一性 | `images.sha256`。パスは `image_files` の属性 | SPEC §3-2・§6 |
| 走査契機 | フォルダ登録時＋手動「再スキャン」。起動時の自動走査はしない | FSEventsはM4。NAS未接続時の暴走を避ける |
| 複数フォルダ | 追加・登録解除の両方をM2に含む。入れ子／重複登録は拒否 | 実用上、解除がないと運用できない |
| 登録解除 | `folders` 行を削除し、配下の `image_files.folder_id=NULL, is_missing=1`。`images` と評価は残す | 非破壊（SPEC §3-1） |
| missing判定 | フォルダの列挙が正常完了したときだけ適用。未到達・失敗・中止時は変更しない | NAS切断で壊さない |
| 大量missing | 既存の非missingが50件以上かつ50%以上がmissingになる走査は自動適用せず警告 | 空のマウントポイント誤認対策 |
| サムネイルキー | 内容SHA-256＋長辺。M1キャッシュは初回スキャン時に旧キーから移行を試み、後片付けで削除 | M1持ち越し・SPEC §8.1 |
| 既定の並び | 登録フォルダ内はパスの自然順（`sort_key`）。「最近追加」「最近見た」は専用順 | §9.1の並び替えUI自体はM3以降 |
| タグ名 | NFC＋前後空白除去。大文字小文字は区別（SPECのUNIQUEに従う） | 追加仕様を増やさない |
| テスト | `MadobeTests`（Swift Testing）と `MadobeBench`（CLI）をXcodeGenで追加 | マイグレーション・走査をUI前に検証 |
| グリッド操作 | 単クリックで選択、ダブルクリック／Returnでビューアを開く | グリッドで★・タグを編集するため |

## 3. やらないこと（M2の非目標）

- コレクション、手動並べ替え、スライドショー（M3）
- 生成メタデータのパース、FTS検索、FSEvents自動監視（M4）
- 動画、ZIP/CBZ、画像編集、書き出し（SPEC §2・§11）
- 並び替えUI、複数選択、ドラッグ＆ドロップ（M3以降。M2は単一選択）
- 検索フィールド、モデル／Seed／LoRA絞り込み（M4）
- ボリュームUUIDによるNAS同一性判定。M2はパス一致のみ

## 4. M1からの移行方針

### 4.1 ライブラリデータ

M1にはライブラリDBが存在しない。評価・タグ・コレクション・閲覧履歴の移行対象はなく、M2初回起動でDBを新規作成する。

M1が永続化していたのは以下だけ。

| 種別 | 移行 |
| --- | --- |
| `UserDefaults` の `gridCellWidth` | そのまま引き継ぐ |
| サムネイルディスクキャッシュ | 旧キーから移行を試み、失敗分は再生成（4.2） |
| 最後に開いていたフォルダ | M1では未永続化。引き継げないため、M2でユーザーが再登録する |
| DB | 新規作成。スキーマ移行なし |

### 4.2 サムネイルキャッシュの移行

M1のキーは `SHA256(正規化パス + size + mtime)`、M2は内容 `SHA256`。両者は同じ64桁hexで区別できないため、レイアウトをバージョン分離する。

- 新配置：`~/Library/Caches/Madobe/thumbs/v2/<sha先頭2文字>/<sha>_<長辺>.jpg`
- 旧配置：`~/Library/Caches/Madobe/thumbs/<fingerprint先頭2文字>/<fingerprint>_<長辺>.jpg`

移行手順：

1. 初回スキャンでファイルの `path`・`size`・`mtime` を得た時点で、旧キーを再計算する
2. 旧キャッシュ（256/512）が存在すれば、内容ハッシュのv2位置へ移動する（コピーではなくmove。失敗は無視）
3. v2に既存があれば旧ファイルは削除する
4. 全登録フォルダの初回スキャンが正常完了した後、旧配置ディレクトリをバックグラウンドで削除する
5. 移行できなかった分は従来どおり遅延生成する

旧キー計算はM1の `FileFingerprint` を `LegacyThumbnailKey` として残し、移行完了後に削除する。`size`・`mtime` がM1時点と一致するファイルだけが対象なので、内容が変わっていれば旧キーも変わり、誤ったサムネイルは使われない。

### 4.3 コードの置き換え

| M1 | M2 |
| --- | --- |
| `BrowserState.imageURLs`（フォルダ直読み） | `LibraryStore.items`（DBクエリ） |
| `FolderScanner.imageURLs` | `Scanner/` の列挙・走査に発展。`supportedExtensions` は `ScanRules` へ |
| `FileFingerprint` | 内容SHA-256は `ContentHasher`。旧キーは移行時のみ `LegacyThumbnailKey` |
| `ThumbnailStore.thumbnailData(for:size:)` | `thumbnailData(identity:sourceURL:size:)`。identityは内容ハッシュ |
| `ImageCache.image(for:...)` | `image(identity:sourceURL:...)`。移動後もキャッシュが効く |
| `ContentView` のVStack | `NavigationSplitView`（サイドバー／グリッド／インスペクタ） |
| `ViewerWindow` のURL配列 | `LibraryItem` 配列。現在画像はIDで保持 |
| `Tools/media-benchmark.swift` | DB走査を含む `Tools/library-benchmark.swift`（`MadobeBench`） |

置き換えはM2-4で一括して行う。M2-1〜M2-3の間はM1のUIを動かしたまま、DBとスキャナをCLI・テストで検証する。

### 4.4 スキーマの版管理

- `DatabaseMigrator` で番号付きマイグレーション。v1はM2受け入れまで修正してよいが、受け入れ後は凍結する
- M3でv2（collections）、M4でv3（メタデータ列・FTS）を追加する
- 開発中にv1を変更した場合は、開発用DBを削除して作り直す。リリースビルドではDBを自動削除しない
- M3以降、既存DBへマイグレーションを適用する前に `VACUUM INTO` でバックアップを取る（M2では新規作成のみのため不要）

## 5. データモデルとマイグレーション

### 5.1 v1テーブル

```sql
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
```

`folders.last_scanned_at`・`last_scan_error` と `image_files.sort_key` はSPEC §6への追加。前者は走査状態の表示、後者は自然順をSQLで高速に得るための実装列で、ユーザー向け機能ではない。

### 5.2 インデックス

```sql
CREATE INDEX idx_image_files_image  ON image_files(image_id, is_missing);
CREATE INDEX idx_image_files_folder ON image_files(folder_id, is_missing, sort_key);
CREATE INDEX idx_image_files_sort   ON image_files(sort_key);
CREATE INDEX idx_images_rating      ON images(rating);
CREATE INDEX idx_images_favorite    ON images(is_favorite);
CREATE INDEX idx_images_added       ON images(added_at);
CREATE INDEX idx_images_last_viewed ON images(last_viewed_at);
CREATE INDEX idx_image_tags_tag     ON image_tags(tag_id, image_id);
```

`images.sha256` と `image_files.path` はUNIQUE制約のインデックスを使う。主要クエリはテストで `EXPLAIN QUERY PLAN` を確認する。

### 5.3 M3・M4へ延期するもの

| 延期先 | 内容 |
| --- | --- |
| M3 | `collections`、`collection_items` |
| M4 | `images.prompt` / `negative_prompt` / `seed` / `model` / `sampler` / `steps` / `cfg_scale` / `loras` / `raw_parameters`、`images_fts` |

M4の列追加はnullableの `ALTER TABLE ADD COLUMN` で行う。v1に空列を先置きしない。

### 5.4 値の正規化

- パス：絶対パスに変換し、`standardizedFileURL`、NFC（`precomposedStringWithCanonicalMapping`）。登録フォルダのルートだけはシンボリックリンクを解決する
- ファイル名：NFC。`image_files.file_name` は表示用
- `sort_key`：NFC＋小文字化した絶対パス。数字列を12桁ゼロ詰めして自然順にする（`img2` < `img10`）。同値は `path` で決着
- 日時：UTCのISO8601固定幅（ミリ秒3桁、`YYYY-MM-DDTHH:MM:SS.sssZ`）。文字列の辞書順が時刻順になる
- `mtime`：Unix epoch秒（REAL）。SPEC §6に従う
- `format`：ImageIOのUTTypeから `png` / `jpeg` / `webp` / `heic` / `gif` に正規化
- `width` / `height`：EXIF回転（orientation 5〜8）を反映した表示上の寸法

### 5.5 DB接続設定

- `DatabasePool`（WAL）。`foreignKeys = true`、`busyTimeout = 5秒`、`synchronous = NORMAL`
- 大量書き込みの後は `PRAGMA wal_checkpoint(TRUNCATE)` を実行し、WALの肥大を抑える
- 読み取りは `pool.read`、書き込みは `pool.write`。Viewsから直接触らない
- actor境界を越える値はSendableなDTO（`LibraryItem`、`ScannedFile`、`ScanProgress`）に写す。GRDBの `Row` を外へ出さない

## 6. スキャン設計

### 6.1 パイプライン

```
登録フォルダ
  → 列挙（FolderWalker：パス・size・mtime・種別）
  → 差分判定（image_files と突き合わせ）
  → 必要なファイルだけ内容SHA-256＋ImageIOプロパティ
  → バッチ書き込み（images / image_files）
  → 走査後にmissing確定・移動の統合
  → 進捗をUIへ
```

列挙はストリームで行い、全件列挙の完了を待たずにバッチ処理を始める。21,622枚でも最初の画像が早く出る。

### 6.2 差分判定

| 状態 | 判定 | 動作 |
| --- | --- | --- |
| パス既知・size/mtime一致 | 高速パス | ハッシュしない。`is_missing=0` に戻す |
| パス既知・size/mtime変更 | 要確認 | ハッシュを計算する |
| 上記でハッシュ同一 | 内容不変 | `size`・`mtime`・`file_name`・`sort_key` を更新。画像は同一のまま |
| 上記でハッシュ相違 | 内容が別物 | 新ハッシュの画像へ `image_files.image_id` を付け替える。旧画像は残す |
| パス新規・既知ハッシュ | コピー／移動 | 既存 `images` に `image_files` を追加（移動は6.4で統合） |
| パス新規・未知ハッシュ | 新規画像 | `images` と `image_files` を同一トランザクションで挿入 |
| パス不存在（列挙成功フォルダ） | 消失 | `is_missing=1` |
| フォルダ未到達・列挙失敗・中止 | 不明 | `is_missing` を変更しない |
| 巨大なmissing（6.3） | 異常疑い | 自動適用せず警告。強制実行のみ適用 |

「既知」の照合は `image_files.path`（UNIQUE）と `images.sha256`（UNIQUE）で行う。1件ずつのSELECTになるが、インデックスで十分速い。バッチ内では同一トランザクションのprepared statementを使う。

### 6.3 missing・到達不能・安全弁

- **未到達**：登録フォルダのルートが存在しない、またはディレクトリでない場合は `unreachable`。配下のmissingは一切変更しない
- **列挙失敗**：途中でI/Oエラー等が出たフォルダは `failed`。部分的な結果は登録してよいが、missing確定はしない
- **正常完了**：列挙が最後まで成功したフォルダだけ、未発見の既知パスを `is_missing=1` にする
- **復帰**：再発見されたら `is_missing=0`
- **大量missingの安全弁**：そのフォルダの既存非missingが50件以上、かつ今回missingになる件数が既存の50%以上なら、missingを適用せず `last_scan_error` に警告を残す。UIは「大量のファイルが見つかりません。NASの接続を確認してください」と表示し、明示操作で強制適用できる
- **UI上の区別**：
  - `is_missing=1`＝正常な走査で存在しなかった（確認済みの消失）
  - `sourceUnavailable`＝フォルダが未到達、またはまだ走査していない（未確認）。DBには保存せず、起動時と走査前のルート確認から実行時状態として持つ
- サムネイルはどちらの場合も内容ハッシュのディスクキャッシュを使う。キャッシュがなければ「オフライン」または「実体なし」のプレースホルダを出し、元ファイルの読み取りは試みない

### 6.4 移動・リネームの追従

missing確定後に、今回の走査で新規追加されたファイル行と、今回 `0→1` になったmissing行を突き合わせる。

条件をすべて満たすとき、1つのmissing行を移動として統合する：

1. 同じ `image_id`
2. 新規ファイル行が今回の走査で追加された
3. missing行が今回の走査で `0→1` になった（以前からmissingだった行は対象外）
4. その画像に他の生きたファイル行がない
5. 候補がちょうど1件

統合ではmissing行の `path`・`file_name`・`size`・`mtime`・`folder_id`・`sort_key` を新パスへ更新し、`is_missing=0` に戻して、新規追加した行を削除する。行IDは維持されるため、画像との紐付けは変わらない。

候補が複数ある場合や、未走査フォルダに生きた行がある場合は統合しない。新規行を生かし、旧行はmissingのまま残す（同じ画像に複数実体）。誤ってコピーを移動とみなしても、画像の同一性と評価は変わらないため実害は小さい。

### 6.5 重複内容

同一内容が複数パスにある場合、`images` は1行、`image_files` は複数行。グリッドは画像単位なので1セル。フォルダ絞り込みは「そのフォルダに生きたファイルがある画像」を `EXISTS` で抽出する。サムネイルはハッシュ共有。

代表ファイル（表示・デコード・ビューアに使うパス）の優先順：

1. 選択中フォルダの生きたファイル
2. それ以外の生きたファイル（`id` 昇順）
3. 生きたファイルがなければmissing行（パスの表示のみ）

### 6.6 並列度と書き込み

- 列挙：1本。ディレクトリ単位でバッチを流す
- ハッシュ＋プロパティ読み：ローカル8並列、ネットワーク2並列を既定。`statfs` の `f_flags` でローカル／ネットワークを判定し、設定で上書き可能にする
- 書き込み：単一writer。256件程度のバッチを1トランザクションで書く
- WALチェックポイント：8バッチごと、および走査終了時
- ハッシュはストリーミング（1MBバッファ）で行い、ファイル全体をメモリに載せない
- ハッシュ前後で `size`・`mtime` を再取得し、変化していれば1回だけ再試行。それでも不安定なら今回の走査では登録せず、次回に回す（誤ったハッシュを保存しない）
- 進捗は `AsyncStream<ScanProgress>`。`phase`（列挙／ハッシュ／書き込み／missing確定）、見た件数、ハッシュ件数、登録・更新・missing・移動・エラー件数、現在パスを持つ

### 6.7 列挙の高速化

M1の66秒は、`FileManager.enumerator` の属性取得と、全件の `localizedStandardCompare` が候補。M2では以下を順に適用し、内訳を計測する。

1. 列挙中に必要な属性をまとめて取得し、1ファイルごとの追加 `stat` を避ける
2. ソートは列挙中にしない。`sort_key` を計算してDBへ入れ、表示時にSQLで並べる
3. `getattrlistbulk` を使う `BulkDirectoryWalker` を実装する。名前・種別・size・mtimeをまとめて読み、SMBの往復を減らす
4. ディレクトリシンボリックリンクは追わない（ループ防止）。パッケージ内部と隠しファイルはスキップ
5. `getattrlistbulk` が使えない環境・失敗時は `FileManager.enumerator` にフォールバックする

目標は変更なし21,622枚の再スキャン15秒以内。届かない場合は内訳（列挙／ハッシュ／DB）を `docs/MEASURE-M2.md` に記録し、UIをブロックしないことを優先して継続する。

### 6.8 走査の起動と中止

- 起動時：DBを開いて一覧を表示する。自動走査はしない
- フォルダ登録時：そのフォルダを走査
- 手動：⌘Rまたはサイドバーの「再スキャン」。全登録フォルダを対象にする
- 中止：現在のバッチ完了後に停止。登録済みの行は残す。missing確定はしない。`last_scanned_at` も更新しない
- 同時走査は1本に制限する。走査中に再スキャンを押した場合は、完了後に1回だけ再実行する（キュー1件）

## 7. モジュール構成

```
App/          エントリポイント、メニュー、状態の注入
Library/      LibraryService（DB＋Scannerの窓口）、LibraryStore（@MainActor @Observable）、
              LibraryFilter、LibraryItem、FolderReachability
Database/     LibraryDatabase、Migrations、Models、Queries、DatabaseLocation
Scanner/      ScanRules、FolderWalker（Bulk/Enumerator）、ContentHasher、
              ScanCoordinator、ScanDiff、ScanProgress
Thumbnail/    内容ハッシュキーの生成・ディスクキャッシュ・移行・prune、LegacyThumbnailKey
ImageCache/   ハッシュキーのメモリキャッシュ・先読み
Settings/     DBパス、キャッシュパス、並列度、閾値
Views/        サイドバー、グリッド、インスペクタ、ビューア
Tools/        library-benchmark
Tests/        マイグレーション、走査、クエリ、キャッシュ
```

`Library/` がSPEC §5の「Services」層。依存は `Views → Library → Scanner/Database`、`Views → Thumbnail/ImageCache`。`Database/` と `Scanner/` はSwiftUIに依存させない（`MadobeBench` で共有するため）。

## 8. 段階分け

各段階は「動くものが残る」単位。前段の完了条件を満たしてから次へ進む。M2-1〜M2-3の間はM1のUIがそのまま動き、DBとスキャナはテストとCLIで検証する。

### M2-1：DB基盤とマイグレーション

成果物：

- `project.yml` にGRDB（`exactVersion`）と `MadobeTests` を追加
- `Database/`：`DatabaseLocation`、`LibraryDatabase`、`Migrations` v1、モデル、基本クエリ
- `Library/`：`LibraryFilter`、`LibraryItem`、`LibraryService` の最小形
- 起動時にDBを開く。失敗時は内容を隠さずエラー表示し、DBを自動削除しない
- マイグレーションの単体テスト

完了条件：

- `xcodegen generate` と `xcodebuild build` が通る
- アプリ起動で `library.sqlite` が作成され、WAL・外部キー・v1スキーマになる
- テストで、新規DB、再オープン、インデックス、CHECK制約、外部キー、日時ソートを確認
- M1のフォルダ直読みUIは無変更で動作する

テスト：

- 空DBへのv1適用と再適用（冪等）
- `rating` 0〜5、`is_favorite` 0/1 のCHECK
- `images` 削除が `image_files` に拒否される（RESTRICT）
- `folders` 削除で `folder_id` がNULLになる
- ISO8601文字列の辞書順＝時刻順

### M2-2：初回スキャン（列挙・ハッシュ・登録）

成果物：

- `Scanner/ScanRules`：拡張子、除外規則
- `Scanner/FolderWalker`：まず `FileManager.enumerator` 版。属性の二重取得をしない
- `Scanner/ContentHasher`：ストリーミングSHA-256、前後stat検査、再試行
- `Scanner/ScanCoordinator`：登録→列挙→プロパティ→ハッシュ→バッチ登録
- `Scanner/ImageProperties`：ImageIOから寸法・形式・EXIF回転を取得
- `Tools/library-benchmark.swift` と `MadobeBench` ターゲット
- 進捗の `AsyncStream`

完了条件：

- CLIで1つ以上のフォルダを登録し、DBへ画像が入る
- 同一内容の2ファイルが1画像＋2ファイル行になる
- 壊れた画像はクラッシュせずスキップし、エラー件数に出る
- ハッシュ中にファイルが変わった場合、誤ったハッシュを保存しない
- 1,000枚の初回スキャン（ハッシュ込み）の所要時間と内訳を記録

テスト：

- SHA-256の既知ベクタ
- 新規登録、同一内容の重複、未対応拡張子の除外、隠しファイルの除外
- EXIF回転を含む寸法
- NFC/NFD表記で参照した同一ファイルが同じ `image_files.path` になる（正規化で衝突する別ファイルは2件目をエラー計上）
- 壊れたPNGのスキップ
- ハッシュ中の変更（テスト用に書き換え）で保存されない

### M2-3：差分スキャン・missing・移動追従・高速列挙

成果物：

- `ScanDiff`：パス既知の高速パス、変更時の再ハッシュ、新規パスのハッシュ照合
- missing確定（正常完了フォルダのみ）、未到達・失敗・中止の扱い
- 大量missingの安全弁
- 移動・リネームの統合（6.4）
- `BulkDirectoryWalker`（`getattrlistbulk`）とフォールバック
- 走査結果の内訳（列挙／ハッシュ／DB）をベンチマークに追加
- 登録解除のDB操作（UIはM2-4）

完了条件：

- 変更なしの再スキャンでハッシュ件数が0
- size/mtimeだけ変わったファイルは画像が増えない
- 内容が変わったファイルは新しい画像になり、旧画像は実体なしとして残る
- 同一フォルダ内の移動・リネームで `image_files` の行が付け替わり、画像IDが変わらない
- フォルダ間の移動でも同様
- コピーは新しいファイル行が増え、画像は1つのまま
- 削除でmissing、復帰でmissing解除
- 未到達フォルダのファイルはmissingにならない
- 中止時にmissingが確定しない
- 50%以上missingになる走査は自動適用されない
- 21,622枚の変更なし再スキャンの時間と内訳を記録

テスト：

- 新規／不変／mtimeのみ変更／内容変更／移動／リネーム／フォルダ間移動／コピー／削除／復帰
- 未到達、列挙失敗（読めないディレクトリ）、中止
- 大量missingの閾値（49件/50件、49%/50%の境界）
- 移動統合の候補0件・1件・複数件、未走査フォルダに生きた行がある場合
- `EXPLAIN QUERY PLAN` で主要クエリがインデックスを使う

### M2-4：DBベースUIとサムネイル移行（M1置き換え）

成果物：

- `LibraryStore`：現在の `LibraryFilter`、`items`、選択、走査状態、未到達フォルダ、走査の開始／中止
- `ContentView` を `NavigationSplitView` に変更。サイドバー（すべて／フォルダ。評価系はM2-5で追加）、グリッド、インスペクタの骨格
- フォルダ登録（複数選択可）・登録解除・再スキャン・進捗表示
- `ThumbnailStore`／`ThumbnailDiskCache` を内容ハッシュ＋v2レイアウトへ変更
- `ImageCache` を内容ハッシュ＋source URLへ変更
- M1キャッシュの移行（4.2）と旧配置の後片付け
- `ViewerWindow` を `LibraryItem` ベースへ変更。現在画像はIDで保持
- `ThumbnailCell` はmissing／オフラインを区別して表示。元ファイルを読まないキャッシュヒット経路を保証
- 全フォルダの走査後に `coalesceMoves(newFileIDs:)` を呼び、フォルダ間移動を統合する
- `FolderScanner` の直読みをアプリから外す。`Tools/media-benchmark.swift` を置き換える

完了条件：

- 21,622枚のDBがある状態で、起動からグリッド初回表示まで1秒以内（ウォーム）
- グリッドはDBから表示し、フォルダの列挙完了を待たない
- 複数フォルダを登録でき、入れ子・重複は拒否される
- 登録解除でフォルダが消え、画像と評価は残る
- M1キャッシュがあるファイルは再生成せずに表示される（移行成功率を記録）
- NAS未接続で起動しても、DBとキャッシュ済みサムネイルで一覧でき、クラッシュしない
- ビューアのキー送りがM1同等（p95 50ms以内、先読み済み）
- M1のフォルダ直読みコードがアプリの実行経路から消えている

テスト：

- フィルタごとのクエリ結果（すべて／フォルダ／missing）
- 代表ファイルの優先順（フォルダ内→他フォルダ→missing）
- サムネイルのハッシュキー、v2配置、旧キー移行、移行失敗時の再生成
- オフライン時に生成を試みないこと
- 走査中のUI更新がデバウンスされ、21,622枚で操作を妨げないこと
- 再起動後に同じ一覧が出ること

### M2-5：★・タグ・お気に入り・サイドバー絞り込み

成果物：

- ★0〜5、お気に入り、タグの作成・付与・解除。グリッドとビューアのキー（`F`、`1`〜`5`、`0`、`T`）をDB更新へ接続
- 最小インスペクタ：プレビュー、寸法・形式・パス、★、お気に入り、タグの編集。生成メタデータはM4
- サイドバー：すべて／お気に入り／★4以上／最近追加／最近見た／実体なし／フォルダ／タグ
- 「最近見た」の記録：ビューアで500ms以上表示した画像だけを対象にし、連打では書き込まない。`last_viewed_at` と `view_count` を更新
- タグ名のNFC・空白正規化。大文字小文字は区別
- 絞り込みクエリとサイドバー件数（件数は同一WHEREのCOUNT）

完了条件：

- ★・お気に入り・タグが再起動後も残る
- サイドバーの各項目で正しく絞り込め、件数が一致する
- グリッドの単クリック選択＋キー編集、ダブルクリック／Returnでビューア
- ビューアで★・お気に入り・タグを変更できる
- ファイル移動＋再スキャン後も★・タグ・お気に入りが同じ画像に残る（M2受け入れ）
- 21,622枚で絞り込みクエリp95 150ms以内、UI反映300ms以内

テスト：

- ★の境界（0/1/5、範囲外の拒否）
- お気に入り、タグの付与・解除・重複付与
- 各フィルタの結果と件数
- 「最近追加」「最近見た」の順序
- 500ms未満の表示では `view_count` が増えない
- 移動後のメタデータ保持（M2-3の走査テストと結合）

### M2-6：移行仕上げ・受け入れ計測

成果物：

- 初回起動→フォルダ登録→走査→再起動の通し確認
- M1キャッシュ移行の後片付け（旧配置削除）。`LegacyThumbnailKey` は実M1キャッシュの移行率を確認できるまで残す
- `docs/MEASURE-M2.md`：M1比較、初回／差分の内訳、クエリ、ビューア、10,000枚グリッド、メモリ、オフライン
- M1の残課題の再計測（21,622枚の列挙、10,000枚グリッド、GUI体感、メモリ、ビューアp95）
- `docs/PLAN-M2.md` の進捗更新

完了条件：

- §10の受け入れ計測を実施し、結果と未確認項目を記録
- 失敗項目は原因と対応を記録し、M2受け入れ可否を人が判断
- docsに個人パス・共有名を書いていない
- M3以降の機能（コレクション、スライドショー、FTS、FSEvents）が入っていない

## 9. 実装順序と依存

```
M2-1 DB基盤
  └→ M2-2 初回スキャン
       └→ M2-3 差分・missing・移動・高速列挙
            └→ M2-4 DBベースUI・サムネイル移行
                 └→ M2-5 ★・タグ・お気に入り・絞り込み
                      └→ M2-6 移行仕上げ・受け入れ計測
```

順序の理由：

1. **DBを先に固定**しないと、スキャナとUIのやり直しが大きい。v1スキーマとクエリをテストで固める
2. **スキャナをUIより先に**作る。走査の正しさをCLIとテストで確認してから画面を載せる。M1のUIはこの間も動く
3. **性能対策（M2-3）をUI移行前**に置く。21,622枚の列挙が遅いままUIを載せると、起動・更新の設計をやり直すことになる
4. **UI移行（M2-4）でサムネイルキーも同時に**変える。パス依存のM1コードを残さない
5. **評価系（M2-5）はUIの後**。選択・インスペクタ・フィルタの器ができてから接続する
6. **計測は最後**に通しで行う。ただし各段階で数値を取り、悪化を早く見つける

各段階の終わりに `xcodegen generate` → `xcodebuild build` → `xcodebuild test` を通し、段階ごとにコミットする。

## 10. 受け入れ計測

### 10.1 目標値

| 項目 | 目標 | 備考 |
| --- | --- | --- |
| DB起動＋21,622枚のグリッド初回表示 | ウォーム1秒以内、コールド2秒以内 | サムネイル生成は含めない |
| 変更なし21,622枚の再スキャン | 15秒以内（M1は66秒） | ハッシュ0件。届かない場合は内訳を記録 |
| 1,000枚の初回スキャン（ハッシュ込み） | 60秒以内（SPEC §7） | NAS。コールド |
| 絞り込みクエリ（21,622枚） | p95 150ms以内 | DBクエリのみ |
| 絞り込みのUI反映 | p95 300ms以内 | クエリ＋配列構築 |
| ビューアのキー送り | p95 50ms以内 | 先読み済み。`viewer.navigation` |
| 10,000枚グリッドのスクロール | 体感で引っ掛かりなし | InstrumentsのHitch Timeも記録 |
| 画像メモリキャッシュ | 512MB上限を超えない | Allocations／VM Tracker |
| オフライン起動 | クラッシュせず、キャッシュ済みサムネイルを表示 | missingにしない |

M1の残課題との対応：

| M1の残課題 | M2での扱い |
| --- | --- |
| 21,622枚の列挙66秒 | 起動はDB参照で回避。再スキャンは6.7で短縮し、M2-6で再計測 |
| サムネイルキーを内容ハッシュへ | M2-4で移行＋旧キーの再利用 |
| GUI体感スクロール | M2-6で10,000枚を確認 |
| メモリ使用量 | M2-6でInstruments計測 |
| 10,000枚グリッド | M2-6で確認 |
| ビューアp95 | M2-6で再計測 |
| 原寸モードのメモリピーク | M2-6で参考値として記録 |

### 10.2 手順

1. テスト用のデータルートとキャッシュルートを分離し、クリーンな状態から始める
2. 1,000枚のフォルダを登録し、初回スキャン（ハッシュ込み）の時間と内訳を取る
3. 同じDBで変更なし再スキャンを行い、ハッシュ0件と時間を確認する
4. 21,622枚のフォルダで、起動→グリッド表示、変更なし再スキャン、絞り込みクエリを計測する
5. ファイルの移動・リネーム・コピー・削除・復帰を行い、★・タグ・お気に入りが追従することを確認する
6. NASを切断して再起動し、一覧・サムネイル・ビューアの挙動を確認する
7. 再マウントして再スキャンし、missingが解除されることを確認する
8. 10,000枚のグリッドを10秒連続スクロールし、体感とHitch Timeを記録する
9. ビューアで `→` を10秒連打し、`viewer.navigation` のp50/p95/maxを出す
10. InstrumentsのAllocations／VM Trackerでメモリを、Points of Interestでsignpostを確認する

数値はすべて `docs/MEASURE-M2.md` に、日時・枚数・マシン・結果・ボトルネック推定を残す。個人パスや共有名は書かない。

### 10.3 受け入れテスト表

| # | 操作 | 期待 |
| --- | --- | --- |
| 1 | フォルダA・Bを登録 | 両方がサイドバーに出て、走査が進む |
| 2 | 入れ子／重複フォルダを登録 | 拒否され、既存登録が壊れない |
| 3 | 1,000枚の初回スキャン | 60秒以内。画像が順次現れる |
| 4 | アプリ再起動 | 再スキャンなしで一覧が出る |
| 5 | 変更なし再スキャン | ハッシュ0件。15秒以内（21,622枚） |
| 6 | 同一フォルダ内で移動・リネーム | 再スキャン後も同じ画像。★・タグ・お気に入りが残る |
| 7 | フォルダ間で移動 | 同上。移動元フォルダの絞り込みから消え、移動先に出る |
| 8 | 同一内容をコピー | 画像は1つ、ファイル実体が2つ。評価は共通 |
| 9 | ファイル削除 | `is_missing=1`。「実体なし」に出る。クラッシュしない |
| 10 | 削除ファイルを復帰 | 再スキャンで `is_missing=0` |
| 11 | NAS切断して起動 | 大量missingにならない。キャッシュ済みサムネイルを表示。ビューアはエラー表示 |
| 12 | NAS再接続して再スキャン | 通常状態に戻る |
| 13 | 登録解除 | フォルダが消え、画像と評価は残る。再登録で再紐付け |
| 14 | 空のマウントポイントを走査 | 大量missingの安全弁が働き、自動適用しない |
| 15 | 10,000枚グリッド | スクロールが引っ掛からない |
| 16 | ビューア連打 | p95 50ms以内（先読み済み） |
| 17 | 絞り込み切り替え | 各項目の件数と一覧が一致。p95 150ms以内 |
| 18 | タグ・★・お気に入り | 再起動後も残る。グリッド／ビューアのキーで編集できる |
| 19 | M1キャッシュがある状態で移行 | 再生成せず表示される割合を記録。失敗分は再生成 |
| 20 | 21,622枚のDBでメモリ計測 | 画像キャッシュが512MB上限内 |

### 10.4 実行コマンド

```sh
xcodegen generate
xcodebuild -project Madobe.xcodeproj -scheme Madobe \
  -configuration Debug -derivedDataPath .build build
xcodebuild -project Madobe.xcodeproj -scheme Madobe \
  -destination 'platform=macOS' test
open .build/Build/Products/Debug/Madobe.app
```

ベンチマーク：

```sh
xcodebuild -project Madobe.xcodeproj -scheme MadobeBench \
  -configuration Release -derivedDataPath .build build
MADOBE_DATA_ROOT=/tmp/madobe-m2-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m2-cache \
  .build/Build/Products/Release/MadobeBench /path/to/folder-a /path/to/folder-b
```

2回目の実行で差分スキャンを測る。クリーンに戻す場合は一時ディレクトリを削除してから再実行する。

性能ログはM1と同じ。

```sh
MADOBE_PERF=1 <Madobe.app>/Contents/MacOS/Madobe
log stream --style compact \
  --predicate 'subsystem == "net.wizard-limit.madobe" AND category == "performance"' \
  --level info | tee /tmp/madobe-m2-perf.log
```

追加するsignpost：

| signpost | 意味 |
| --- | --- |
| `library.open` | DBオープンとマイグレーション |
| `library.query` | 絞り込みクエリ |
| `scan.enumerate` | フォルダ列挙 |
| `scan.hash` | 内容ハッシュ |
| `scan.write` | DBバッチ書き込み |
| `scan.total` | 走査全体 |

既存の `viewer.navigation`、`thumbnail.load`、`image.downsample`、`image.fullDecode` は継続する。

## 11. リスクと対応

| リスク | 影響 | 対応 |
| --- | --- | --- |
| GRDBのバージョンがSwift 6.4／macOS 27と合わない | ビルド不能 | 実装開始時に最新安定版を確認し `exactVersion` で固定。GRDBは依存を持たないため解決は単純 |
| `.xcodeproj` がgit管理外で `Package.resolved` も残らない | 再現性低下 | `project.yml` の `exactVersion` を正本にする。初回は `xcodebuild -resolvePackageDependencies` |
| 初回ハッシュがNASで非常に遅い | 初回登録に時間がかかる | バックグラウンド・進捗・中止。ネットワークは2並列。UIはDBから先に表示。時間を計測し、必要なら並列度を調整 |
| 21,622枚の列挙が15秒に届かない | 再スキャンが遅い | `getattrlistbulk` を実装し、内訳を計測。届かなくても起動・閲覧はDBでブロックしない。改善項目として記録 |
| ハッシュ中にファイルが変わる | 誤った同一性 | 前後stat、1回再試行、不安定なら次回へ |
| 移動の統合を誤る（コピーを移動とみなす） | パス表示が変わる | 今回 `0→1` のmissingに限定。候補1件のみ。未走査フォルダに生きた行があれば統合しない。テストで固定 |
| NAS切断・空マウントで大量missing | 一覧が壊れて見える | 未到達はmissingにしない。50%以上の安全弁。強制適用は明示操作 |
| 走査中のUI更新でカクつく | 体感悪化 | 256件バッチ＋1秒デバウンス。走査完了時に必ず再読込 |
| WALが肥大する | ディスク圧迫・速度低下 | 8バッチごとと終了時に `wal_checkpoint(TRUNCATE)` |
| Swift 6のSendable違反 | ビルド不能 | GRDBの `Row` をactor外へ出さず、DTOに写す。`DatabasePool` はSendableとして扱う |
| パスのNFC/NFD・大文字小文字の揺れ | 重複登録・移動未検出 | パスはNFC＋standardized。登録ルートはsymlink解決。正規化で衝突する別ファイルは2件目をスキップしエラー計上。テストにNFDファイル名を入れる |
| 日時文字列の形式が揺れる | 「最近追加」の順序が壊れる | 固定幅ISO8601 UTCミリ秒。フォーマッタを1箇所に限定 |
| サムネイル移行で誤った画像を使う | 表示不一致 | 旧キーはsize/mtime一致時のみ。v2に既存があれば旧を消す。失敗時は再生成 |
| 旧キャッシュ削除が早すぎる | 未登録フォルダのキャッシュ喪失 | 全登録フォルダの初回スキャン正常完了後に削除。未登録分は再生成で許容 |
| DB破損 | ライブラリ喪失 | 起動失敗時は自動削除せず、DBパスを提示してエラー表示。M3以降でバックアップを追加 |
| テスト用NASを毎回用意できない | 検証不足 | ローカル一時フォルダの自動テストを基本にし、実NASはM2-6で1回通す |

## 12. 前提・確認事項

実装前に決め切れないものは、実装中に数値を取って判断する。

- GRDBの具体的なバージョンは実装開始時に最新安定版を確認する
- 15秒／1秒などの目標は、実測後にハードウェアとNASの実力に合わせて見直す。その場合もM1の66秒より悪化させない
- 「最近追加」「最近見た」は件数制限を設けず、全件を順序付きで返す。21,622枚で重ければM2-6で上限を導入する
- 並び替えUI、複数選択、ドラッグ＆ドロップはM3以降。M2は単一選択と既定順のみ
- NASのマウントポイントが変わった場合の同一性はM2では扱わない。同じパスに再マウントする前提

## 13. 進捗

2026-11-04：M2-1完了。GRDB 7.12.0を導入し、v1マイグレーション、基本クエリ、起動時のDBオープンとエラーバナー、単体テスト14件を追加。M1のフォルダ直読みUIは維持。

2026-11-04：M2-2完了。列挙・ストリーミングSHA-256・ImageIOプロパティ・並列準備・バッチ登録・進捗ストリームと `MadobeBench` を追加。ローカル合成1,000枚の予備計測を `docs/MEASURE-M2.md` に記録。単体テスト22件。

2026-11-04：M2-3完了。path+size+mtimeの高速パス、差分更新、missing、大量missingの安全弁、移動統合、`getattrlistbulk` による高速列挙を追加。21,622枚の変更なし再スキャンをローカルで245.8ms（bulk）／472.8ms（enumerator）に短縮。単体テスト33件。

2026-11-04：M2-4完了。DBベースの3ペインUI、複数フォルダ登録・登録解除・再スキャン、内容ハッシュのサムネイル／表示キャッシュ、M1キャッシュ移行、オフライン表示、ビューアのID基準ナビゲーションを追加。21,622枚のDBで起動後196.5msで一覧を取得。単体テスト36件。

2026-11-04：M2-5完了。★・お気に入り・タグ編集、サイドバーの全フィルタと件数、最近追加／最近見た、500ms滞在後の閲覧記録、グリッド／ビューアのキー操作を追加。21,622枚でフィルタ取得は最大64.8ms。単体テスト40件。

2026-11-04：M2-6完了。21,622枚のローカル合成データで受け入れ計測を実施。起動後の一覧取得199.4ms、変更なし再スキャン245.8ms（bulk）、ビューア送りp95 7.2ms、10,000枚相当スクロール後のRSS 258.9MB、オフラインでキャッシュ済みサムネイル表示を確認。NAS実機、GUIの体感、Hitch Time、実M1キャッシュ移行率は未確認として `docs/MEASURE-M2.md` に記録。`LegacyThumbnailKey` は実キャッシュ確認まで残す。

2026-11-04：M2-6後の改善として、グリッドのカーソルキー移動（左右1枚、上下1行）と選択セルへの自動スクロールを追加。単体テスト44件。

2026-11-04：実NAS（SMB）計測。1,112枚の初回スキャンは8並列82.8秒／既定2並列161.7秒で60秒目標は未達、変更なし再スキャンは4.06秒。21,622枚の列挙はbulk 64.1秒／enumerator 238.4秒で、再スキャン15秒目標は未達。実NASのビューア送りはp95 6.9ms。21,622枚の初回ハッシュと実NAS切断は未実施。結果は `docs/MEASURE-M2.md` に記録。

- [x] M2-1 DB基盤とマイグレーション
- [x] M2-2 初回スキャン
- [x] M2-3 差分スキャン・missing・移動追従・高速列挙
- [x] M2-4 DBベースUI・サムネイル移行
- [x] M2-5 ★・タグ・お気に入り・絞り込み
- [x] M2-6 移行仕上げ・受け入れ計測
