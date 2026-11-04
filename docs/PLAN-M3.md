# M3 実装プラン：コレクションとスライドショー

- 対象SPEC：`docs/SPEC.md` v0.1（§2 スコープ、§6 データモデル、§9.1 メインウィンドウ、§9.4 スライドショー、§12 M3）
- 前提：M2完了・mainへマージ済み（2026-11-04）。`M3` ブランチを main から作成済み。作業ツリーはクリーン
- 参考：`docs/PLAN-M2.md`（M2の決定事項・現在の構成）、`docs/MEASURE-M2.md`（性能上の制約）
- 作成日：2026-11-04
- 状態：計画（実装未着手）

## 1. ゴールと受け入れ

コレクション（手動順のプレイリスト）を作り、グリッドからドラッグ＆ドロップで画像を追加し、手動で並べ替え、その順序のままビューアで通し見できるようにする。さらに §9.4 のスライドショー（間隔・末尾動作・固定シャッフル・手動送り・先読み）をビューアに載せる。

M3の受け入れ（SPEC §12 M3）：

1. コレクションを新規作成でき、名前変更・削除ができる
2. グリッドからドラッグ＆ドロップで画像を追加でき、追加順が保持される
3. コレクション内で手動並べ替えができ、再起動後も順序が残る
4. コレクションを開くと、その手動順でグリッド・ビューア・スライドショーが動く
5. スライドショーが指定間隔で進み、ループ／停止／次のコレクションを選べる
6. シャッフルはセッション内で順序が固定され、再生中に手動送りするとタイマーが数え直される
7. 再生中は前方5枚の先読みになり、切り替えで黒画面の待ちが出ない

非機能の受け入れ：

- M2の性能を悪化させない。21,622枚DBでの絞り込み・ビューア送り・グリッドスクロールがM2の目標内に収まる
- コレクションの追加・並べ替え・件数取得が、1,000件・10,000件でも操作を待たせない（目標は §12.1）
- 既存DB（v1）は自動でv2へ移行し、移行前にバックアップが作られる。画像・★・タグ・お気に入りは失われない
- 新しい依存ライブラリを追加しない（GRDB 7.12.0のみ）

M3の非目標は §3、M2からの移行は §4 に置く。

## 2. このプランで決めたこと

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| スキーマ | マイグレーション `v2` を追加。M3の範囲だけを作る | SPEC §6.2、PLAN-M2 §4.4 |
| コレクションの同一性 | `collection_items` は `image_id` を持つ。ファイルパスやハッシュは持たない | ファイル移動・重複内容でもコレクションが壊れない（SPEC §3-2） |
| `position` | 0始まりの連番。`UNIQUE(collection_id, position)` を張る。並べ替えはトランザクション内の2相更新 | SPEC §6.1「0始まり、コレクション内で一意」 |
| 並べ替えの更新範囲 | 位置が変わる範囲だけを2相で更新する。全件更新はしない | 1,000〜10,000件でもp95目標を守る |
| コレクション名 | NFC＋前後空白除去。空名は拒否。重複名はUIで警告して拒否（DBにUNIQUEは置かない） | SPECにUNIQUE指定がない。DB制約を増やさない |
| コレクション削除 | `collections` を削除し `collection_items` はCASCADE。`images`・`image_files`・評価は残す | 非破壊（SPEC §3-1） |
| コレクションからの画像削除 | コレクション所属だけを消す。画像・評価は残す。確認ダイアログは出さない（取り消し不能だが非破壊） | 誤操作の復旧は再追加で足りる |
| 追加順 | 追加時点の表示順（グリッドの並び）で末尾に追加。既に含まれる画像はスキップ | 表示と結果を一致させる |
| ドラッグ＆ドロップのペイロード | 画像IDのJSON文字列に接頭辞 `madobe-image-ids:` を付けたテキスト。独自UTIは作らない | 追加依存・Info.plist変更を避ける。外部アプリのテキストは接頭辞不一致で無視 |
| 複数選択 | 単クリック＝1枚、⌘クリック＝トグル、⇧クリック＝アンカーから範囲。矢印キーは単一選択に戻す | SPEC §9.1「複数選択対応」 |
| 並び替え | `LibrarySortOrder` を `LibraryFilter` と直交させる。コレクションだけ「手動」を持つ | SPEC §9.1「絞り込みと併用できる」 |
| 既定の並び | ライブラリは「ファイル名（自然順）」、コレクションは「手動」 | M2のパス自然順に最も近い。コレクションは手動順が本質 |
| 「最近追加」「最近見た」 | M2の専用順を維持し、この2つでは並び替えメニューを無効化 | M2の挙動を壊さない。SPECの両機能の重複を現実的に処理 |
| ファイル名の自然順 | `image_files.name_sort_key` をv2で追加し、ファイル名だけで自然順キーを作る | `sort_key` はパス全体なので、複数フォルダのコレクションでファイル名順にならない |
| 固定シャッフル | セッション起動時に生成したseedでFisher–Yates。同じリストなら同じ順序を再利用 | SPEC §9.1・§9.4「セッション内では同じ順序」 |
| スライドショーの間隔 | 画像が表示されてから次を表示するまでの時間。デコード待ちは間隔に含めない | 黒画面の待ちを出さない（SPEC §8.3） |
| 末尾動作「次のコレクションへ」 | サイドバー順の次コレクションへ移り、先頭から再生。最後は先頭へ戻る。コレクション以外の一覧ではループとして扱う | 選択不能な状態を作らない |
| 利用不可画像 | 自動送りではスキップ。手動送りではプレースホルダを表示 | オフラインで黒画面や停止を避ける |
| 再生中の先読み | 前方 `max(5, 設定値)`、後方2。停止時は設定値（既定3）に戻す | SPEC §9.4 |
| 設定 | `Settings` シーンを追加。間隔1〜30秒（既定3）、末尾動作（既定ループ）、シャッフル既定（オフ） | SPEC §9.4 |
| バックアップ | v1→v2適用前に `VACUUM INTO`。直近3世代を保持。失敗時は移行しない | PLAN-M2 §4.4 |
| テスト | Swift Testing。既存44件を維持し、DB・順序・選択・スライドショーを追加 | 既存構成に合わせる |

## 3. やらないこと（M3の非目標）

- 生成メタデータのパーサ、FTS検索、モデル／Seed／LoRA絞り込み（M4）
- FSEventsによる自動差分スキャン（M4）
- ビューアのフィルムストリップ、情報オーバーレイの拡張（SPEC §9.2の任意機能。M3では既存のIキーと下部バーまで）
- コレクションの書き出し／読み込み（SPEC §11。v1完成後の拡張）
- スマートコレクション、条件付きコレクション、コレクションのカバー画像
- コレクションの入れ子、フォルダのコレクション化
- 外部アプリからのファイルドロップ、Finderへのドラッグ書き出し
- 画像の削除・移動・リネーム（アプリからは行わない。SPEC §3-1）
- 動画、ZIP/CBZ、画像編集
- スライドショーのBGM、トランジション、Ken Burns効果
- 並べ替えのUndo/Redo（必要になったらM4以降）
- コレクションの複数ウィンドウ同時表示

## 4. M2からの移行方針

### 4.1 ライブラリデータ

M2のDB（v1）にコレクションは存在しない。M3初回起動でv2を適用し、空のコレクションから始める。

| 種別 | 移行 |
| --- | --- |
| `folders` / `images` / `image_files` / `tags` / `image_tags` | 変更なし。v2適用後も件数・内容が同じ |
| `image_files.name_sort_key` | v2で追加し、既存行をファイル名からバックフィル |
| `collections` / `collection_items` | 新規。空で作成 |
| `UserDefaults` の `gridCellWidth` | そのまま引き継ぐ |
| サムネイルディスクキャッシュ（v2レイアウト） | 変更なし。再生成しない |
| `LegacyThumbnailKey` と旧配置の後片付け | M3では触らない。実M1キャッシュの移行率が確認できるまで残す（MEASURE-M2 §7.4） |
| ビューアの現在画像・選択 | M2は永続化していない。M3でも起動時は未選択 |

### 4.2 スキーマとバックアップ

- `Migrations` に `v2` を追加する。v1は凍結し、変更しない
- 既存DB（v1が適用済みでv2未適用）を開いたとき、マイグレーション前に `VACUUM INTO` でバックアップを作る
- バックアップ先：DBと同じディレクトリの `Backups/library-YYYYMMDD-HHmmss-SSS.sqlite`（`MADOBE_DATA_ROOT` 使用時はその配下）
- 直近3世代を残し、それより古いものを削除する
- バックアップに失敗したらマイグレーションを中止し、DBパスとバックアップ先をエラー表示する。DBを自動削除しない
- 新規DB（`grdb_migrations` が空）ではバックアップを作らない
- v2適用後のスキーマバージョンは `grdb_migrations` の `v2` で判定できるようにする

### 4.3 コードの置き換え

| M2 | M3 |
| --- | --- |
| `LibraryFilter`（7ケース） | `.collection(Int64)` を追加 |
| `LibraryDatabase.fetchItems(filter:)` | `fetchItems(filter:sort:)`。コレクションは `collection_items` とJOIN |
| `LibraryDatabase.fetchCount(filter:)` | コレクション件数は `collection_items` のCOUNT。サイドバーは一括取得 |
| `LibraryStore.selectedImageID: Int64?` | `selectedImageIDs: Set<Int64>`、`selectionAnchorID`、`primarySelectedImageID`（Inspector・ビューア用） |
| `LibraryStore.items` | 同じ。`sortOrder` と固定シャッフルを適用した表示順 |
| `SidebarView` | コレクションセクション、作成・名前変更・削除、ドロップ対象、件数 |
| `LibraryGridView` | 複数選択、DnD追加、コレクション内DnD並べ替え、並び替えメニュー |
| `InspectorView` | 主選択の表示。複数選択時は「N枚選択中」と主選択の情報 |
| `ViewerWindow` | スライドショーのキー、タイマー、再生順、先読み5枚 |
| `ViewerState` | スライドショーの再生状態を保持（`SlideshowController` を注入） |
| `AppSettings` | スライドショー既定値、並び替えの保存キー |
| `LibraryService` | コレクションCRUD、追加・移動・削除、一括件数 |
| `Migrations` | `v2` |
| `ScanFileInsert` | `nameSortKey` を追加。走査時にファイル名から作る |
| `Tools/library-benchmark.swift` | `--collections` 系の計測を追加 |
| `project.yml` | 追加依存なし。ベンチに新しい `Database/` ファイルが入ることを確認 |

### 4.4 既存挙動の変更点

- グリッドの単クリックは従来どおり1枚選択。⌘／⇧を押したときだけ複数選択になる
- ライブラリの既定の並びが「パス自然順」から「ファイル名自然順」に変わる。単一フォルダでは実質同じ。全ライブラリではフォルダをまたいでファイル名順になる
- 選択状態はフィルタ変更でクリアする（M2と同じ）
- ビューアの `→`／`←` は、スライドショーの再生順が有効なときはその順に従う。停止時はグリッドの表示順に戻る
- 「最近追加」「最近見た」では並び替えメニューを無効化する（専用順を維持）
- 複数選択の導入で `LibraryStore.selectedImageID` の呼び出し箇所が変わる。既存テストは新しいAPIに合わせて更新する

## 5. データモデルとマイグレーション

### 5.1 v2テーブル

```sql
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

-- コレクション内の順序を一意にする。並べ替えは2相更新で行う。
CREATE UNIQUE INDEX idx_collection_items_position
  ON collection_items(collection_id, position);

-- 画像からコレクションを引く（追加シートの「既に含む」判定など）。
CREATE INDEX idx_collection_items_image
  ON collection_items(image_id);

CREATE INDEX idx_collections_name
  ON collections(name);

-- ファイル名の自然順。既存行はバックフィルする。
ALTER TABLE image_files ADD COLUMN name_sort_key TEXT NOT NULL DEFAULT '';
CREATE INDEX idx_image_files_name_sort
  ON image_files(name_sort_key);
```

`collection_items.added_at` は将来の「追加日時順」用に保持するが、M3の並び替えは `position` を正とする。

### 5.2 値の正規化

- コレクション名：NFC＋前後空白除去。空は拒否
- `collections.created_at` / `collection_items.added_at`：M2と同じ固定幅ISO8601 UTC（ミリ秒3桁）
- `name_sort_key`：`SortKey` をファイル名用に分割し、NFC＋小文字化＋数字12桁ゼロ詰めで作る
- コレクションの並び（サイドバー）：`ORDER BY name COLLATE NOCASE, id`。日本語の自然順が必要になったらM4以降で見直す

### 5.3 positionの不変条件

- `collection_items.position` はコレクション内で `0..<count` の連番
- 追加は末尾（`max(position)+1`、空なら0）
- 削除後は削除位置より後ろを1つ詰める
- 並べ替えは「移動後に位置が変わる範囲」だけを2相で更新する

2相更新の例（範囲 `[lo, hi]` を新しい並びに差し替える）：

1. `UPDATE collection_items SET position = position + :offset WHERE collection_id = :id AND position BETWEEN :lo AND :hi`
2. 新しい順序に沿って、範囲内の各行を `position = lo, lo+1, ...` に更新する

`offset` は `max(position) + count + 1` のように既存値と衝突しない値にする。UNIQUEインデックスがあっても途中で衝突しない。

### 5.4 クエリ

コレクションの一覧取得は `EXISTS` ではなくJOINにする。手動順の `ci.position` をそのままORDER BYに使うため。

```sql
SELECT
  i.id AS image_id, i.sha256, i.width, i.height, i.format,
  i.rating, i.is_favorite, i.added_at, i.last_viewed_at, i.view_count,
  f.id AS file_id, f.path AS file_path, f.folder_id,
  f.size AS file_size, f.mtime AS file_mtime, f.is_missing,
  ci.position AS collection_position
FROM collection_items ci
JOIN images i ON i.id = ci.image_id
LEFT JOIN image_files f ON f.id = (
  SELECT f2.id
  FROM image_files f2
  WHERE f2.image_id = i.id
  ORDER BY f2.is_missing ASC, f2.id ASC
  LIMIT 1
)
WHERE ci.collection_id = ?
ORDER BY ci.position ASC;
```

- 代表ファイルの優先順はM2と同じ（コレクションには「選択中フォルダ」がないため、生きたファイル優先→id順）
- 件数：`SELECT COUNT(*) FROM collection_items WHERE collection_id = ?`
- サイドバーの全コレクション件数：`SELECT collection_id, COUNT(*) FROM collection_items GROUP BY collection_id` の1クエリで取る（N+1にしない）
- 追加シートの「既に含む」判定：`SELECT image_id FROM collection_items WHERE collection_id = ?`
- 画像がどのコレクションに含まれるか：`idx_collection_items_image` を使う

### 5.5 マイグレーションとバックアップの実装

- `LibraryDatabase.init` で、マイグレーション前に `grdb_migrations` を確認する
- `v1` が適用済みで `v2` が未適用、かつDBファイルが存在する場合だけバックアップする
- `VACUUM INTO ?` を `writeWithoutTransaction` で実行する
- バックアップディレクトリを作成し、直近3件以外を削除する
- バックアップ失敗時は `MigrationBackupError` を投げ、`migrate` を呼ばない
- 新規DBでは従来どおり `migrate` だけを行う
- テスト用に `LibraryDatabase(url:backupDirectory:)` を受け取れるようにし、既定は `DatabaseLocation.backupDirectoryURL`

### 5.6 バックフィル

- `v2` の中で `SELECT id, file_name FROM image_files` を読み、`SortKey.make(fromName:)` で `name_sort_key` を更新する
- prepared statement＋1トランザクションで行う。21,622行でも数秒以内を目標にする
- 新規・更新ファイルは `ScanCoordinator` が `nameSortKey` を渡す。`applyScanBatch` のINSERT/UPDATEに列を追加する
- 既存の `sort_key`（パス自然順）は残し、フォルダ内の既定順として使う

## 6. コレクション設計

### 6.1 操作一覧

| 操作 | API（LibraryService / LibraryDatabase） | 備考 |
| --- | --- | --- |
| 一覧 | `fetchCollections()` | `name COLLATE NOCASE, id` 順 |
| 作成 | `createCollection(name:)` | 名前を正規化。空を拒否 |
| 名前変更 | `renameCollection(id:name:)` | 空・重複をUIで拒否 |
| 削除 | `deleteCollection(id:)` | CASCADE。画像は残る |
| 件数 | `fetchCollectionCounts()` | 1クエリで全件 |
| 追加 | `addImages(_ ids: [Int64], toCollection id: Int64)` | 表示順で末尾。重複スキップ。追加件数を返す |
| 並べ替え | `moveImages(inCollection:moving:toIndex:)` | 範囲だけ2相更新 |
| 削除 | `removeImages(_ ids: [Int64], fromCollection id: Int64)` | 位置を詰める |
| 取得 | `fetchItems(filter: .collection(id), sort:)` | 既定は `.manual` |

すべて `pool.write` の1トランザクションで行う。UIには結果（追加件数・スキップ件数）を返す。

### 6.2 追加

- 入力IDは呼び出し側の表示順に並べて渡す。ストア側でも現在の `items` 順に正規化する
- 既に含まれる画像はスキップする（`PRIMARY KEY (collection_id, image_id)` とアプリ側の既存チェックの両方）
- 空のコレクションは `position = 0` から
- 追加後の `position` は `0..<count` の連番を保つ
- 追加に失敗したらトランザクションをロールバックし、UIにエラーを出す

### 6.3 手動並べ替え

- 並べ替えの正は `position`。`added_at` は使わない
- 複数選択のドラッグは、選択画像を1ブロックとして移動する。ブロック内の相対順は表示順を保つ
- ドロップ位置は「対象セルの直前」に挿入する。グリッドの余白へのドロップは末尾
- 移動後に位置が変わらない場合はDBを書かない
- 並べ替え中はスクロール位置と選択を維持する。DB更新後に `items` を1回だけ再読込する
- 失敗時は元の順序に戻し、エラーを出す
- DnDが使えない環境向けに、コンテキストメニューの「前へ移動」「後ろへ移動」を用意する（1枚または選択ブロック単位）

### 6.4 削除

- コレクションからの画像削除は `collection_items` の行だけを消す。画像・★・タグ・お気に入りは残す
- 削除後、削除位置より後ろの `position` を詰める
- コレクション自体の削除は確認ダイアログを出す。「画像は削除されません」と明記する
- 画像の実体がmissing/オフラインでもコレクションには残せる。表示は既存のプレースホルダに従う

### 6.5 選択と複数選択

`LibraryStore` の選択モデル：

```swift
private(set) var selectedImageIDs: Set<Int64> = []
private(set) var selectionAnchorID: Int64?
var primarySelectedImageID: Int64?   // Inspector・ビューアが使う
```

- 単クリック：`selectedImageIDs = [id]`、アンカーを更新
- ⌘クリック：トグル。アンカーはトグルした画像に更新
- ⇧クリック：アンカーから現在の `items` 順で範囲選択。アンカーは維持
- 矢印キー：単一選択に戻して移動（M2の挙動を維持）
- フィルタ・並び替え・コレクション変更：選択をクリア
- 選択が一覧から消えたら、残っているIDだけを保持し、主選択を先頭に移す
- `primarySelectedImageID` は「最後にクリックした画像」または「アンカー」。Inspectorとビューアはこれを使う
- 複数選択時、Inspectorは「N枚選択中」と主選択の情報を出す
- ビューアを開くのは主選択の画像。複数選択をそのままビューアの対象にはしない

修飾キーの判定は、SwiftUIのタップハンドラ内で `NSApp.currentEvent?.modifierFlags` を読む。判定ロジックは `SelectionModel` として純粋関数に切り出し、テストする。

### 6.6 ドラッグ＆ドロップ

- ペイロード：`madobe-image-ids:[1,2,3]` のUTF-8文字列（JSON配列）
- ドラッグ開始時：
  - ドラッグしたセルが選択済みなら、選択全体を運ぶ
  - 未選択なら、その1枚を選択してから運ぶ
  - 順序は現在の `items` の表示順
- ドロップ先：
  - サイドバーのコレクション行：末尾に追加
  - コレクション表示中のグリッドセル：その位置に挿入（並べ替え）
  - コレクション表示中の余白：末尾に追加
  - ライブラリ表示中のグリッド：何もしない（並べ替えの対象外）
- 同じコレクション内のドラッグは「移動」、別コレクション／ライブラリからのドラッグは「追加」として扱う
- ドラッグ中はドロップ位置に挿入ラインを表示する
- 不正なペイロード（接頭辞なし、JSON不正、存在しないID）は無視し、エラーにしない
- 外部ファイルのドロップは受け付けない

`DropDelegate` を使い、`DropInfo.location` から挿入インデックスを計算する。`LazyVGrid` のセル単位で `dropEntered` を拾い、余白側はグリッド全体の `onDrop` で末尾扱いにする。

### 6.7 UI

- サイドバーに「コレクション」セクションを追加
  - 行：名前、件数、ドロップ時のハイライト
  - セクションヘッダーの＋で新規作成
  - コンテキストメニュー：名前変更、削除
- 新規作成／名前変更はシートまたはインライン編集。空名・重複名は保存できない
- コレクション選択時のグリッドは手動順。ツールバーに並び替えメニューを出す
- `C` キー（グリッド／ビューア）で「コレクションへ追加」シート
  - コレクション一覧、既に含む画像の表示、新規コレクション作成
  - 複数選択時は「N枚を追加」
- コレクション表示中の `Delete` は、選択画像をコレクションから外す（画像は残る）
- 空のコレクションは「このコレクションは空です。グリッドからドラッグして追加してください。」

## 7. 並び替えと固定シャッフル

### 7.1 LibrarySortOrder

```swift
enum LibrarySortOrder: String, CaseIterable, Sendable {
    case manual          // コレクションのみ
    case fileName
    case addedAt
    case fileDate
    case rating
    case random
}
```

- `manual` は `.collection` 以外では `.fileName` にフォールバックする
- `.recentlyAdded` / `.recentlyViewed` フィルタでは並び替えメニューを無効化し、M2の専用順を使う
- コレクションの既定は `.manual`
- ライブラリの既定は `.fileName`
- 並び替えはフィルタと直交する。`.favorites`＋`.rating`、`.folder`＋`.fileDate` などが可能

### 7.2 SQL

| 並び | ORDER BY |
| --- | --- |
| manual | `ci.position ASC` |
| fileName | `COALESCE(f.name_sort_key, '') ASC, i.id ASC` |
| addedAt | `i.added_at DESC, i.id DESC` |
| fileDate | `COALESCE(f.mtime, 0) DESC, COALESCE(f.name_sort_key, '') ASC, i.id ASC` |
| rating | `i.rating DESC, COALESCE(f.name_sort_key, '') ASC, i.id ASC` |
| random | fileName で取得し、Swift側で固定シャッフル |

- `.recentlyAdded` は `i.added_at DESC, i.id DESC`
- `.recentlyViewed` は `i.last_viewed_at DESC, i.id DESC`
- `fileDate` は代表ファイルの `mtime`。missingしかない画像は0として末尾
- 同値のタイブレークを必ず入れる（順序を安定させる）
- `name_sort_key` が空の行は先頭に来る。v2バックフィルと新規走査で空にならないようにする

### 7.3 固定シャッフル

- `SessionShuffle` を追加する。seedはアプリ起動時に `UInt64.random(in:)` で1つ作る
- SplitMix64で乱数列を作り、Fisher–Yatesでインデックスを並べ替える
- キャッシュキーは「フィルタ＋現在の画像ID集合」。同じキーなら同じ順序を返す
- セッション中に一覧へ戻ってきても同じ順序。アプリを再起動すると新しい順序
- スキャンや評価変更でID集合が変わったら、同じseedで再計算する。順序が変わりうることは許容し、テストで「全件を一度ずつ」を確認する
- スライドショーのシャッフルも同じ `SessionShuffle` を使う。並びが `.random` のときは二重シャッフルを避け、その順序を再生順として使う

### 7.4 保存

- ライブラリの並び：`UserDefaults` の `librarySortOrder`
- コレクションごとの並び：`UserDefaults` の `collectionSortOrders`（キーはコレクションIDの文字列）
- 既定値：ライブラリ `.fileName`、コレクション `.manual`
- 不正な保存値は既定にフォールバックする
- スライドショーの設定は §8.8

## 8. スライドショー設計

### 8.1 状態

`SlideshowController`（`@MainActor @Observable`）を `Slideshow/` に置く。

```swift
@MainActor @Observable
final class SlideshowController {
    private(set) var isPlaying = false
    private(set) var isPaused = false
    private(set) var sequence: [Int64] = []   // 再生順。停止中は空
    private(set) var currentIndex = 0

    var interval: Duration
    var endBehavior: SlideshowEndBehavior
    var isShuffled: Bool
}
```

- `sequence` は再生開始時に確定し、再生中は不変
- `library.items` の並びが変わっても、ID集合が同じなら `sequence` は維持する（「最近見た」の並び替えで再生順が崩れない）
- フィルタ・並び替えの変更、画像集合の変化、ビューアを閉じる、で停止して `sequence` を空にする
- 次のコレクションへの遷移中は内部フラグを立て、フィルタ変更による自己停止を避ける

### 8.2 再生順

1. 現在の `library.items` を基本順とする
2. `isShuffled` がオンで、並びが `.random` でなければ `SessionShuffle` で並べ替える
3. 並びが `.random` なら、その順序をそのまま使う
4. 現在画像が含まれるなら、その位置から開始。含まれないなら先頭から
5. コレクションの手動順は `library.items` がすでに `position` 順なので、そのまま使う

ビューアの `→`／`←`、先読み、現在位置表示は、再生中は `sequence` を基準にする。停止すると `library.items` に戻る。

### 8.3 タイマー

- 表示完了（`ViewerWindow` が画像をセットしたタイミング）から `interval` を数える
- デコードや読み込みが長引いても、黒画面を挟まず、表示されてから次を表示する
- `interval` は1〜30秒。設定変更は次回の表示から反映する
- 手動送り（`→`／`←`／`J`／`K`）はタイマーを数え直す
- 一時停止はタイマーを止め、再開は新しい間隔で数え直す
- 画像の読み込みに失敗したら、`noteDisplayFailed(imageID:)` で次の再生可能画像へ進む（無限ループしないよう全体を1周したら停止）
- タイマーは `ContinuousClock` を使い、`Task.sleep` の連鎖でドリフトを貯めない。テストではシーケンサを直接進める

### 8.4 末尾動作

| 動作 | 内容 |
| --- | --- |
| ループ（既定） | 末尾の次は先頭。シャッフル中は同じ順序を先頭から繰り返す |
| 停止 | 末尾で止まり、`isPlaying = false`。最後の画像を表示したまま |
| 次のコレクションへ | サイドバー順の次コレクションへ移り、先頭から再生。最後のコレクションなら先頭へ戻る |

- 「次のコレクションへ」はコレクション再生時だけ有効。それ以外の一覧ではループとして扱う
- 次コレクションに再生可能画像がなければ、さらに次へ進む。全コレクションで再生可能画像がなければ停止してメッセージを出す
- 遷移は「タイマー停止 → フィルタ切替 → items確定 → 先頭の再生可能画像を表示 → タイマー開始」の順で行う
- 遷移中にビューアが閉じられたら、遷移をキャンセルして停止する

### 8.5 手動操作

| キー | 動作 |
| --- | --- |
| `Space` | 開始／一時停止。停止中は現在画像から開始 |
| `→` / `J` | 次の画像。再生中はタイマーを数え直す |
| `←` / `K` | 前の画像。再生中はタイマーを数え直す |
| `Esc` | 一時停止してからビューアを閉じる（既存の閉じる動作） |
| `⌃⌘F` | フルスクリーン。再生は継続 |

- 一時停止中の手動送りはタイマーを再開しない
- 再生中の手動送りは、移動先の表示完了から新しい間隔を数える
- ビューアの `onDisappear` で `stop()` する
- タグ入力シートなどテキスト入力中は、`Space` をスライドショーに使わない（既存の `KeyEventView` はビューアウィンドウだけを拾う）

### 8.6 先読み

- 再生中：前方 `max(5, AppSettings.prefetchForwardCount)`、後方 `AppSettings.prefetchBackwardCount`
- 停止中：M2と同じ前方3・後方2
- 先読み順は `sequence` に従う。シャッフル中も再生順の先を読む
- 先読みは表示中画像のデコードより低優先度（既存 `ImageCache.prefetch` の `.utility` を維持）
- 先読みが間に合わない場合でも、前の画像を残したまま次を読み、黒画面を出さない

### 8.7 利用不可画像

- 自動送りでは `library.isSourceAvailable(item)` が false の画像をスキップする
- 手動送りではスキップせず、既存のプレースホルダ（実体なし／オフライン）を表示する
- 現在画像が利用不可になった場合、再生中なら次の再生可能画像へ進む。停止中ならそのまま表示する
- コレクション内の全画像が利用不可なら、再生を停止し「再生できる画像がありません」と表示する

### 8.8 設定

`Settings` シーン（⌘,）に「スライドショー」タブを追加する。

| 設定 | 既定 | 範囲 |
| --- | --- | --- |
| 間隔 | 3秒 | 1〜30秒 |
| 末尾動作 | ループ | ループ／停止／次のコレクションへ |
| シャッフル | オフ | オン／オフ |

- `UserDefaults` キー：`slideshowIntervalSeconds`、`slideshowEndBehavior`、`slideshowShuffle`
- 読み込み時に範囲外・不明値をクランプ／既定へフォールバック
- ビューアのツールバーからも間隔・シャッフル・末尾動作を一時変更できる。設定は既定値として使う
- ビューア上部に再生／一時停止ボタンと現在の状態を表示する（フルスクリーン中は非表示）

### 8.9 ビューア統合

- `MadobeApp` で `SlideshowController` を生成し、`ViewerWindow` に環境注入する
- `ViewerWindow` の `currentIndex` / `currentItem` / `step` / `prefetch` は、再生中なら `slideshow.sequence` を基準にする
- 画像表示後に `slideshow.noteDisplayed(imageID:)` を呼ぶ
- 読み込み失敗時に `slideshow.noteDisplayFailed(imageID:)` を呼ぶ
- フィルタ・並び替えの変更を監視し、再生中なら停止する（次コレクション遷移中は除く）
- 既存の `viewer.navigation` signpost は継続し、スライドショーの自動送りも同じ計測に載せる

## 9. モジュール構成

```
Database/     Migrations v2、CollectionQueries、CollectionOperations、
              LibrarySortOrder、SortKey（ファイル名用）、DatabaseBackup
Library/      LibraryFilter（.collection）、LibraryStore（選択・並び・シャッフル）、
              LibraryService（コレクションAPI）、SelectionModel、DragPayload
Slideshow/    SlideshowController、SlideshowEngine（純粋な順序・末尾動作）、
              SlideshowSettings、SessionShuffle
Settings/     SettingsView、AppSettings（スライドショー・並びのキー）
Views/        SidebarView（コレクション）、CollectionPickerView、CollectionDropDelegate、
              SortMenu、LibraryGridView（複数選択・DnD）、InspectorView、ViewerWindow
Tests/        マイグレーション、コレクション、順序、選択、DnD、並び替え、スライドショー
Tools/        library-benchmark（コレクション計測）
```

依存はM2と同じ `Views → Library → Database`、`Views → Thumbnail/ImageCache`。`Slideshow/` は `Library` と `Views` のどちらにも依存しすぎないよう、再生順の計算（`SlideshowEngine`）とタイマー（`SlideshowController`）を分ける。`Database/` と `SlideshowEngine` はSwiftUIに依存させない。

## 10. 段階分け

各段階は「動くものが残る」単位。前段の完了条件を満たしてから次へ進む。各段階の終わりに `xcodegen generate` → `xcodebuild build` → `xcodebuild test` を通し、コミットする。

### M3-1：DB v2・コレクション基盤・バックアップ

成果物：

- `Migrations` v2（`collections`、`collection_items`、インデックス、`name_sort_key`）
- `DatabaseBackup`：v1→v2前の `VACUUM INTO`、直近3世代の保持
- `CollectionQueries` / `CollectionOperations`：CRUD、追加、移動、削除、一括件数
- `LibrarySortOrder` と `fetchItems(filter:sort:)` の骨格
- `SortKey.make(fromName:)` と `ScanFileInsert.nameSortKey`、走査時の設定
- `LibraryService` のコレクションAPI
- `MadobeBench --collections` の計測モード
- マイグレーション・クエリの単体テスト

完了条件：

- `xcodegen generate` と `xcodebuild build` が通る
- 新規DBにv2が適用され、`collections` / `collection_items` / `name_sort_key` が存在する
- v1のDBを開くと、バックアップが作成されてからv2が適用される
- 21,622枚のv1 DBで、画像・ファイル・タグ・評価の件数が移行前後で一致する
- `name_sort_key` が全行埋まり、`img2` < `img10` になる
- コレクションの作成・名前変更・削除・追加・移動・削除がDBテストで通る
- `position` のUNIQUE制約と、移動後の連番 `0..<count` を確認する
- `MadobeBench --collections` で1,000件のクエリと移動の時間が出る

テスト：

- v1→v2のバックアップ作成、バックアップ失敗時の移行中止
- v2の再適用が冪等
- `collections` 削除で `collection_items` がCASCADEされ、`images` は残る
- 同じ画像の重複追加が1行になる
- 空コレクション、1件、複数件の追加順
- 先頭・末尾・中間への移動、複数ブロック移動、同一位置への移動
- 削除後の位置詰め
- `position` のUNIQUE違反が起きない
- 一括件数が個別COUNTと一致する
- `name_sort_key` の自然順（`img2` < `img10`、大文字小文字、NFC/NFD）

### M3-2：コレクションUI（作成・表示・追加）

成果物：

- サイドバーのコレクションセクション（一覧、件数、新規作成、名前変更、削除）
- `LibraryFilter.collection` の選択と、手動順でのグリッド表示
- `CollectionPickerView`：`C` キーで開く追加シート（単一選択）
- コレクションの空状態、削除確認
- `LibraryStore` のコレクション状態と件数更新
- 単体テスト（ストアのCRUD・件数）

完了条件：

- コレクションを作成するとサイドバーに出て、選択すると空のグリッドになる
- 選択中の画像を `C` から追加でき、追加順に表示される
- 同じ画像を再度追加しても増えない
- 名前変更・削除が再起動後も反映される（削除は画像を消さない）
- コレクションの件数がサイドバーと一致する
- 既存のライブラリ表示・フォルダ・タグ・★の動作が変わらない
- 1,000件のコレクションを開いて、グリッドがM2同等に表示される

テスト：

- ストアでの作成・名前変更・削除・追加・件数
- コレクション選択で `items` が `position` 順になる
- 追加シートの「既に含む」判定
- 空名・重複名の拒否
- コレクション削除後も画像と評価が残る

### M3-3：複数選択・DnD追加・手動並べ替え

成果物：

- `SelectionModel`：単クリック、⌘トグル、⇧範囲、矢印キー
- `DragPayload` のエンコード／デコード
- グリッドからサイドバーのコレクションへのDnD追加
- コレクション内グリッドのDnD並べ替え（挿入ライン付き）
- コンテキストメニューの「前へ移動」「後ろへ移動」「コレクションから削除」
- 複数選択時のInspector表示
- 単体テスト（選択、ペイロード、移動アルゴリズム）

完了条件：

- 単クリックで1枚、⌘クリックで複数、⇧クリックで範囲選択できる
- 矢印キーは単一選択に戻り、M2と同じ移動・自動スクロールをする
- 選択した複数枚をコレクションへドラッグすると、表示順で末尾に追加される
- コレクション内でドラッグすると順序が変わり、再起動後も残る
- 先頭・末尾・中間・複数ブロックの移動が正しい
- 同一コレクション内の移動と、別コレクションからの追加を区別できる
- ドロップ位置の挿入ラインが表示される
- 不正なドラッグを落としてもクラッシュしない
- DnDが使えない場合でもコンテキストメニューで並べ替えできる
- 1,000件のコレクションで並べ替えが体感で待たされない

テスト：

- 選択モデルの全組み合わせ（未選択、端、⌘、⇧、範囲の逆方向）
- ペイロードの往復、接頭辞なし、壊れたJSON、存在しないID
- 追加の重複スキップと表示順
- 移動の境界（先頭、末尾、同じ位置、全選択、1件、複数ブロック）
- 移動後の `position` が `0..<count`
- 削除後の位置詰め
- 再起動後の順序保持（DBテスト）

### M3-4：並び替えと固定シャッフル

成果物：

- `LibrarySortOrder` のUI（ツールバーのメニュー、コレクションは「手動」を含む）
- `fetchItems(filter:sort:)` の全ソート実装
- `SessionShuffle` とキャッシュ
- 並びの `UserDefaults` 保存（ライブラリ全体・コレクション別）
- 「最近追加」「最近見た」の専用順維持
- 単体テスト（各ソート、シャッフル）

完了条件：

- ファイル名（`img2` < `img10`）、追加日時、ファイル日時、★で並べ替えられる
- コレクションでは「手動」が既定で、他の並びにも切り替えられる
- 絞り込みと並び替えを併用できる
- ランダムはセッション内で同じ順序を返し、全件を一度ずつ含む
- 再起動でライブラリの並びが復元される。コレクションは保存された並び（未保存なら手動）が復元される
- 21,622枚での並び替えクエリがM2の目標（p95 150ms）を超えない
- 既存の「最近追加」「最近見た」の順序が変わらない

テスト：

- 各ソートのORDER BY（同値のタイブレーク含む）
- `fileDate` が代表ファイルのmtimeを使う
- `name_sort_key` の自然順
- ランダムの決定性（同じseed・同じID集合で同じ順）、全件性、異なるseedで高確率に異なる
- `manual` がコレクション以外で `.fileName` にフォールバックする
- 保存値の不正時のフォールバック

### M3-5：スライドショーと設定

成果物：

- `SlideshowEngine`（純粋な順序・末尾動作）
- `SlideshowController`（タイマー、開始／停止／一時停止、手動送り、次コレクション）
- `ViewerWindow` 統合（`Space`、再生順、先読み5、表示完了通知、失敗時スキップ）
- `Settings` シーンのスライドショー設定
- ビューアの再生／一時停止、間隔、シャッフル、末尾動作のUI
- 単体テスト（エンジン、設定、シャッフル）

完了条件：

- `Space` で現在画像からスライドショーが始まり、もう一度で一時停止する
- 3秒間隔で進み、手動送りでタイマーが数え直される
- ループ／停止／次のコレクションへが期待どおり動く
- シャッフルがセッション内で固定され、再入場しても同じ順序になる
- コレクションの手動順で再生される
- 再生中は前方5枚を先読みし、切り替えで黒画面が出ない
- フルスクリーン中も再生が続く。終了でビューアを閉じると停止する
- オフライン／missing画像を自動送りでスキップし、手動送りではプレースホルダを出す
- 設定が再起動後も残り、範囲外の値がクランプされる
- 再生中にフィルタ・並び替えを変えると停止する
- 次コレクション遷移でフィルタ切替の競合が起きない

テスト：

- 末尾動作の全パターン（ループ、停止、次コレクション、最後のコレクション）
- 1件だけのリスト、全件利用不可、途中に利用不可が混在
- 手動送りでタイマーがリセットされる（フェイククロック）
- 間隔のクランプ（0、1、30、31）
- シャッフルの決定性と全件性
- 設定の保存・読み込み・不正値
- 次コレクションの選択順とラップ

### M3-6：受け入れ計測・仕上げ

成果物：

- `docs/MEASURE-M3.md`：M2比較、コレクションのクエリ／追加／並べ替え、ビューア、スライドショー、メモリ、オフライン、マイグレーション／バックアップ
- M2の主要数値の再計測（フィルタ、ビューアp95、10,000枚グリッド、RSS）
- GUIでの通し確認（作成→DnD→並べ替え→通し見→スライドショー→再起動）
- `docs/PLAN-M3.md` の進捗更新
- 不要になったコード・コメントの整理。`LegacyThumbnailKey` は実M1キャッシュ確認まで残す

完了条件：

- §12.1の目標を計測し、結果と未確認項目を記録
- 失敗項目は原因と対応を記録し、M3受け入れ可否を人が判断
- M3の非目標（FTS、FSEvents、動画等）が入っていない
- docsに個人パス・共有名を書いていない
- 既存44件＋M3追加テストがすべて通る
- 21,622枚のv1 DBからv2へ移行し、バックアップから復元できることを確認

## 11. 実装順序と依存

```
M3-1 DB v2・コレクション基盤・バックアップ
  └→ M3-2 コレクションUI（作成・表示・追加）
       └→ M3-3 複数選択・DnD・手動並べ替え
            └→ M3-4 並び替え・固定シャッフル
                 └→ M3-5 スライドショー・設定
                      └→ M3-6 受け入れ計測・仕上げ
```

順序の理由：

1. **DBと順序の不変条件を先に固める**。UIから先に作ると、並べ替えの整合性とマイグレーションを後から直すことになる
2. **バックアップをv2適用前に実装する**。既存DBを持つユーザー（開発者本人）のデータを守る
3. **コレクションUIの後にDnD**。ドロップ先とコレクション一覧ができてから、複数選択と並べ替えを載せる
4. **並び替えをスライドショーの前**。スライドショーは表示順と固定シャッフルを再利用するため
5. **スライドショーはビューアの順序が安定してから**。再生順・先読み・次コレクションの競合を一度に増やさない
6. **計測は最後に通し**。ただし各段階でクエリと移動の数値を取り、悪化を早く見つける

## 12. 受け入れ計測

### 12.1 目標値

| 項目 | 目標 | 備考 |
| --- | --- | --- |
| コレクション一覧クエリ 1,000件 | p95 50ms | JOIN＋代表ファイル選択 |
| コレクション一覧クエリ 10,000件 | p95 150ms | M2のフィルタ目標と同じ上限 |
| サイドバー件数（20コレクション、21,622枚DB） | 一括取得 p95 100ms、UI反映300ms | N+1にしない |
| 100枚のDnD追加 | 200ms以内 | 1トランザクション |
| 1,000件コレクションの1件移動 | p95 50ms | 2相更新 |
| 10,000件コレクションの1件移動 | p95 150ms | 超える場合は疎なpositionを検討 |
| コレクション内ビューア送り | p95 50ms | 先読み済み（SPEC §8.3） |
| スライドショー3秒×20回 | 表示間隔の誤差 p95 100ms以内 | 表示完了基準 |
| スライドショー1秒×30回 | 累積ずれ200ms以内、黒画面なし | 最短間隔のストレス |
| 次コレクション遷移 | 1間隔以内に次コレクション先頭、黒画面なし | フィルタ切替込み |
| 再生中の画像メモリキャッシュ | 512MB上限内 | 先読み5枚でも超過しない |
| 固定シャッフル | 同一セッション・同一リストで同一順、全件一度ずつ | 決定性テスト |
| v1→v2マイグレーション（21,622枚） | 1秒以内（バックアップ除く） | バックフィル込み |
| バックアップ作成 | 成功し、復元できる | 失敗時は移行しない |
| M2回帰：21,622枚の絞り込み | p95 150ms以内 | M2の64.8msを悪化させない |
| M2回帰：ビューア送り | p95 50ms以内 | M2の7.2ms（ローカル） |
| M2回帰：10,000枚グリッド | 体感で引っ掛かりなし | Hitch Timeも記録 |
| オフライン | コレクション表示・再生でクラッシュしない | 自動送りはスキップ |

数値は3回の中央値を基本とする。1回しか取れない項目はその旨を記録する。

### 12.2 手順

1. テスト用のデータルートとキャッシュルートを分離し、クリーンな状態から始める
2. M2ブランチのビルドで21,622枚のv1 DBを作る（または既存のM2 DBをコピーする）
3. M3ビルドでそのDBを開き、バックアップが作られ、v2が適用されること、件数が変わらないことを確認する
4. `MadobeBench --collections` で1,000件・10,000件のコレクションを作り、クエリ・件数・移動を計測する
5. GUIでコレクションを1つ作り、10枚をDnDで追加し、並べ替え、再起動して順序を確認する
6. 複数選択（⌘／⇧）で20枚を追加し、重複がスキップされることを確認する
7. コレクションを開いて `→` を50回入力し、`viewer.navigation` のp50/p95/maxを出す
8. スライドショーを3秒で20回、1秒で30回再生し、`slideshow.display` の間隔を集計する
9. ループ／停止／次のコレクションへを順に確認する。シャッフルの再入場も確認する
10. フルスクリーンで再生し、オーバーレイが消えても継続することを確認する
11. 登録フォルダを一時的に動かしてオフライン状態にし、コレクション表示とスライドショーのスキップを確認する
12. InstrumentsのAllocations／VM Trackerで、再生中のメモリを確認する
13. バックアップファイルを別の場所にコピーし、アプリで開いて復元できることを確認する
14. M2の回帰（21,622枚の絞り込み、ビューアp95、10,000枚グリッド）を再計測する

### 12.3 受け入れテスト表

| # | 操作 | 期待 |
| --- | --- | --- |
| 1 | コレクションを新規作成 | サイドバーに出て、空のグリッドが開く |
| 2 | コレクション名を変更 | 再起動後も名前が残る |
| 3 | コレクションを削除 | 確認後、コレクションだけ消える。画像・評価は残る |
| 4 | グリッドから1枚をコレクションへDnD | 末尾に追加される |
| 5 | 10枚を複数選択してDnD／`C` | 表示順で追加され、重複は増えない |
| 6 | コレクション内で1枚をドラッグ | 挿入位置に移動し、再起動後も同じ順 |
| 7 | 複数枚をブロックで移動 | ブロック内の相対順が保たれる |
| 8 | コンテキストメニューで前へ／後ろへ | DnDなしでも並べ替えられる |
| 9 | コレクションから画像を削除 | コレクションから消える。画像・評価は残る |
| 10 | コレクションを開く | 手動順でグリッドが並ぶ |
| 11 | ファイル名で並び替え | `img2` が `img10` より前。★等と併用できる |
| 12 | ランダムで並び替え | セッション内で同じ順。全件が一度ずつ出る |
| 13 | ビューアで `→` | コレクションの手動順で進む |
| 14 | `Space` でスライドショー開始 | 現在画像から3秒間隔で進む |
| 15 | 間隔を1秒／30秒に変更 | 次回表示から反映される |
| 16 | 末尾動作＝ループ | 末尾の次が先頭 |
| 17 | 末尾動作＝停止 | 末尾で止まり、再生状態がオフ |
| 18 | 末尾動作＝次のコレクションへ | 次のコレクションの先頭から再生。最後は先頭へ |
| 19 | スライドショー中に `→` | 手動送りし、タイマーが数え直される |
| 20 | スライドショー中に `Space` | 一時停止し、再開で新しい間隔から |
| 21 | フルスクリーンで再生 | オーバーレイが消えても再生継続 |
| 22 | オフライン画像を含むコレクション | 自動送りはスキップ。手動送りはプレースホルダ。クラッシュしない |
| 23 | 再生中にビューアを閉じる | 再生が止まる |
| 24 | 再生中にフィルタ／並び替えを変更 | 再生が止まる |
| 25 | 再起動 | コレクション・順序・設定が残る |
| 26 | v1 DBを開く | バックアップ作成後にv2適用。件数が変わらない |
| 27 | 1,000件／10,000件のコレクション | クエリ・移動が目標内。スクロールが引っ掛からない |
| 28 | 21,622枚の回帰計測 | M2の目標を悪化させない |

### 12.4 実行コマンド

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

MADOBE_DATA_ROOT=/tmp/madobe-m3-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m3-cache \
  .build/Build/Products/Release/MadobeBench \
  --collections 1 --collection-size 1000 /path/to/folder

MADOBE_DATA_ROOT=/tmp/madobe-m3-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m3-cache \
  .build/Build/Products/Release/MadobeBench \
  --collections 1 --collection-size 10000 --filters /path/to/folder
```

性能ログ：

```sh
MADOBE_PERF=1 <Madobe.app>/Contents/MacOS/Madobe
log stream --style compact \
  --predicate 'subsystem == "net.wizard-limit.madobe" AND category == "performance"' \
  --level info | tee /tmp/madobe-m3-perf.log
```

### 12.5 signpost

| signpost | 意味 |
| --- | --- |
| `collection.query` | コレクション一覧の取得 |
| `collection.counts` | サイドバー件数の一括取得 |
| `collection.add` | コレクションへの追加 |
| `collection.reorder` | 手動並べ替え |
| `collection.remove` | コレクションからの削除 |
| `slideshow.tick` | タイマーによる次画像への遷移 |
| `slideshow.display` | 画像が表示されるまでの時間 |
| `slideshow.transition` | 次のコレクションへの切り替え |

既存の `library.open`、`library.query`、`viewer.navigation`、`thumbnail.load`、`image.downsample`、`image.fullDecode` は継続する。

## 13. リスクと対応

| リスク | 影響 | 対応 |
| --- | --- | --- |
| `position` のUNIQUE制約と2相更新が複雑 | 並べ替えの不整合・失敗 | 移動範囲だけを2相更新するヘルパーを1箇所に集約。境界テストを厚くする。10,000件でp95が目標を超えたら疎なposition＋定期圧縮へ切り替える |
| 並べ替えの全件更新で遅い | ドラッグ操作が固まる | 変更範囲だけ更新。1,000件・10,000件で計測し、必要なら `position` を1024間隔にする |
| SwiftUIのDnDがLazyVGridで不安定 | 追加・並べ替えができない | `DropDelegate` と挿入ラインを実装。DnDが使えない場合のコンテキストメニューを必ず用意する。実機のトラックパッドで確認する |
| ⌘／⇧クリックの判定がSwiftUIで取りにくい | 複数選択が誤動作 | タップ時に `NSApp.currentEvent?.modifierFlags` を読む。選択ロジックを純粋関数にしてテスト。ダメならNSViewRepresentableのクリック処理へ切り替える |
| 単クリックとダブルクリックの競合 | 選択とビューア開くが誤発火 | 既存の `onTapGesture(count: 2)` と単クリックの組み合わせを維持し、GUIで確認する |
| `name_sort_key` のバックフィルが遅い | 移行が長引く | 1トランザクション＋prepared statement。21,622行で計測。数秒を超えるならバックグラウンド移行ではなく、起動時に遅延計算する方式へ変更する |
| ファイル名順の解釈が変わる | 既存ユーザーの並びが変わる | 既定をファイル名自然順にし、`sort_key`（パス順）は残す。M3-6で体感を確認 |
| 固定シャッフルが一覧変化で崩れる | 「同じ順序」が守られない | セッションseed＋ID集合をキーにキャッシュ。集合が変わったら同じseedで再計算する。完全な不変性は要求しない |
| スライドショーのタイマーとデコードが競合 | 黒画面・二重送り | 表示完了後にタイマー開始。世代番号で古いタイマーを無効化。失敗時はスキップ |
| 次コレクション遷移とフィルタ変更が競合 | 意図しない一覧に切り替わる | 遷移中フラグとキャンセル。フィルタ切替は `await` でitems確定後に再生開始 |
| 再生中の `recordView` がitemsを並べ替える | 再生順が崩れる | `sequence` はID基準で不変にし、itemsの並び変更では再構築しない。ID集合の変化だけ停止条件にする |
| コレクション件数のN+1 | サイドバーが遅い | `GROUP BY` の1クエリ。20コレクションで計測 |
| 大量のコレクション・大量の画像 | サイドバーやクエリが遅い | 件数は一括、一覧はインデックス。必要ならサイドバーの件数更新をデバウンス |
| バックアップ作成の失敗（ディスク不足等） | 移行できない | 移行を中止し、DBパスとバックアップ先を表示。DBは自動削除しない。古いバックアップを削除して再試行できるようにする |
| `VACUUM INTO` とWALの同時利用 | バックアップが壊れる | マイグレーション前の単一接続で実行。テストで `PRAGMA integrity_check` を確認 |
| オフライン画像でスライドショーが止まる | 再生が止まって見える | 自動送りはスキップ。全件不可ならメッセージを出して停止 |
| `Space` がシステムやボタンに取られる | 再生できない | `KeyEventView` でビューアウィンドウのキーだけを消費。テキスト入力中は無効 |
| 設定値の破損 | 起動時に落ちる | 読み込み時にクランプ／既定へフォールバック |
| 複数選択の導入で既存テストが壊れる | 回帰 | `selectedImageID` の互換アクセサを用意し、既存テストを新しいAPIへ更新。M3-2の時点で全テストを通す |
| `LegacyThumbnailKey` の削除を急ぐ | 実M1キャッシュの喪失 | M3では削除しない。実キャッシュの移行率が確認できるまで残す（MEASURE-M2 §7.4） |

## 14. 前提・確認事項

実装前に決め切れないものは、実装中に数値を取って判断する。

- 1,000件・10,000件の目標は、実測後にハードウェアに合わせて見直す。M2の数値を悪化させないことを優先する
- コレクション名の重複をUIで拒否するかは、実装時に使い勝手を確認して決める。DB制約は置かない
- 「次のコレクションへ」の順序はサイドバー順（`name COLLATE NOCASE, id`）とする。日本語の自然順が必要ならM4以降で見直す
- スライドショーの間隔は「表示完了から次を表示するまで」とする。デコードが間に合わない場合の遅延は許容し、黒画面を優先して避ける
- 固定シャッフルは「同じセッション・同じID集合」で同一順を保証する。スキャンで集合が変わった場合は再計算する
- 10,000件の並べ替えがp95 150msを超える場合、`position` を疎な値（1024間隔）にして、ギャップが尽きたときだけ圧縮する方式へ切り替える。その場合もDB上の並びは `position` 昇順で、UIの意味は変えない
- DnDのペイロードはテキストのJSON。外部アプリとの連携が必要になったら、M4以降でUTIを定義する
- `name_sort_key` のバックフィルが移行時間を支配する場合、v2では列追加だけ行い、起動後にバックグラウンドで埋める方式へ変更する。ただしその間のファイル名順は空キーとして扱う
- 既存のM2 DBは開発用。リリースビルドでもバックアップを取るが、DBを自動削除しない

## 15. 進捗

2026-11-04：M3-1完了。v2マイグレーション（`collections`・`collection_items`・`name_sort_key`）、v1→v2前の `VACUUM INTO` バックアップ（直近3世代）、コレクションCRUD・追加・並べ替え・削除・一括件数、`LibrarySortOrder` と `fetchItems(filter:sort:)` を追加。単体テスト59件。`MadobeBench --seed-images` と `--collections` を追加し、1,000件でクエリ4.4ms／移動2.4ms、10,000件でクエリ21.4ms／移動21.4ms（ファイル実体なしの合成画像、Release）を確認。

2026-11-04：M3-2完了。サイドバーのコレクション一覧（件数・新規作成・名前変更・削除）、コレクション選択時の手動順表示、グリッド／ビューアの `C` キーとコンテキストメニューによる追加シート、追加後の件数・一覧更新を追加。単体テスト61件。

- [x] M3-1 DB v2・コレクション基盤・バックアップ
2026-11-04：M3-3完了。単クリック／⌘／⇧の複数選択、矢印キーの単一選択移動、接頭辞付きJSONのDnDペイロード、サイドバーのコレクションへのDnD追加、コレクション内グリッドのDnD並べ替え（挿入ライン）、コンテキストメニューの前後移動・コレクションからの削除、Inspectorの複数選択表示を追加。単体テスト72件。

- [x] M3-2 コレクションUI（作成・表示・追加）
2026-11-04：M3-4完了。ツールバーの並び替えメニュー（ファイル名・追加日時・ファイル日時・★・ランダム、コレクションは手動）、ライブラリ全体とコレクション別の `UserDefaults` 保存、`SessionShuffle` によるセッション固定シャッフル、最近追加／最近見たの専用順維持を追加。単体テスト78件。

- [x] M3-3 複数選択・DnD・手動並べ替え
2026-11-04：M3-5完了。`SlideshowEngine`／`SlideshowController`、表示完了から数えるタイマー、`Space` の開始／一時停止、手動送りでの再計測、ループ／停止／次コレクション、再生中の前方5枚先読み、利用不可画像のスキップ、設定画面、ビューアの再生コントロールを追加。単体テスト91件。

- [x] M3-4 並び替え・固定シャッフル
2026-11-04：M3-6完了。`docs/MEASURE-M3.md` にコレクションの1,000件／10,000件クエリ・移動、v1→v2移行とバックアップ（21,622件で82.4ms）、M2フィルタ回帰、スライドショーの単体計測を記録。GUIのDnD体感、スライドショーの3秒×20回・1秒×30回、メモリ、オフライン、実NASは未確認として残した。単体テスト92件。

2026-11-04：M3-6後の修正。サイドバーの行タグを `LibraryFilter?`（Optional）から `LibraryFilter` に変更し、`List(selection:)` の選択値と型を一致させた。さらにフィルタと並び替えは同期的に更新し、DB再読込だけをバックグラウンドで行うようにした。実マウスクリックで「お気に入り」への切り替えを確認。同期更新の回帰テストを追加し、単体テスト92件。

2026-11-04：GUI確認。サイドバーの実マウスクリック、コレクション選択、サムネイルのダブルクリックによるビューア起動、`Space` によるスライドショー開始と自動送りを確認。`slideshow.display` ログで反復計測を行い、3秒×20回は19区間・中央値3.094s・最大3.207s（p95約3.205s、誤差205msで目標100ms未達）、1秒×30回以上は32区間・中央値1.040s・最大1.083s（累積+約1.44sで目標200ms未達）だった。表示までの時間は最大12.5ms。タイマー精度の改善、メモリ、オフライン、実NASは未確認。

- [x] M3-5 スライドショー・設定
- [x] M3-6 受け入れ計測・仕上げ
