# M4 実装プラン：メタデータと検索＋ターゲットコレクション

- 対象SPEC：`docs/SPEC.md` v0.1（§6 データモデル、§7 走査、§9.1 メインウィンドウ、§9.2 ビューア、§9.3 キーボードショートカット、§10 生成メタデータ、§12 M4）
- 前提：M3完了・mainへマージ済み（2026-11-04）。`M4` ブランチを作成済み。作業ツリーには未追跡の `docs/spec-target-collection-draft.md` がある
- 参考：`docs/PLAN-M2.md`（DB・走査の決定事項）、`docs/PLAN-M3.md`（コレクション・ビューア・設定）、`docs/MEASURE-M3.md`（M3の実測と未確認項目）、`docs/spec-target-collection-draft.md`（ターゲットコレクションの下書き）
- 作成日：2026-11-04
- 状態：計画（方針確認済み、実装開始の承認待ち）

## 1. ゴールと受け入れ

M4では、Forge/A1111形式の生成メタデータをDBに入れてインスペクタで読めるようにし、プロンプトの全文検索とモデル／Seed／LoRA／★での絞り込みを付ける。さらにローカルフォルダに限ってFSEventsによる自動差分スキャンを入れ、M3で作ったコレクションに「追加先（ターゲット）」を1つ決めて `C` キーで即追加できるようにする。

M4の受け入れ（SPEC §12 M4＋下書き）：

1. §10.3 のフィクスチャ5件を含むパーサ単体テストが通る
2. PNGの `parameters` からプロンプト・Negative・Seed・モデル・サンプラー・Steps・CFG・LoRAを取り出し、インスペクタに全文を表示できる
3. FTS5でプロンプト（Negative含む）を検索でき、サイドバーの絞り込み・並び替えと併用できる
4. モデル・Seed・LoRA・★の条件で絞り込め、検索結果の件数が表示される
5. ローカルフォルダの変更をFSEventsで検知し、デバウンス後に自動で差分スキャンする。NAS/SMB上のフォルダは自動監視の対象外とし、従来どおり手動再スキャンを使う。NAS切断時もクラッシュしない
6. 既存画像（M3までに登録済み）のメタデータが、起動をブロックせずバックグラウンドで埋まる。途中で終了しても次回再開する
7. サイドバーのコレクションを右クリックして「追加先」に設定でき、行に目印が出る。設定は再起動後も残る
8. ターゲット設定時、グリッドの選択画像／ビューア表示中の画像を `C` で即追加できる。重複はスキップし、追加・スキップの結果を表示する
9. ターゲット未設定時の `C` は、従来のコレクション選択シートを開く（フォールバック）
10. ターゲットのコレクションを削除したら、追加先も解除される

非機能の受け入れ：

- v2の既存DBはv3へ自動移行し、移行前にバックアップが作られる。画像・★・タグ・お気に入り・コレクションは失われない
- メタデータ全文をグリッドの全件分メモリに載せない。`LibraryItem` は軽量のままにする
- 21,622枚DBで、検索・絞り込み・既存の一覧表示がM3の目標を悪化させない（目標は §13）
- メタデータのバックフィル中も、グリッド・ビューア・スライドショーが操作を待たされない
- 新しい依存ライブラリを追加しない（GRDB 7.12.0のみ）

M4の非目標は §3、M3からの移行は §4 に置く。

## 2. このプランで決めたこと

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| スキーマ | マイグレーション `v3` を追加。v1・v2は凍結し、変更しない | SPEC §6.2、PLAN-M2 §4.4 |
| メタデータ列 | SPEC §6.1 の `prompt` / `negative_prompt` / `seed` / `model` / `sampler` / `steps` / `cfg_scale` / `loras` / `raw_parameters` を追加 | SPEC §6.1 |
| 運用列 | `metadata_state` と `metadata_parser_version` を追加する。SPEC §6.1への追記候補として扱う | 既存画像のバックフィル再開とパーサ更新時の再解析に必要 |
| `loras` | JSON配列。各要素は `name`、任意の `weight`、任意の `hash` | SPEC §6.1 の例に合わせる。JSON1で絞り込む |
| PNGの読み取り | ImageIOではなく、PNGチャンクを直接走査する `PNGTextChunkReader` を作る | ImageIOは任意キーのtEXt/iTXt/zTXtを汎用には公開しない |
| 対象チャンク | `tEXt` / `iTXt` / `zTXt` のキーワード `parameters` | SPEC §10.1 |
| 文字コード | まずUTF-8、失敗したらISO Latin-1。iTXtはUTF-8 | A1111/ForgeはUTF-8を書くことが多いが、tEXtの規格はLatin-1 |
| 圧縮 | zTXtと圧縮iTXtは `NSData.decompressed(using: .zlib)` で展開する | 追加依存なし |
| パーサの失敗 | 例外にしない。`raw_parameters` だけ保存し、他はNULL | SPEC §10.2 |
| メタデータの取得契機 | 新規・変更ファイルの走査時に抽出する。既存画像はバックグラウンドでバックフィル | 21,622枚の初回起動を待たせない |
| `LibraryItem` | メタデータ本文を持たせない。選択時に `fetchMetadata(imageID:)` で遅延取得する | 全件分のプロンプトをメモリに載せない |
| FTS | `images_fts` は `prompt` と `negative_prompt` の2列。外部コンテンツ方式＋トリガーで同期 | SPEC §6.1 |
| FTSの対象外 | `raw_parameters`、`model`、`loras` はFTSに入れない。モデル・LoRAは専用列で絞り込む | 索引サイズを抑え、条件の意味を明確にする |
| 検索語の組み立て | 空白区切りの語をAND。各語は引用符でエスケープし、末尾に `*` を付けて前方一致にする。生の入力をMATCHへ渡さない | FTS5の構文エラーと意図しないORを防ぐ |
| 日本語検索 | unicode61トークナイザの制約を受け入れる。日本語の途中一致はM4では保証しない | 追加のトークナイザ依存を避ける。必要ならM5でtrigramを検討 |
| 検索の組み合わせ | サイドバーの `LibraryFilter` と検索条件 `LibraryQuery` を直交させる | コレクション内検索、★4以上＋モデル等を可能にする |
| 検索の並び | 既存の並び（ファイル名・追加日時等）を維持する。関連度順は追加しない | 既存UIと一貫させる。bm25は必要になったら追加 |
| モデル絞り込み | 完全一致。候補は `DISTINCT model` から取得し、ツールバーの入力欄で選ぶ | 表記揺れを避ける。候補が多い場合に備え、候補メニューは最大50件 |
| Seed絞り込み | 64bit整数の完全一致。数値でない入力は適用しない | SPECの `seed INTEGER` に合わせる |
| LoRA絞り込み | LoRA名の部分一致（ASCIIの大文字小文字を無視）。`json_each` で照合する | 名前を全部覚えていなくても使えるようにする |
| ★絞り込み | 検索条件の「最低★」とサイドバーの「★4以上」は併用し、大きい方を採る | 矛盾する条件を作らない |
| 検索の保存 | 検索語・絞り込み条件は保存しない。起動時は未検索 | 状態を増やさない。ターゲットだけ保存する |
| 検索のデバウンス | 入力から250ms。入力中は前のクエリをキャンセルする | 1文字ごとのDB負荷を避ける |
| ⌘F | メインウィンドウの検索欄へフォーカスする。ビューアから押した場合もメインウィンドウを前に出す | SPEC §9.3 |
| ターゲットの保存 | `UserDefaults` の `targetCollectionID` に文字列で保存。未設定は空 | 1つだけ。DBスキーマを増やさない |
| ターゲットの検証 | 起動時とコレクション変更時に存在確認し、無効なら解除する | 削除済みIDを掴まない |
| `C` の動作 | ターゲットあり＝即追加、なし＝既存の選択シート。追加済みならその旨を表示 | 下書きの指定。従来方式はフォールバックとして残す |
| 追加の順序 | グリッドの現在の表示順。ビューアは現在画像1枚 | M3の追加順と揃える |
| フィードバック | 2.5秒で消えるトランジェント表示。メインウィンドウとビューアの両方に出す | 追加・スキップを即座に知らせる |
| フルスクリーン | `C` の結果は1.5秒だけHUDで出す。SPEC §9.2の「画像だけ」に対する例外として、実装時にSPECへ追記する | 追加できたか分からない状態を避ける |
| FSEventsの対象ボリューム | ローカルボリューム上の登録フォルダだけを監視する。NAS/SMB上は監視せず、手動再スキャンを使う | FSEventsはローカルファイルシステム向けで、SMB上の変更を確実に拾えないため（2026-11-04承認） |
| FSEvents | ローカルフォルダごとに1ストリーム。2秒デバウンス＋最大10秒の合流。変更されたファイル／サブディレクトリだけを差分走査し、全体走査は取りこぼし・大量変更時だけ行う | SPEC §7-6。大規模フォルダで毎回全体を列挙すると数十秒かかるため |
| FSEventsの対象イベント | 画像拡張子のイベント、ディレクトリの作成・削除・名前変更、ルート変更、取りこぼしフラグ | 無関係なファイル変更でスキャンしない |
| FSEventsの削除 | 削除・名前変更の旧パスは、存在しないことを確認してから、そのファイルまたは配下の `image_files` をmissingにする | 全体を列挙せずにmissingを正確に反映する |
| FSEventsの全体走査 | `MustScanSubDirs` / `UserDropped` / `KernelDropped` / ルート変更、または変更が閾値（200ファイル／20ディレクトリ）を超えたときだけ | 取りこぼしと大量変更を安全に処理する |
| 全体走査の間隔 | 最短30秒間隔。30秒の間に来た変更は捨てずに保留し、間隔が明けたらまとめて1回実行する | 変更を取りこぼさず、全体走査の連発も避ける（2026-11-04承認） |
| FSEventsと手動スキャン | 既存の `startScan` のキューに合流させ、同じフォルダを二重に走査しない | イベント嵐と手動再スキャンの競合を避ける |
| バックフィルの実行 | 起動後、スキャン中でないときに低優先度で実行。バッチ単位でコミットする | 起動・閲覧をブロックしない。中断しても再開できる |
| バックフィルの順序 | 到達可能なフォルダの画像だけをID順に処理する | NAS切断時に同じ行を無限に再試行しない |
| バックアップ | v2→v3を含む「未適用のマイグレーションがある既存DB」で `VACUUM INTO` を取るよう `DatabaseBackup` を一般化する | 現状はv1→v2専用で、v3移行時にバックアップされない |
| テスト | Swift Testing。既存92件を維持し、パーサ・PNGチャンク・検索・FTS・バックフィル・ターゲット・FSEventsスケジューラを追加 | 既存構成に合わせる |
| 計測 | `MadobeBench` に `--metadata` と `--search` を追加 | 実装と同じDBコードで測る |

## 3. やらないこと（M4の非目標）

- ComfyUIの `prompt` / `workflow` JSONの解析（`parameters` 以外は対象外）
- JPEG / WebPのEXIF UserCommentからのパラメータ抽出
- 生成メタデータの編集、元ファイルへの書き戻し（SPEC §3-1）
- 検索語の保存、検索履歴、保存検索、OR検索、正規表現検索、フィールド指定検索
- プロンプトの関連度順（bm25）ソート。M4は既存の並びを維持する
- 日本語の途中一致を保証するtrigramトークナイザへの変更
- スマートコレクション、条件付きコレクション、コレクションの書き出し／読み込み
- 類似画像検索、知覚ハッシュ、重複ビジュアル検出
- 動画、ZIP/CBZ、画像編集
- NAS/SMB上のフォルダの自動監視（手動再スキャンのみ）
- FSEventsのイベント履歴の永続化、アプリ終了中の変更検知
- SMB上のFSEventsで欠けたイベントを補う独自ジャーナル
- バックグラウンドでの常駐スキャン（アプリ起動中の監視だけ）
- 複数のターゲットコレクション、ターゲットの履歴
- ターゲット追加のUndo
- クラウド同期、外部送信、テレメトリ

## 4. M3からの移行方針

### 4.1 ライブラリデータ

M3のDB（v2）には生成メタデータ列とFTSがない。M4初回起動でv3を適用し、既存画像は `metadata_state = 0`（未処理）から始める。

| 種別 | 移行 |
| --- | --- |
| `folders` / `image_files` / `tags` / `image_tags` / `collections` / `collection_items` | 変更なし。v3適用後も件数・内容が同じ |
| `images` の既存列（`rating`、`is_favorite`、`added_at` 等） | 変更なし |
| `images` のメタデータ列 | v3で追加。既存行はNULL、`metadata_state = 0` |
| `images_fts` | v3で作成。既存行はプロンプトがNULLなので空。バックフィルのUPDATEでトリガーが埋める |
| `metadata_parser_version` | 既存行は0。M4のパーサ版は1 |
| `UserDefaults` の `targetCollectionID` | 新規。未設定で開始 |
| `UserDefaults` の並び・スライドショー設定・`gridCellWidth` | そのまま引き継ぐ |
| サムネイルディスクキャッシュ | 変更なし。再生成しない |

### 4.2 スキーマとバックアップ

- `Migrations` に `v3` を追加する。v1・v2は凍結する
- `DatabaseBackup.createIfNeeded` を「適用済みの版が1つ以上あり、未適用の版がある」場合にバックアップするよう一般化する
- バックアップ先・保持世代（直近3世代）・失敗時に移行を中止する挙動はM3と同じ
- 新規DB（`grdb_migrations` が空）ではバックアップを作らない
- テスト用に `Migrations.v2OnlyMigrator` を追加し、v2 DBからの移行を再現できるようにする

### 4.3 コードの置き換え

| M3 | M4 |
| --- | --- |
| `Migrations`（v1・v2） | `v3` を追加。`v2OnlyMigrator` を追加 |
| `DatabaseBackup`（v1→v2専用） | 未適用の版がある既存DBでバックアップ |
| `ImageRecord`（メタデータなし） | メタデータ列と `metadata_state` / `metadata_parser_version` を追加 |
| `LibraryDatabase.fetchItems(filter:sort:)` | `fetchItems(query:sort:)` を追加し、既存APIは `LibraryQuery(filter:)` の薄いラッパーに |
| `LibraryDatabase.fetchCount(filter:)` | `fetchCount(query:)` を追加 |
| `LibraryFilter`（サイドバー） | 変更しない。検索条件は `LibraryQuery` に分離 |
| `LibraryStore` | 検索語・絞り込み・ターゲット・フィードバック・バックフィル・FSEvents（ローカルのみ）を持つ |
| `LibraryService` | メタデータ取得、検索、モデル候補、バックフィル、ターゲット検証のAPIを追加 |
| `ScanFileInsert` | `metadata` を追加。走査時にパーサ結果を渡す |
| `ScanCoordinator` | 新規・変更PNGのメタデータ抽出を追加。`ScanScope`（フォルダ全体／サブディレクトリ／個別ファイル）を追加 |
| `LibraryDatabase` | `fetchFiles(folderID:paths:)`、`fetchFiles(folderID:underPath:)`、`markPathsMissing`、`markUnderPathMissing` を追加 |
| `InspectorView` | 生成メタデータのセクションを追加 |
| `ViewerWindow` | Seed・モデル等を下部バーに追加。`C` を即追加に変更。フィードバックHUD |
| `LibraryGridView` | `C` を即追加に変更。検索結果なしの空状態 |
| `SidebarView` | ターゲットのコンテキストメニューと目印。バックフィル進捗 |
| `ContentView` | 検索欄、絞り込みポップオーバー、フィードバック表示 |
| `MadobeApp` | ⌘Fの検索フォーカスコマンド |
| `AppSettings` | ターゲットIDの保存キー。検索条件は保存しない |
| `Tools/library-benchmark.swift` | `--metadata`、`--search` を追加 |
| `project.yml` | 追加依存なし。`Metadata/` を `MadobeBench` のsourcesにも追加する。`Scanner/` の新規ファイルが両ターゲットに入ることを確認 |

### 4.4 既存挙動の変更点

- グリッドの `C` は「選択シートを開く」から「ターゲットへ即追加」に変わる。ターゲット未設定時だけシートが開く
- ビューアの `C` も同様。ターゲット未設定時のフォールバックはM3の `CollectionPickerView`
- 検索語や絞り込みを変えると、選択をクリアし、再生中のスライドショーを停止する
- 検索結果は現在のサイドバー条件の内側で絞る。サイドバーの件数は検索の影響を受けない
- 起動直後はメタデータが未処理の画像があるため、検索でヒットしない場合がある。バックフィル完了後にヒットする
- FSEventsにより、アプリ起動中はローカルフォルダの変更後に自動スキャンが走る。NAS/SMB上のフォルダは従来どおり手動再スキャン。走査中の表示は既存のサイドバー進捗を使う
- メタデータのバックフィルはDBへ書き込むが、`items` の並びや選択を変えない
- `Metadata/` はM4で初めて実装を置く（現在は `.gitkeep` のみ）

## 5. データモデルとマイグレーション

### 5.1 v3の追加列とFTS

```sql
ALTER TABLE images ADD COLUMN prompt TEXT;
ALTER TABLE images ADD COLUMN negative_prompt TEXT;
ALTER TABLE images ADD COLUMN seed INTEGER;
ALTER TABLE images ADD COLUMN model TEXT;
ALTER TABLE images ADD COLUMN sampler TEXT;
ALTER TABLE images ADD COLUMN steps INTEGER;
ALTER TABLE images ADD COLUMN cfg_scale REAL;
ALTER TABLE images ADD COLUMN loras TEXT;              -- JSON配列
ALTER TABLE images ADD COLUMN raw_parameters TEXT;

-- 運用列（SPEC §6.1への追記候補）
-- 0 = 未処理、1 = 解析済み、2 = parametersなし、3 = 読み取り失敗
ALTER TABLE images ADD COLUMN metadata_state INTEGER NOT NULL DEFAULT 0;
ALTER TABLE images ADD COLUMN metadata_parser_version INTEGER NOT NULL DEFAULT 0;

CREATE INDEX idx_images_seed ON images(seed);
CREATE INDEX idx_images_model ON images(model);
CREATE INDEX idx_images_metadata_state ON images(metadata_state, id);

CREATE VIRTUAL TABLE images_fts USING fts5(
  prompt,
  negative_prompt,
  content='images',
  content_rowid='id'
);

CREATE TRIGGER images_fts_ai AFTER INSERT ON images BEGIN
  INSERT INTO images_fts(rowid, prompt, negative_prompt)
  VALUES (new.id, new.prompt, new.negative_prompt);
END;

CREATE TRIGGER images_fts_ad AFTER DELETE ON images BEGIN
  INSERT INTO images_fts(images_fts, rowid, prompt, negative_prompt)
  VALUES ('delete', old.id, old.prompt, old.negative_prompt);
END;

CREATE TRIGGER images_fts_au AFTER UPDATE OF prompt, negative_prompt ON images BEGIN
  INSERT INTO images_fts(images_fts, rowid, prompt, negative_prompt)
  VALUES ('delete', old.id, old.prompt, old.negative_prompt);
  INSERT INTO images_fts(rowid, prompt, negative_prompt)
  VALUES (new.id, new.prompt, new.negative_prompt);
END;

-- v3作成時に既存内容とFTSを同期する（既存DBではプロンプトがNULLなので実質空）
INSERT INTO images_fts(images_fts) VALUES ('rebuild');
```

- `metadata_state` と `metadata_parser_version` はユーザー向けの列ではない。SPEC §6.1へ追記済み（2026-11-04承認）
- `loras` は必ずJSONとして書く。空配列は `[]`、LoRAなしはNULLでもよいが、M4では「メタデータはあるがLoRAなし」を `[]` にする
- `images_fts` のトークナイザは既定の `unicode61`。追加のトークナイザ設定はしない
- FTSの `rebuild` はv3適用時の1回だけ。バックフィル中の更新はトリガーで同期する
- `images` の行を削除する操作はM4でも実装しないが、トリガーは将来のために置く

### 5.2 値の正規化

- プロンプト・Negative：前後の空白と末尾の改行だけ落とす。内部の改行・カンマ・コロンは保持する
- `model` / `sampler`：前後の空白を落とし、値全体を囲む引用符を外す
- `seed`：`Int64` に収まる整数のみ。収まらない場合はNULLにして `raw_parameters` に残す
- `steps`：`Int`。負値・0はそのまま入れずNULLにする
- `cfg_scale`：`Double`。`7` は `7.0` として入れる
- LoRA名：NFC＋前後の空白除去。空名は捨てる。同じ名前が複数ある場合は後勝ちにせず、最初の重みを優先する
- `loras` のJSONはキー順を固定しない。比較テストはデコード後の値で行う
- `metadata_state` は §5.3 の遷移だけを許す

### 5.3 メタデータ状態

| 値 | 意味 | 遷移 |
| --- | --- | --- |
| 0 | 未処理（v3移行直後の既存画像、または再解析待ち） | バックフィル／走査で1・2・3へ |
| 1 | 解析済み（`parameters` あり。解釈に失敗して `raw_parameters` だけ残った場合を含む） | ファイル変更で0へ戻し、再解析 |
| 2 | `parameters` なし（PNG以外、またはPNGにチャンクなし） | ファイル変更で0へ戻す |
| 3 | 読み取り失敗（破損、圧縮形式非対応等） | ファイル変更、または手動の再解析で0へ戻す |

- フォルダ未到達・ファイル消失は3にしない。0のまま残し、到達可能になったら再試行する
- バックフィルの同一実行内で同じ画像を無限に再試行しないよう、試行済みIDをメモリに持つ
- `metadata_parser_version` が現在値より小さい行は、起動時に0へ戻して再解析対象にする。M4の現在値は1
- パーサの不具合修正で再解析が必要になったら、この値を上げる

### 5.4 クエリ

メタデータ詳細（インスペクタ・ビューア用）：

```sql
SELECT
  prompt, negative_prompt, seed, model, sampler, steps, cfg_scale,
  loras, raw_parameters, metadata_state, metadata_parser_version
FROM images
WHERE id = ?;
```

モデル候補：

```sql
SELECT DISTINCT model
FROM images
WHERE model IS NOT NULL AND model <> ''
ORDER BY model COLLATE NOCASE
LIMIT 500;
```

バックフィル候補（到達可能なフォルダだけを渡す）：

```sql
SELECT i.id, i.format, f.path, f.folder_id
FROM images i
JOIN image_files f ON f.id = (
  SELECT f2.id
  FROM image_files f2
  WHERE f2.image_id = i.id AND f2.is_missing = 0
  ORDER BY f2.id
  LIMIT 1
)
WHERE i.metadata_state = 0
  AND f.folder_id IN (...)
ORDER BY i.id
LIMIT ?;
```

- 到達可能なフォルダが1つもない場合はバックフィルを開始しない
- `format != 'png'` の画像はファイルを開かずに `metadata_state = 2` にする。PNGだけを読みに行く

検索付き一覧の骨格：

```sql
SELECT
  i.id AS image_id, i.sha256, i.width, i.height, i.format,
  i.rating, i.is_favorite, i.added_at, i.last_viewed_at, i.view_count,
  f.id AS file_id, f.path AS file_path, f.folder_id,
  f.size AS file_size, f.mtime AS file_mtime, f.is_missing
FROM images i
JOIN images_fts ON images_fts.rowid = i.id
LEFT JOIN image_files f ON f.id = (
  SELECT f2.id
  FROM image_files f2
  WHERE f2.image_id = i.id
  ORDER BY
    CASE WHEN f2.folder_id = ? THEN 0 ELSE 1 END,
    f2.is_missing ASC,
    f2.id ASC
  LIMIT 1
)
WHERE images_fts MATCH ?
  AND i.model = ?
  AND i.seed = ?
  AND i.rating >= ?
  AND i.loras IS NOT NULL
  AND json_valid(i.loras)
  AND EXISTS (
    SELECT 1 FROM json_each(i.loras) j
    WHERE instr(lower(json_extract(j.value, '$.name')), lower(?)) > 0
  )
ORDER BY <既存の並び>;
```

- サイドバーの `LibraryFilter` は既存の `filterSQL` をそのまま使い、検索条件をANDで足す
- コレクション表示では `collection_items ci JOIN images i` のFROMに `images_fts` を足す。`ci.position` の並びは維持する
- 件数は代表ファイルのJOINを省いた同じWHEREで数える
- `json_valid` を必ず挟む。壊れたJSONでクエリ全体が失敗しないようにする
- `loras` の部分一致は `instr(lower(...), lower(?))` を使う。`%` や `_` をワイルドカードとして解釈しない。ASCIIの大文字小文字は一致する。非ASCIIの大文字小文字は厳密でなくてよい
- モデル候補は上限500件。UIはその中から選び、必要なら入力で絞る

### 5.5 マイグレーションとバックアップの実装

- `Migrations` に `registerV3` を追加し、`v3SQL` とFTS作成・トリガー・rebuildを実行する
- `DatabaseBackup.createIfNeeded` の条件を「`applied` が空でない」かつ「`Migrations.allIdentifiers` のいずれかが `applied` に含まれない」に一般化する。`Migrations.allIdentifiers` を追加し、v3以降も同じ判定でバックアップできるようにする
- バックアップは従来どおり `VACUUM INTO`。失敗したら `migrate` を呼ばず、`MigrationBackupError` 相当のエラーを返す
- 新規DBではバックアップしない
- v2→v3のテスト用に `Migrations.v2OnlyMigrator` を追加する
- v3適用後、`metadata_parser_version` が現在値より小さい行を0へ戻す処理を起動時に行う（M4では既存行が0のため実質何もしない）

### 5.6 バックフィル

- `MetadataBackfillCoordinator`（`@MainActor @Observable`）を `Metadata/` に置く
- `LibraryStore.start()` の最後に、到達可能なフォルダを使って開始する
- スキャン中は実行しない。スキャン完了後に再開する
- 1バッチ25件。`fetchMetadataCandidates` → ファイル読み取り → `updateMetadataBatch` を1トランザクションで行う
- 読み取りは `.utility` の `Task.detached` で行い、メインアクターを塞がない
- フォルダ未到達・ファイル消失はスキップして0のまま残す。到達可能になったら再開する
- 代表ファイルが到達不能でも、同じ画像の別の生きたファイルが到達可能なら、そちらを読んで解析する
- バックフィルの進捗（処理済み・残り）を `LibraryStore` に持たせ、サイドバー下部に小さく表示する
- 検索中なら、バックフィルの1バッチ完了後に `reloadItems()` をデバウンスして1回呼び、新しく索引化された画像を検索結果へ反映する
- 完了後は `images` のメタデータとFTSが埋まる。`metadata_state = 0` が残っていても、到達不能フォルダ由来なら正常
- 21,622枚をローカルSSDで処理したときの目標は §13。NASではI/O次第なので実測を記録する

## 6. メタデータパーサ

### 6.1 PNGテキストチャンクの読み取り

`Metadata/PNGTextChunkReader.swift`：

- ファイルの先頭8バイトがPNG署名（`89 50 4E 47 0D 0A 1A 0A`）でなければ `nil`
- 以降を `[長さ4バイトBE][タイプ4バイト][データ][CRC4バイト]` として読む
- `tEXt` / `iTXt` / `zTXt` だけを調べ、キーワードが `parameters` なら本文を返す
- `IDAT` は長さ分を読み飛ばす。`IEND` で終了
- 1チャンクの長さが16MBを超える場合は読み取り失敗（3）として扱う。無限ループ・過大メモリを防ぐ
- `tEXt`：`keyword\0text`。キーワードはLatin-1、本文はUTF-8を試し、失敗したらISO Latin-1
- `iTXt`：`keyword\0 compressionFlag compressionMethod languageTag\0 translatedKeyword\0 text`。`compressionFlag = 0` はUTF-8、`1` はzlib展開してUTF-8。`compressionMethod != 0` は失敗
- `zTXt`：`keyword\0 compressionMethod compressedText`。`compressionMethod = 0` のみ。zlib展開後、UTF-8→Latin-1の順で試す
- 展開は `NSData.decompressed(using: .zlib)`。失敗したら3
- CRCは検証しない。破損チャンクで落ちないことを優先し、長さの範囲チェックだけ行う

### 6.2 A1111 / Forge形式の文法

`Metadata/A1111ParametersParser.swift` は純粋関数として実装する。入力は `parameters` の原文、出力は `ParsedMetadata`。

処理順：

1. 改行コードをLFに正規化する
2. 末尾から、`Steps:` で始まり `Seed:` を含む行を探す。見つからなければ、`Steps:` / `Sampler:` / `CFG scale:` / `Seed:` / `Model:` / `Lora hashes:` などの既知キーで始まる最後の行を探す
3. その行から末尾までをパラメータブロックとする。途中の行が既知キーの `Key: Value` 形式なら連結し、そうでなければ直前の値の続きとして扱う
4. パラメータブロックより前をプロンプトブロックとする。プロンプトブロック内の最後の `Negative prompt:` 行で分割する。Negativeがなければ全体がプロンプト
5. プロンプト・Negativeの前後の空白と末尾改行を落とす。空ならNULL
6. パラメータブロックをカンマで分割する。二重引用符の内側のカンマでは分割しない。分割片が `Key: Value` にならない場合は直前の値に戻す（引用符なしのカンマを含む値への保険）
7. キーを大文字小文字を無視して照合し、`Steps` / `Sampler` / `CFG scale` / `Seed` / `Model` / `Lora hashes` を読む。`Size` / `Model hash` / `VAE` / `Schedule type` 等は `raw_parameters` にだけ残す
8. 値を囲む引用符を外す。`\"` は `"` に戻す
9. `Lora hashes` は `"名前: ハッシュ, 名前2: ハッシュ2"` をカンマで分割し、最後のコロンで名前とハッシュに分ける
10. プロンプト中の `<lora:名前:重み>` を正規表現で抽出する。`Lora hashes` 側の名前と一致したら重みをマージする。重みのないLoRAは `weight` を省略する
11. 数値変換に失敗した項目だけNULLにする。全体は失敗にしない
12. パラメータ行の解釈に失敗したら、`raw_parameters` だけを返す（`state = 1`、他はNULL）

`parsed` の例：

```swift
struct ParsedMetadata: Equatable, Sendable {
    var prompt: String?
    var negativePrompt: String?
    var seed: Int64?
    var model: String?
    var sampler: String?
    var steps: Int?
    var cfgScale: Double?
    var loras: [LoraEntry]
    var rawParameters: String
}

struct LoraEntry: Codable, Equatable, Sendable {
    var name: String
    var weight: Double?
    var hash: String?
}
```

- LoRAの重みは `<lora:name:0.8>` の0.8を優先する。記法がなければ `weight` なし
- `<lora:name>`（重みなし）は `weight` なしで追加する
- 同じ名前のLoRAが複数ある場合は、最初の重みを採用し、重複は追加しない
- プロンプト中の `Negative prompt:` という文字列は、行頭かつパラメータブロックより前にある最後のものだけを区切りとして扱う
- `parameters` が空文字なら「parametersなし」（2）として扱う

### 6.3 テストフィクスチャ

SPEC §10.3 の5件に加えて、以下をテストする。

1. 標準形（§10.2の例）
2. Negative prompt なし
3. 複数行プロンプト。途中にカンマとコロンを含む
4. `parameters` 自体がないPNG
5. 壊れたパラメータ行。クラッシュせず `raw_parameters` のみ
6. モデル名に空白・引用符・カンマを含む
7. `CFG scale: 7`（整数）と `7.5`（小数）
8. Seedが `Int64.max` を超える／負値
9. CRLF改行、末尾改行、空プロンプト
10. `<lora:name:0.8>` と `Lora hashes` のマージ、重複名、重み0
11. `tEXt` / `iTXt`（非圧縮・圧縮）/ `zTXt` の読み取り
12. 壊れたチャンク長、PNG以外、巨大チャンク、途中で切れたファイル

PNGのテスト画像は、`TestImageFactory` で通常のPNGを作った後に `tEXt` チャンクをIENDの直前に挿入するヘルパーを追加する。CRCはテスト側で計算し、ImageIOが読める状態を保つ。

### 6.4 パフォーマンス

- パーサ単体（4KBの `parameters`）はp95 2ms以内を目標にする
- PNGチャンク読み取りは、`IDAT` をスキップするため画像サイズに比例しない。ローカルSSDで1枚あたりp95 10ms以内を目標にする
- 走査では新規・変更PNGだけパースする。未変更ファイルはパースしない
- バックフィルはバッチ25件でコミットし、1バッチごとにメインアクターへ制御を返す

## 7. 検索と絞り込み

### 7.1 LibraryQuery

```swift
struct LibraryQuery: Equatable, Sendable {
    var filter: LibraryFilter = .all
    var searchText: String = ""
    var model: String?
    var seed: Int64?
    var loraName: String?
    var minimumRating: Int?
}
```

- `filter` はサイドバーの選択。`searchText` はFTS、その他は構造化条件
- `minimumRating` と `.ratingAtLeast(n)` が両方ある場合は `max(n, minimumRating)` を使う
- 空の `searchText` と全構造化条件がnilなら、M3と同じクエリになる
- `fetchItems(query:sort:)` / `fetchCount(query:)` を追加し、既存の `fetchItems(filter:sort:)` は互換ラッパーとして残す
- `LibraryStore` は `query` を1つ持つ。`filter` は `query.filter` として公開し、既存のサイドバーコードを壊さない

### 7.2 検索語の組み立て

`Database/FTSQueryBuilder.swift`：

- 入力の前後空白を落とす。200文字を超える場合は先頭200文字だけ使う
- 二重引用符で囲まれたフレーズを1トークンとして扱う。閉じていない引用符は通常の語として扱う
- 空白区切りの語を最大8個まで使う。9個目以降は無視する
- 各トークンの `"` を `""` にエスケープし、`"トークン"*` の形にする。フレーズは `"フレーズ"`（末尾 `*` なし）
- トークンが記号だけなら捨てる。全部捨てたら検索なし
- `AND` / `OR` / `NOT` / `NEAR` などの予約語は引用符で囲むため、演算子として解釈されない
- 例：`red dress` → `"red"* AND "dress"*`
- 例：`"red dress" cat` → `"red dress" AND "cat"*`（引用符で囲まれたフレーズはそのまま、語は前方一致）
- FTS5のMATCHにはこの組み立て結果だけを渡す。ユーザー入力を直接渡さない

### 7.3 SQL

- `LibraryDatabase.fetchItems(query:sort:)` は、既存の `filterSQL` のFROM/WHEREに検索条件を足す
- `searchText` が有効なら `JOIN images_fts ON images_fts.rowid = i.id` と `images_fts MATCH ?`
- `model` は `i.model = ?`。値は前後空白を落として完全一致
- `seed` は `i.seed = ?`
- `loraName` は `json_valid(i.loras)` と `json_each` の `instr(lower(json_extract(...)), lower(?)) > 0`
- `minimumRating` は `i.rating >= ?`
- コレクションでは `ci` のJOINを維持し、`ci.position` の手動順を壊さない
- 件数クエリは代表ファイルのJOINを省く。FTSと構造化条件は同じように適用する
- `ORDER BY` はM3の `orderSQL` をそのまま使う。検索結果もユーザーが選んだ並びに従う
- `EXPLAIN QUERY PLAN` で、FTS検索が `SCAN images` になっていないこと、`seed` / `model` の索引が使われることをテストで確認する

### 7.4 UI

- ツールバーに検索欄を置く。プレースホルダは「プロンプトを検索」。虫眼鏡、クリアボタン、Escでクリア
- 検索欄の右に絞り込みポップオーバー。内容：
  - モデル：テキスト入力＋候補メニュー（`DISTINCT model` の先頭50件）
  - Seed：数値入力。Enterで適用
  - LoRA：テキスト入力。Enterで適用
  - 最低★：指定なし／1〜5
  - 「条件をクリア」
- 適用中の条件数をボタンにバッジ表示する
- 入力は250msデバウンス。構造化条件はEnterまたは選択で即時適用
- 条件が変わったら選択をクリアし、`slideshow.stop()` を呼ぶ
- `reloadItems()` の世代チェックには `query` 全体（検索語・モデル・Seed・LoRA・★）を含める。古い検索結果が新しい条件の一覧を上書きしないようにする
- ツールバーの枚数は検索結果の件数になる。サイドバーの件数は検索前のまま
- 検索結果が0件なら「検索結果がありません」と「条件をクリア」を出す
- `⌘F` は `LibraryStore.searchFocusRequest` を増やし、`SearchField` がフォーカスする。ビューアがキーウィンドウなら、メインウィンドウを前面に出してからフォーカスする
- 検索語・条件は保存しない。起動時は未検索

### 7.5 インスペクタとビューア

- `LibraryStore.imageMetadata(for:)` で `ImageMetadataRecord` を遅延取得する。`NSCache` に保持し、コストはプロンプト・rawの文字列バイト数、上限は16MB（件数上限も50件）とする
- `InspectorView` に「生成メタデータ」セクションを追加：
  - プロンプト（全文、選択可能）
  - Negative prompt（全文、選択可能）
  - Seed / モデル / サンプラー / Steps / CFG scale / LoRA一覧
  - `raw_parameters` は折りたたみ（既定は閉じる）
  - メタデータなしは「生成メタデータはありません」
  - `metadata_state = 0` は「メタデータを解析中…」
- `ViewerWindow` の下部バーに Seed・モデル・Steps・CFG を追加する。プロンプト全文は出さない（`I` の既存オーバーレイの範囲を守る）
- メタデータ取得は選択・現在画像が変わったときだけ行う。グリッドの全件取得はしない

### 7.6 パフォーマンス目標

- 21,622枚DBでのFTS検索＋並び替え：p95 150ms以内（M2のフィルタ目標と同じ上限）
- 代表的な1語検索：p95 50ms以内
- モデル候補の取得：p95 100ms以内
- 検索入力から一覧更新まで：デバウンス250ms＋クエリ。体感で1秒以内
- 検索結果のスクロールはM3同等。追加のメタデータ読み込みをグリッドで行わない

## 8. ターゲットコレクション＋Cキー即追加

### 8.1 状態と保存

- `LibraryStore` に `targetCollectionID: Int64?` と `targetCollection: CollectionRecord?` を持つ
- `UserDefaults` の `targetCollectionID` に文字列で保存する。未設定はキーなし
- 起動時、`refreshCollections()` の後にIDを検証する。存在しなければキーを消して未設定に戻す
- コレクション削除時、削除対象がターゲットなら解除し、フィードバックを出す
- コレクション名変更ではターゲットを維持する
- ターゲットは1つだけ。別のコレクションを設定すると置き換わる

### 8.2 サイドバー

- コレクション行のコンテキストメニューに以下を追加：
  - ターゲットでない場合：「追加先に設定」
  - ターゲットの場合：「追加先を解除」（チェックマーク付き）
- ターゲット行には `scope` などのSF Symbolを名前の左に表示し、`help("追加先")` を付ける
- 行の色や背景は変えない（選択ハイライトと衝突させない）
- 既存の「名前を変更」「削除」はそのまま
- ターゲット設定・解除は即時反映し、再起動後も残る

### 8.3 Cキーの動作

| 画面 | ターゲットあり | ターゲットなし |
| --- | --- | --- |
| ビューア | 現在画像1枚を追加。追加済みならその旨 | 既存のコレクション選択シート |
| グリッド（1枚選択） | その1枚を追加 | 既存のシート（1枚） |
| グリッド（複数選択） | 選択全体を表示順で追加 | 既存のシート（選択全体） |

- グリッドの追加順は `library.orderedSelectionIDs`（現在の表示順）。ビューアは現在画像のみ
- ターゲットが現在表示中のコレクションでも、追加は末尾。既に含まれる画像は動かさない
- 追加は `LibraryService.addImages` の1トランザクション。重複はDBの主キーとアプリ側チェックの両方でスキップ
- 追加後、ターゲットが現在のコレクションなら `items` を再読込して新しい画像を表示する。別コレクションなら件数だけ更新する
- 追加に失敗したら既存のエラーバナーに出す。フィードバックは成功・スキップの要約に使う
- テキスト入力中は `C` を処理しない（既存の `KeyEventView` のfirst responder判定を維持）
- コンテキストメニューの「コレクションへ追加…」は残す。ターゲット設定時は「ターゲットに追加」も追加する

### 8.4 フィードバック

`LibraryStore` に `feedback: TransientFeedback?` を追加する。

```swift
struct TransientFeedback: Identifiable, Equatable, Sendable {
    enum Style: Sendable { case success, info, error }
    let id = UUID()
    var message: String
    var style: Style
}
```

- 表示時間は2.5秒。連続操作では新しいメッセージが古いタイマーをキャンセルする
- 文言：
  - 追加のみ：「「X」にN枚追加しました」
  - 追加とスキップ：「「X」にN枚追加、M枚は追加済み」
  - すべて追加済み：「「X」には追加済みです」
  - ターゲット削除：「追加先を解除しました」
- メインウィンドウは下部中央、ビューアは下部バーの上に表示する
- フルスクリーン中は1.5秒だけ中央下にHUDを出す。SPEC §9.2の「画像だけ」に対する例外として、実装時にSPECへ追記する
- フィードバックはマウスで消せる。Escは既存のビューア終了を優先し、フィードバックだけを消す動作にはしない

### 8.5 テスト

- ターゲット設定・解除・再起動後の復元
- 存在しないIDの解除
- コレクション削除時の自動解除
- 1枚・複数枚・全部重複・一部重複の追加結果
- 表示順での追加
- ターゲットが現在のコレクションのときの再読込
- ターゲット未設定時にシートが開くこと（UIの状態遷移を純粋関数に切り出してテスト）
- フィードバックの文言とタイマーの世代管理

## 9. FSEventsによる自動差分スキャン

M1の計測では21,622枚のNASフォルダの列挙に約66秒、M2の高速列挙でも1,112枚に約4秒かかっている。NASは自動監視の対象外とするが、ローカルの大規模フォルダでも変更のたびに全体を列挙するのは重いため、M4では変更範囲だけを走査する。

ただしFSEventsはローカルファイルシステム向けの仕組みで、SMBマウント上の変更を確実に拾えない。M4の自動走査は**ローカルボリューム上の登録フォルダだけ**を対象とし、NAS/SMB上のフォルダは従来どおり手動再スキャンに任せる。

### 9.1 構成

`Scanner/FolderWatcher.swift` と `Scanner/FolderWatchScheduler.swift` を追加する。

- `FolderWatcher`：ローカルフォルダごとに `FSEventStream` を持つ。C APIのコールバックをSwiftで包む
- ローカル判定は `URLResourceValues.volumeIsLocal`（取得できない場合は `statfs` の `MNT_LOCAL`）で行う。ローカルでないフォルダはストリームを作らない
- `FolderWatcher.update(folders:)` はローカルフォルダだけを受け取る。NAS/SMBフォルダを渡されても無視し、ログに「自動監視対象外」と出す
- サイドバーのフォルダ行に、自動監視の対象かどうかをhelpで表示する（NASは「手動再スキャン」）。行の見た目は変えない
- `FSEventStreamCreate` の設定：
  - `sinceWhen = kFSEventStreamEventIdSinceNow`
  - `latency = 1.0`
  - flags = `kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot`
- ストリームは専用の `DispatchQueue` で動かし、コールバックから `onEvents(folderID, events: [FolderWatchEvent])` を呼ぶ。`FolderWatchEvent` はパスとそのイベントフラグを1組で持つ（FSEventsはパスごとにフラグが異なるため）
- `FolderWatcher.update(folders:)` で追加・削除されたローカルフォルダのストリームを開始・停止する。到達不能なフォルダは開始しない
- `FolderWatcher.stop()` で全ストリームを停止する。`deinit` でも呼ぶ

### 9.2 デバウンスと合流

`FolderWatchScheduler`（`@MainActor`）がイベントをフォルダ単位でまとめる。

- 最初のイベントから2秒待つ。追加イベントが来たら待ち直す
- ただし最初のイベントから10秒経ったら、イベントが続いていても発火する
- 発火時に `onScanRequested(folderID)` を1回だけ呼ぶ
- スキャン中に発火したら、そのフォルダを「保留」にし、現在のスキャン完了後に1回だけ呼ぶ
- 同じフォルダの保留は1つに集約する
- テスト用に `sleep` クロージャを注入できるようにし、フェイククロックで検証する

### 9.3 イベントの取捨選択

- パスが画像拡張子（`ScanRules.supportedExtensions`）を持つ
- またはディレクトリの作成・削除・名前変更（`ItemIsDir`）
- または `RootChanged` / `MustScanSubDirs` / `UserDropped` / `KernelDropped` / `EventIdsWrapped`
- 上記以外（`.DS_Store`、隠しファイル、画像以外の通常ファイル）は無視する
- イベントのパスはNFCに正規化してからDBの `path` と比較する（SPEC §6.2）
- 取捨選択は `FolderWatchScheduler.shouldScan(events:)` の純粋関数に切り出してテストする

### 9.4 スキャンとの統合

- FSEventsの発火は `LibraryStore.applyFolderChanges(folderID:changeSet:)` を呼ぶ。既存の `startScan` のキューに合流する
- 同じフォルダがすでにスキャン中・キュー済みなら追加しない（既存の `queuedFolders` の重複チェックを使う）
- `FolderChangeSet` は「走査するファイル」「走査するディレクトリ」「missingにするパス」「全体走査が必要か」を持つ
- 同じディレクトリ配下のファイルイベントとディレクトリイベントが重なる場合は、ディレクトリ走査にまとめ、ファイルの二重走査を避ける
- 個別ファイルの作成・変更：そのファイルだけハッシュ・メタデータ抽出・INSERT/UPDATEする。missing判定はしない
- ディレクトリの作成・変更：そのディレクトリ配下を再帰走査する。missingはそのディレクトリ配下だけを対象にする
- ファイル／ディレクトリの削除・名前変更：旧パスが存在しないことを確認し、そのファイルまたは配下の `image_files` をmissingにする。名前変更の新パスは個別ファイル／ディレクトリ走査で拾い、`coalesceMoves` で移動として統合する
- フォルダのルート自体のイベント、取りこぼしフラグ、閾値超過時はフォルダ全体を走査する
- 全体走査は最短30秒間隔に制限する。30秒の間に来た変更は**捨てずに保留**し、間隔が明けたら保留分をまとめて1回実行する。手動再スキャンは制限しない
- 全体走査の待機中も、個別ファイル／サブディレクトリの差分走査は通常どおり行う（全体走査だけを待たせる）
- 走査では未変更ファイルのハッシュを再計算しない。新規・変更ファイルだけハッシュとメタデータ抽出を行う
- 部分走査では `folders.last_scanned_at` を更新しない（全体走査の日時を意味させる）。部分走査の成否はログと `last_scan_error` に残さない
- 走査完了後、件数・タグ・コレクション件数・検索結果を既存の処理で更新する
- `metadata_state = 0` が残っていれば、バックフィルを再開する
- フォルダが削除・登録解除されたら、そのストリームを停止し、保留も捨てる
- ローカルフォルダが未到達になったら `FSEventStreamStart` が失敗してもクラッシュしない。ログを出し、到達可能になったら再試行する
- NAS/SMBフォルダは監視しない。未到達・切断時も `FolderWatcher` は関与しない
- 起動時の自動スキャンは行わない（M2の決定を維持）。FSEventsは起動後にローカルフォルダだけ開始する

### 9.5 ScanScope

`Scanner/ScanScope.swift` を追加し、`ScanCoordinator` を3つの範囲に対応させる。

```swift
enum ScanScope: Sendable, Equatable {
    case folder(String)          // 登録フォルダ全体。missingは全体で判定
    case directory(String)       // サブディレクトリ配下。missingは配下だけで判定
    case files([String])         // 個別ファイル。missing判定なし
}
```

- `.folder` はM2からの既存動作。`scan(folder:)` は `.folder(folder.path)` のラッパーにする
- `.directory` は `fetchFiles(folderID:underPath:)` で範囲内の既存行だけを取得し、`FolderWalker` でそのディレクトリを再帰走査する。missingは範囲内だけで判定する
- `.files` は `fetchFiles(folderID:paths:)` でパス一致の既存行だけを取得し、各ファイルをハッシュ・メタデータ抽出してINSERT/UPDATEする。missingは判定しない
- `.files` でも新規ファイルのIDを集め、走査後に `coalesceMoves` へ渡す
- パスの範囲検索は `path >= prefix + "/"` かつ `path < prefix + "0"` のような範囲で行う。`LIKE` の前方一致に頼らない
- 部分走査の `ScanSummary` にスコープ情報を足し、進捗表示とログで「自動更新」であることが分かるようにする
- 部分走査中に列挙エラー・キャンセルが起きたら、そのスコープのmissing判定は行わない

### 9.6 ログと計測

- 新しい signpost：`scan.fsevents`（イベント受信からスキャン要求まで）、`scan.auto`（自動スキャン本体）
- ログにはフォルダID、イベント数、デバウンス時間、スキャン開始理由、スコープ種別、自動監視対象外のフォルダIDを出す。個人パスは出さない
- 目標：イベント発生からスキャン開始までp95 3秒以内（2秒デバウンス＋1秒待ち）。1ファイル変更の差分走査はp95 1秒以内。全体走査のフォールバックは1,000ファイルでローカルSSD 2秒以内
- 全体走査の30秒待機中に来た変更が、保留として間隔明けに実行されることをログで確認する
- NAS/SMBフォルダは自動監視しない。手動再スキャンのみ

### 9.7 テスト

- デバウンス：1イベントで2秒後に1回、連続イベントで待ち直し、10秒で必ず発火
- 合流：同じフォルダの複数イベントで1回だけ
- スキャン中の保留：スキャン完了後に1回だけ
- 全体走査の30秒待機：待機中の変更が捨てられず、間隔明けに1回実行される
- パス取捨選択：画像、ディレクトリ、無関係ファイル、ルート変更フラグ
- ローカル判定：ローカルフォルダは監視、NAS/SMB相当の非ローカルは監視しない（`volumeIsLocal` を注入してテスト）
- フォルダ追加・削除でストリームが増減する（FSEventsをモック可能な薄いラッパーにする）
- 実FSEventsの統合確認はローカルフォルダでGUIに行い、自動テストではスケジューラ・取捨選択・ローカル判定を検証する

## 10. モジュール構成

```
Metadata/     PNGTextChunkReader、A1111ParametersParser、ParsedMetadata、
              ImageMetadataRecord、MetadataBackfillCoordinator
Database/     Migrations v3、MetadataQueries、SearchQueries、LibraryQuery、
              FTSQueryBuilder
Library/      LibraryStore（検索・ターゲット・フィードバック）、LibraryService、
              TargetCollectionSettings、TransientFeedback
Scanner/      FolderWatcher（ローカルフォルダのみ）、FolderWatchScheduler、
              ScanScope、ScanCoordinator（メタデータ抽出・部分走査）
Views/        SearchField、FilterPopover、MetadataInspectorSection、
              TargetCollectionMenu、FeedbackOverlay、LibraryGridView、ViewerWindow
App/          ⌘Fコマンド、環境注入
Tests/        パーサ、PNGチャンク、マイグレーション、検索、FTS、バックフィル、
              ターゲット、FSEventsスケジューラ
Tools/        library-benchmark（--metadata、--search）
```

依存はM2・M3と同じ `Views → Library → Database`、`Views → Thumbnail/ImageCache`。`Metadata/` のパーサとPNGリーダーはSwiftUI・DBに依存させない。`Database/` はSwiftUIに依存させない。`Scanner/` は `Metadata/` と `Database/` に依存してよい。

## 11. 段階分け

各段階は「動くものが残る」単位。前段の完了条件を満たしてから次へ進む。各段階の終わりに `xcodegen generate` → `xcodebuild build` → `xcodebuild test` を通し、コミットする。

### M4-1：メタデータパーサとPNGチャンク

成果物：

- `PNGTextChunkReader`（tEXt / iTXt / zTXt、zlib展開、サイズ上限）
- `A1111ParametersParser`（プロンプト・Negative・Seed・モデル・サンプラー・Steps・CFG・LoRA）
- `ParsedMetadata` / `LoraEntry` / `MetadataParserVersion`
- テスト用のPNGチャンク挿入ヘルパー
- SPEC §10.3の5件＋境界ケースの単体テスト

完了条件：

- フィクスチャ5件が期待値どおりにパースされる
- 壊れたパラメータ行でクラッシュせず、`raw_parameters` だけが残る
- 引用符内のカンマ、複数行プロンプト、CRLF、Seedの範囲外を扱える
- tEXt / iTXt / zTXt の `parameters` を読み取れる
- PNG以外・壊れたチャンク・巨大チャンクでクラッシュしない
- DB・UIはまだ変更しない
- パーサ単体の処理時間を計測し、4KBでp95 2ms以内を確認する

テスト：

- §6.3の全ケース
- LoRAのマージ、重複名、重みなし、重み0
- Negative prompt が複数ある場合、パラメータ行が複数行に折り返される場合
- UTF-8 / Latin-1のtEXt
- zlib展開失敗、非対応圧縮方式

### M4-2：DB v3・走査統合・バックフィル

成果物：

- `Migrations` v3（メタデータ列、運用列、索引、FTS、トリガー、rebuild）
- `DatabaseBackup` の一般化と `Migrations.v2OnlyMigrator`
- `ImageRecord` / `ImageMetadataRecord` / `MetadataQueries`
- `ScanFileInsert.metadata`、`ScanCoordinator` のPNGメタデータ抽出
- `LibraryDatabase.insertImage` / `applyUpdate` のメタデータ保存
- `MetadataBackfillCoordinator` とサイドバーの進捗表示
- `MadobeBench --metadata`（v2 DBの作成、移行、バックフィル、抽出時間）。`--create-v2`（v2スキーマのDB作成）、`--seed-metadata`（検索計測用に既存画像へ決定的なメタデータを直接書き込む）を追加する
- マイグレーション・バックフィル・走査のテスト

完了条件：

- v2 DBを開くとバックアップが作られ、v3が適用される。件数・評価・タグ・コレクションが変わらない
- 新規PNGの走査で、メタデータが `images` に入る
- `parameters` のないPNGは `metadata_state = 2`、PNG以外も2になる
- 壊れたPNGは3になり、他は処理を続ける
- 21,622枚のv2 DBで、v3移行がバックアップを除いて1秒以内（目標）
- 既存21,622枚のバックフィルが起動をブロックせず、進捗が出る。途中終了後に再開する
- FTSトリガーにより、メタデータ更新後に `images_fts` が検索できる
- `MadobeBench --metadata` で移行・バックフィルの実測値が出る

テスト：

- v2→v3のバックアップ作成、バックアップ失敗時の移行中止
- v3の再適用が冪等
- 既存行の `metadata_state = 0`、新規行の1/2/3
- メタデータ更新でFTSが更新される
- バックフィルの中断・再開、到達不能フォルダのスキップ
- `metadata_parser_version` の再キュー
- 走査の新規・変更・重複内容でメタデータが失われない

### M4-3：検索・絞り込み・メタデータ表示

成果物：

- `LibraryQuery`、`FTSQueryBuilder`、`SearchQueries`
- `fetchItems(query:sort:)` / `fetchCount(query:)`
- ツールバーの検索欄、絞り込みポップオーバー、結果件数、空状態
- `⌘F` のフォーカス
- `InspectorView` の生成メタデータセクション
- `ViewerWindow` のSeed・モデル等の表示
- 検索・FTS・フィルタ・表示の単体テスト
- `MadobeBench --search`（プロンプト語・モデル・Seed・LoRA・★の固定クエリを実行し、p50/p95を出す）

完了条件：

- プロンプトの語で検索でき、Negative promptも対象になる
- モデル・Seed・LoRA・最低★で絞り込める
- サイドバーのフォルダ／タグ／コレクション／お気に入りと併用できる
- コレクション内検索でも手動順が維持される
- 検索結果0件で空状態が出る
- `⌘F` で検索欄にフォーカスする。ビューアからもメインウィンドウに移る
- インスペクタにプロンプト・Negative・Seed・モデル・サンプラー・Steps・CFG・LoRA・raw全文が出る
- メタデータなし・未処理でもクラッシュしない
- 21,622枚で検索p95 150ms以内、代表的な1語で50ms以内（目標）

テスト：

- FTSQueryBuilderのエスケープ（引用符、`*`、OR、NEAR、日本語、空、長すぎる入力）
- FTS検索、モデル、Seed、LoRA、★の単独・組み合わせ
- コレクション＋検索＋手動順
- 件数が一覧と一致する
- 不正なSeed入力、存在しないモデル、壊れたJSONのLoRA
- 検索条件変更で選択が消え、スライドショーが止まる
- インスペクタのメタデータ取得とキャッシュ

### M4-4：ターゲットコレクションとCキー即追加

成果物：

- `TargetCollectionSettings`（UserDefaults、検証、削除時の解除）
- サイドバーのコンテキストメニューと目印
- グリッド／ビューアの `C` 即追加、フォールバックのシート
- `TransientFeedback` とメイン／ビューア／フルスクリーンの表示
- 追加結果の文言、件数更新、現在コレクションの再読込
- 単体テスト（状態、追加結果、フィードバック、文言）

完了条件：

- 右クリックで追加先を設定でき、行に目印が出る。再起動後も残る
- ターゲット設定時、グリッドの1枚／複数枚とビューアの現在画像を `C` で追加できる
- 追加順は表示順。重複は増えず、追加・スキップの件数が出る
- ターゲット未設定時は従来のシートが開く
- ターゲットのコレクションを削除すると解除され、次の `C` はシートになる
- ターゲットが現在のコレクションなら、追加後にグリッドへ出る
- フルスクリーンでも追加でき、結果がHUDで分かる
- テキスト入力中の `C` は入力になる

テスト：

- ターゲットの保存・復元・無効IDの解除
- コレクション削除時の解除
- 1枚／複数枚／全部重複／一部重複の結果
- 表示順の追加
- フォールバックの判定（純粋関数）
- フィードバックの文言と世代管理

### M4-5：FSEvents自動差分スキャン（ローカルフォルダ）

成果物：

- `FolderWatcher`（FSEventStreamのラッパー。ローカルフォルダだけを監視）
- ローカル判定（`volumeIsLocal` / `statfs`）と、NAS/SMBを監視対象外にする分岐
- `FolderWatchScheduler`（2秒デバウンス、10秒上限、合流、保留、`FolderChangeSet` の組み立て）
- 全体走査の30秒間隔と、待機中の変更を保留して間隔明けに実行する仕組み
- `ScanScope` と `ScanCoordinator` の部分走査（フォルダ全体／サブディレクトリ／個別ファイル）
- `LibraryDatabase` のパス指定取得とmissing更新
- `LibraryStore` への統合（開始・停止・到達性・キュー・部分走査）
- `scan.fsevents` / `scan.auto` のsignpostとログ
- スケジューラ・取捨選択・ローカル判定・部分走査の単体テスト

完了条件：

- ローカルフォルダに画像を追加すると、2秒程度でそのファイルだけが走査され、グリッドに出る
- 画像の削除・名前変更でmissing・移動の扱いが正しく更新される
- サブディレクトリの追加・移動では、その配下だけが走査される
- 連続イベントでスキャンが乱発されない
- スキャン中のイベントは完了後に1回だけ処理される
- 全体走査の30秒待機中に来た変更が捨てられず、間隔明けに1回実行される
- NAS/SMBフォルダは監視されず、自動スキャンが走らない。手動再スキャンは使える
- ローカルフォルダの未到達でクラッシュせず、復帰後に監視が再開する
- 手動再スキャンと競合しない
- イベントからスキャン開始までp95 3秒以内（目標）
- 1ファイル変更の差分走査がp95 1秒以内（目標）
- 全体走査のフォールバックが1,000ファイルでローカルSSD 2秒以内（目標）

テスト：

- デバウンス、10秒上限、合流、保留、フォルダ削除
- 全体走査の30秒待機：待機中の変更が保留され、間隔明けに1回実行される
- パス取捨選択（画像、ディレクトリ、無関係ファイル、ルート変更）
- ローカル判定（ローカルは監視、NAS/SMB相当は監視しない）
- `FolderChangeSet` の組み立て（作成・変更・削除・名前変更・閾値超過・取りこぼし）
- `.files` のINSERT/UPDATE、`.directory` の配下missing、`.folder` の全体missing
- 削除パスが実在する場合にmissingにしない
- 名前変更の旧パスmissing＋新パス登録が `coalesceMoves` で移動になる
- 部分走査で `folders.last_scanned_at` を更新しない
- ストリームの追加・削除（モック）
- 手動スキャン中のイベント
- 到達不能なローカルフォルダの開始スキップ

### M4-6：受け入れ計測・仕上げ

成果物：

- `docs/MEASURE-M4.md`：v2→v3移行、バックフィル、パーサ、検索、FSEvents、ターゲット、M3回帰
- M3の主要数値の再計測（フィルタ、ビューアp95、グリッド、スライドショー）
- GUIでの通し確認（検索→絞り込み→インスペクタ→ターゲット設定→C追加→ローカルフォルダのFSEvents、NASの手動再スキャン）
- `docs/PLAN-M4.md` の進捗更新
- 不要になったコード・コメントの整理。`LegacyThumbnailKey` は実M1キャッシュ確認まで残す

完了条件：

- §13の目標を計測し、結果と未確認項目を記録
- 失敗項目は原因と対応を記録し、M4受け入れ可否を人が判断
- M4の非目標（ComfyUI解析、JPEGメタデータ、関連度順等）が入っていない
- docsに個人パス・共有名・ホスト名を書いていない
- 既存92件＋M4追加テストがすべて通る
- 21,622枚のv2 DBからv3へ移行し、バックアップから復元できることを確認

## 12. 実装順序と依存

```
M4-1 メタデータパーサとPNGチャンク
  └→ M4-2 DB v3・走査統合・バックフィル
       └→ M4-3 検索・絞り込み・メタデータ表示
            └→ M4-4 ターゲットコレクションとCキー
                 └→ M4-5 FSEvents自動差分スキャン（ローカルフォルダ）
                      └→ M4-6 受け入れ計測・仕上げ
```

順序の理由：

1. **パーサを先に固める**。DBやUIから切り離して、SPEC §10.3のフィクスチャと境界ケースを通す
2. **DBとバックフィルを次に**。検索・インスペクタ・FSEventsはすべて「メタデータがDBにある」前提に立つ
3. **検索と表示を先に**。ターゲット追加は既存のコレクションAPIだけで作れるが、M4の中心は検索・メタデータなので先に通す
4. **ターゲットは独立して小さい**。M3のコレクションAPIを再利用し、UIと状態だけを足す
5. **FSEventsは最後**。自動スキャンはメタデータ抽出とバックフィルを呼ぶため、それらが安定してから入れる
6. **計測は最後に通し**。ただし各段階でパーサ・移行・検索の数値を取り、悪化を早く見つける

## 13. 受け入れ計測

### 13.1 目標値

| 項目 | 目標 | 備考 |
| --- | --- | --- |
| パーサ（4KB） | p95 2ms以内 | CPU時間 |
| PNGチャンク読み取り（ローカルSSD、1枚） | p95 10ms以内 | IDATスキップ込み |
| v2→v3移行（21,622枚） | 1秒以内（バックアップ除く） | 列追加・索引・FTS作成 |
| バックフィル（21,622枚、ローカルSSD） | 60秒以内 | 読み取り＋DB更新＋FTS |
| バックフィル中の起動 | 一覧表示をブロックしない | 起動後すぐ操作可能 |
| FTS検索（21,622枚） | p95 150ms以内 | 並び替え込み |
| 代表的な1語検索 | p95 50ms以内 | プロンプト1語 |
| モデル候補取得 | p95 100ms以内 | DISTINCT |
| 検索入力から一覧更新 | 1秒以内 | 250msデバウンス込み |
| モデル／Seed／LoRA／★の組み合わせ | p95 150ms以内 | インデックス利用 |
| FSEvents発火からスキャン開始 | p95 3秒以内 | 2秒デバウンス＋1秒。ローカルフォルダのみ |
| 1ファイル変更の差分走査 | p95 1秒以内 | ローカルSSD |
| サブディレクトリ変更の差分走査（100ファイル） | p95 2秒以内 | ローカルSSD |
| 全体走査フォールバック（1,000ファイル） | 2秒以内 | ローカルSSD |
| 全体走査の30秒待機 | 待機中の変更を保留し、間隔明けに1回実行 | 取りこぼしなし |
| 自動監視の対象 | ローカルボリューム上のフォルダのみ | NAS/SMBは手動再スキャン |
| ターゲットへの100枚追加 | 200ms以内 | M3のDnD追加と同じ |
| `C` のフィードバック表示 | 100ms以内 | 追加完了後 |
| メタデータ保持のメモリ増 | 50MB以内 | プロンプトをグリッドに載せない |
| M3回帰：21,622枚の絞り込み | p95 150ms以内 | M3の70.9msを悪化させない |
| M3回帰：ビューア送り | p95 50ms以内 | M3の7.2ms（ローカル） |
| M3回帰：10,000枚グリッド | 体感で引っ掛かりなし | Hitch Timeも記録 |
| オフライン | 検索・バックフィル・ローカル監視でクラッシュしない | 未到達分は後回し。NASは自動監視しない |

数値は3回の中央値を基本とする。1回しか取れない項目はその旨を記録する。NAS上の数値は別に記録し、ローカルの目標と混ぜない。

### 13.2 手順

1. テスト用のデータルートとキャッシュルートを分離し、クリーンな状態から始める
2. M3ブランチのビルドで21,622枚のv2 DBを作る（または既存のM3 DBをコピーする）
3. M4ビルドでそのDBを開き、バックアップが作られ、v3が適用されること、件数が変わらないことを確認する
4. `MadobeBench --metadata` で移行・バックフィルの時間を測る
5. GUIで検索語を入力し、`search.query` のp50/p95/maxを出す
6. モデル・Seed・LoRA・★の条件を単独・組み合わせで適用し、件数と時間を記録する
7. インスペクタでプロンプト・Negative・raw全文が表示されることを確認する
8. ターゲットを設定し、1枚・複数枚・重複を `C` で追加し、フィードバックを確認する
9. コレクションを削除してターゲットが解除されることを確認する
10. ローカルフォルダに画像を追加・削除・名前変更し、FSEventsからスキャンが始まるまでの時間を測る。全体走査の30秒待機中に変更を入れ、保留されて間隔明けに実行されることを確認する
11. NASフォルダが自動監視されず、手動再スキャンで更新できることを確認する。NASを外した状態で検索・バックフィルがクラッシュしないことも確認する
12. InstrumentsのAllocations／VM Trackerで、バックフィル中と検索中のメモリを確認する
13. バックアップファイルを別の場所にコピーし、アプリで開いて復元できることを確認する
14. M3の回帰（21,622枚の絞り込み、ビューアp95、10,000枚グリッド）を再計測する

### 13.3 受け入れテスト表

| # | 操作 | 期待 |
| --- | --- | --- |
| 1 | フィクスチャ5件のパーサテスト | すべて期待値どおり。壊れた入力はrawのみ |
| 2 | PNGのtEXt/iTXt/zTXt | `parameters` を読み取れる |
| 3 | v2 DBをM4で開く | バックアップ作成後にv3適用。件数が変わらない |
| 4 | 既存画像のバックフィル | 起動を待たせず進み、再起動後に再開する |
| 5 | 新規PNGの走査 | メタデータがDBに入り、検索できる |
| 6 | プロンプト検索 | 語でヒットし、Negativeも対象 |
| 7 | モデル絞り込み | 完全一致で絞れる |
| 8 | Seed絞り込み | 数値の完全一致で絞れる |
| 9 | LoRA絞り込み | 名前の部分一致で絞れる |
| 10 | ★絞り込み | 最低★とサイドバーの★4以上が併用できる |
| 11 | コレクション内検索 | 手動順を保ったまま検索できる |
| 12 | 検索結果0件 | 空状態とクリアが出る |
| 13 | ⌘F | 検索欄にフォーカス。ビューアからもメインへ |
| 14 | インスペクタ | プロンプト・Negative・Seed・モデル・LoRA・rawが出る |
| 15 | ターゲット設定 | 右クリックで設定でき、行に目印。再起動後も残る |
| 16 | ターゲットへ1枚 `C` | 追加され、フィードバックが出る |
| 17 | ターゲットへ複数枚 `C` | 表示順で追加。重複はスキップ |
| 18 | 追加済み画像で `C` | 「追加済み」の表示。件数は増えない |
| 19 | ターゲット未設定で `C` | 従来の選択シートが開く |
| 20 | ターゲットのコレクションを削除 | 追加先が解除される |
| 21 | フルスクリーンで `C` | 追加され、HUDが出る |
| 22 | ローカルフォルダに画像を追加 | 2秒程度で自動スキャン。グリッドに出る |
| 23 | ローカルフォルダの画像を削除 | 自動スキャンでmissingになる |
| 24 | 連続したファイル変更 | スキャンが乱発されない |
| 25 | 全体走査の30秒待機中に変更 | 変更が保留され、間隔明けに実行される |
| 26 | NAS/SMBフォルダ | 自動監視されない。手動再スキャンで更新できる |
| 27 | NAS切断 | 検索・バックフィルがクラッシュしない。自動監視の対象外 |
| 28 | 手動再スキャン | 自動スキャンと競合せず1回ずつ動く |
| 29 | 21,622枚の回帰 | M3の目標を悪化させない |
| 30 | バックアップから復元 | v3の内容で開ける |

### 13.4 実行コマンド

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

MADOBE_DATA_ROOT=/tmp/madobe-m4-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m4-cache \
  .build/Build/Products/Release/MadobeBench --metadata --search /path/to/folder

# v2 DBを作ってから移行だけを測る場合（画像行のみ。バックフィル対象のファイル行はない）
MADOBE_DATA_ROOT=/tmp/madobe-m4-v2-db \
  .build/Build/Products/Release/MadobeBench --create-v2 --seed-images 21622
MADOBE_DATA_ROOT=/tmp/madobe-m4-v2-db \
  .build/Build/Products/Release/MadobeBench --metadata

# 検索クエリの時間だけを測る場合（実ファイルなしでメタデータを直接入れる）
MADOBE_DATA_ROOT=/tmp/madobe-m4-v2-db \
  .build/Build/Products/Release/MadobeBench --seed-metadata 21622
MADOBE_DATA_ROOT=/tmp/madobe-m4-v2-db \
  .build/Build/Products/Release/MadobeBench --search
```

バックフィルの時間は、M3のビルドで実フォルダを走査して作ったv2 DB（`image_files` あり）をM4で開いて測る。合成画像だけで測る場合は、`--seed-metadata` ではなく実PNGを置いたフォルダを走査する。

性能ログ：

```sh
MADOBE_PERF=1 <Madobe.app>/Contents/MacOS/Madobe
log stream --style compact \
  --predicate 'subsystem == "net.wizard-limit.madobe" AND category == "performance"' \
  --level info | tee /tmp/madobe-m4-perf.log
```

### 13.5 signpost

| signpost | 意味 |
| --- | --- |
| `metadata.parse` | 1ファイル分のパラメータ解析 |
| `metadata.backfill` | バックフィルの1バッチ |
| `search.query` | 検索付き一覧の取得 |
| `search.models` | モデル候補の取得 |
| `collection.targetAdd` | ターゲットへの追加 |
| `scan.fsevents` | イベントからスキャン要求まで |
| `scan.auto` | 自動スキャン本体 |

既存の `library.open`、`library.query`、`viewer.navigation`、`thumbnail.load`、`image.downsample`、`image.fullDecode`、`collection.query` 等は継続する。

## 14. リスクと対応

| リスク | 影響 | 対応 |
| --- | --- | --- |
| PNGのチャンク形式・文字コードが実データで揺れる | メタデータが取れない | tEXt/iTXt/zTXt、UTF-8/Latin-1、圧縮の有無をテスト。取れない場合は `raw_parameters` だけでも残す |
| zlib展開の失敗・過大チャンク | クラッシュ・メモリ圧迫 | 16MB上限、展開失敗は3。長さの範囲チェックを必ず行う |
| パーサが引用符内のカンマで壊れる | モデル名・LoRA名が切れる | 引用符を考慮した分割。崩れた場合は直前の値に戻す。フィクスチャを厚くする |
| Seedが64bitを超える | 保存できない | Int64に収まらない場合はNULL。rawに残す。検索対象外であることを明示 |
| バックフィルがNASで遅い | 完了まで検索できない画像が残る | 起動をブロックしない。バッチ・低優先度・進捗表示。到達不能は後回し |
| メタデータ抽出でPNGをもう一度読む | 初回走査が遅くなる | ローカルで計測する。NASで支配的なら、ハッシュ計算とチャンク読み取りを同じファイルハンドルにまとめる、または走査後のバックフィルへ回す |
| バックフィルとスキャンのI/O競合 | 両方が遅くなる | スキャン中はバックフィルを止める。再開はスキャン完了後 |
| プロンプトを全件メモリに載せる | RSS増・グリッドが重い | `LibraryItem` に本文を入れない。選択時に遅延取得。キャッシュは50件 |
| FTSトリガーの不整合 | 検索結果が欠ける | v3でrebuild。INSERT/UPDATE/DELETEのトリガーをテスト。メタデータ更新後に検索できることを確認 |
| FTSクエリの構文エラー | 検索が失敗する | `FTSQueryBuilder` で引用符エスケープ。生入力をMATCHに渡さない。異常系テスト |
| 日本語の途中一致が効かない | 日本語プロンプトの検索が限定的 | unicode61の制約として記録。必要ならM5でtrigramを検討。まず実データで確認 |
| `json_each` が壊れたJSONで失敗 | 一覧クエリ全体が失敗 | `json_valid` を必須にする。パーサは常に正しいJSONを書く |
| モデル候補が多すぎる | メニューが使いにくい | 候補は最大500件、表示は50件。入力で絞れるようにする |
| 検索中の選択・スライドショー | 意図しない停止・選択 | 条件変更で選択をクリアし、スライドショーを停止する。テストする |
| `⌘F` がビューアで効かない | SPEC未達 | グローバルコマンドでメインウィンドウを前面に出し、フォーカス要求を送る。GUIで確認 |
| ターゲットIDが削除済み | 追加できない | 起動時・コレクション変更時に検証して解除。削除時に即解除 |
| `C` がテキスト入力に取られる | タグ入力中に追加される | 既存のfirst responder判定を維持。GUIで確認 |
| フルスクリーンのHUDが「画像だけ」に反する | SPECとの不一致 | 1.5秒のHUDを例外としてSPEC §9.2へ追記済み（2026-11-04承認） |
| NAS/SMBが自動反映されない | 「壊れた」と誤解される | 仕様上の制約として、サイドバーのhelpとdocsに「手動再スキャン」と明記する |
| 全体走査の30秒待機中に変更が捨てられる | 自動走査の意味がなくなる | 待機中の `FolderChangeSet` を保持し、間隔明けに必ず1回実行する。テストで確認する |
| FSEventsのイベント嵐 | スキャンが乱発する | 2秒デバウンス＋10秒上限＋フォルダ単位の合流。スキャン中は保留1つ |
| 自動スキャンと手動スキャンの競合 | 二重走査・missing誤判定 | 既存の `queuedFolders` に合流。全体走査中は部分走査を別途走らせず、完了後にまとめる |
| 部分走査の範囲外をmissingにする | 画像が消えたように見える | `.files` はmissing判定をしない。`.directory` は配下だけを判定。削除は明示パス＋存在確認で行う |
| 名前変更で旧パスがmissingのまま残る | 移動が統合されない | 新パスを `.files` / `.directory` で走査し、`coalesceMoves` に渡す。テストで確認 |
| ローカルフォルダが未到達 | クラッシュ・監視停止 | 開始失敗をログだけにし、到達性復帰で再試行。NASは監視対象外 |
| v3移行のバックアップ漏れ | データ喪失 | `DatabaseBackup` を一般化し、v2→v3でも必ず取る。テストで確認 |
| バックアップ失敗 | 移行できない | 移行を中止し、DBパスとバックアップ先を表示。DBを自動削除しない |
| 既存テストのAPI変更 | 回帰 | `fetchItems(filter:sort:)` の互換ラッパーを残す。M4-2の時点で全テストを通す |
| `LegacyThumbnailKey` の削除を急ぐ | 実M1キャッシュの喪失 | M4では削除しない。実キャッシュの移行率が確認できるまで残す |

## 15. 前提・確認事項

実装前に決め切れないものは、実装中に数値を取って判断する。

- `metadata_state` と `metadata_parser_version` はSPEC §6.1へ追記済み（2026-11-04承認）
- フルスクリーン中の `C` フィードバックHUDは、1.5秒の例外としてSPEC §9.2へ追記済み（2026-11-04承認）
- 日本語プロンプトの検索はunicode61の範囲で進める（2026-11-04承認）。実データで不足が大きければM5でtrigramを検討する
- モデル絞り込みのUIは「入力＋候補メニュー」とする。モデル数が少ない場合はPickerにしてもよい
- LoRA絞り込みは部分一致とする。完全一致の方が使いやすい場合は実装時に変更する
- FSEventsの自動走査はローカルフォルダのみを対象とし、NAS/SMBは手動再スキャンとする（2026-11-04承認）
- FSEventsは変更されたファイル／サブディレクトリの差分走査を基本とし、取りこぼし・大量変更時だけ全体走査にフォールバックする
- 全体走査は最短30秒間隔。待機中の変更は保留し、間隔明けに必ず1回実行する（2026-11-04承認）
- 部分走査の閾値（200ファイル／20ディレクトリ）は仮置き。実測して調整する
- バックフィルの目標60秒はローカルSSDの値。NASは実測を記録し、目標を分ける
- `images_fts` のトークナイザは既定のunicode61。日本語の途中一致が必要になったら、trigramの追加FTSを検討する
- 検索結果の並びは既存の並びを維持する。関連度順が必要になったら、bm25の並びを追加する
- `⌘F` のビューアからのフォーカスは、メインウィンドウを前面に出す動作を含む。ウィンドウが複数ある場合の対象は、メインのライブラリウィンドウ1つとする
- ターゲットのフィードバック文言は、実装時にGUIで確認して調整する
- メタデータのバックフィルは起動直後に始める。初回起動が重い場合は、数秒待ってから開始する

## 16. 進捗

2026-11-04：M4-1完了。`PNGTextChunkReader`（tEXt / iTXt / zTXt、zlib展開、16MB上限）、`A1111ParametersParser`（プロンプト・Negative・Seed・モデル・サンプラー・Steps・CFG・LoRA、引用符内カンマ、複数行、CRLF、壊れた入力のraw保持）、`ParsedMetadata` / `LoraEntry` / `MetadataParserVersion` を追加。テスト用PNGチャンク挿入ヘルパーと単体テストを追加し、`xcodebuild test` で110件成功。4KB相当のパーサ処理をReleaseビルドで2,000回計測し、p50 0.055ms／p95 0.104ms／最大0.136ms（目標p95 2ms以内）。PNGチャンク読み取りの定量計測はM4-6で行う。

- [x] M4-1 メタデータパーサとPNGチャンク

2026-11-04：M4-2完了。v3マイグレーション（メタデータ列、`metadata_state` / `metadata_parser_version`、seed/model索引、`images_fts`、同期トリガー）、`DatabaseBackup` の未適用マイグレーション一般化（v2→v3でも `VACUUM INTO`）、走査時のPNGメタデータ抽出と保存、未処理画像のバックフィル（`MetadataBackfillEngine` / `MetadataBackfillCoordinator`、サイドバー進捗）、`MadobeBench --create-v2` / `--seed-metadata` / `--metadata` を追加。欠損ファイルを飛ばして後続を処理するカーソル付きバックフィルも追加。`xcodebuild test` で118件成功。21,622件の合成v2 DBをv3へ移行して38.9ms（バックアップ込み、Release）、合成メタデータ21,622件の投入を確認。実ファイルのバックフィル時間、実Forge PNGでの抽出は未確認。

- [x] M4-2 DB v3・走査統合・バックフィル

2026-11-04：M4-3完了。`LibraryQuery` と `FTSQueryBuilder`、検索付きの `fetchItems(query:sort:)` / `fetchCount(query:)`、モデル／Seed／LoRA／最低★の絞り込み、ツールバーの検索欄と条件ポップオーバー、⌘Fの検索フォーカス、インスペクタの生成メタデータ表示、ビューア下部のSeed・モデル・Steps・CFG表示、`MadobeBench --search` を追加。`xcodebuild test` で129件成功。21,622件の合成DB（Release）で、プロンプト検索79.3ms／54.0ms、モデル7.0ms、Seed 0.1ms、LoRA 25.6ms、★4以上21.8ms、複合5.7ms、モデル候補0.7ms。GUIの検索欄・条件ポップオーバー・インスペクタ表示・⌘Fは未確認。

- [x] M4-3 検索・絞り込み・メタデータ表示

2026-11-04：M4-4完了。`targetCollectionID` のUserDefaults保存と存在検証、サイドバーのコンテキストメニュー・目印、グリッド／ビューアの `C` 即追加、ターゲット未設定時の選択シートへのフォールバック、重複スキップ、追加結果のトランジェントフィードバック（メイン／ビューア／フルスクリーンHUD）、コレクション削除時の解除を追加。単体テスト6件を追加し、`xcodebuild test` で135件成功。GUIでの右クリック設定、目印、`C` 追加、フィードバック表示、フルスクリーンHUDは未確認。ビューアの緑ボタンがズーム（+）になる報告を受け、`NSWindow.collectionBehavior` の再適用（表示直後の遅延再設定、キー／メイン復帰時）を追加。さらに、ビューアを閉じて開き直すと最大化できなくなる報告を受け、ビューアウィンドウがキー／メインになるたびに設定する `ViewerWindowConfigurator` を追加。GUI確認済み、push済み（2026-11-04）。

- [x] M4-4 ターゲットコレクションとCキー即追加

2026-11-04：M4-5完了。`FolderWatcher`（ローカルボリューム判定、SMB除外）、`FolderWatchScheduler`（2秒デバウンス、10秒上限、全体走査30秒間隔と待機中の変更保持）、`FolderWatchClassifier`、`ScanScope`（フォルダ全体／サブディレクトリ／個別ファイル）、`ScanCoordinator` の部分走査、パス指定の取得とmissing更新、`LibraryStore` の自動走査キュー、サイドバーの自動更新表示を追加。`scan.auto` のsignpostとログも追加。`xcodebuild test` で146件成功。実FSEventsでのローカルフォルダ監視、NASが監視対象外であること、GUIの自動反映は未確認。pushはユーザー確認待ち。

- [x] M4-5 FSEvents自動差分スキャン（ローカルフォルダ）

2026-11-04：M4-6完了。`docs/MEASURE-M4.md` にパーサ、v2→v3移行、21,622件バックフィル、検索・絞り込み、M3フィルタ回帰、FSEventsの単体計測、受け入れ判定と未確認項目を記録。21,622件の実PNGバックフィルは1,144.9ms、v3移行はバックアップ込み41.4ms、検索は最大79.3ms、M3「すべて」は79.6ms。実FSEvents、実NAS、GUI最終通し、メモリ、ビューア送り、10,000枚グリッド、スライドショー間隔は未確認として残した。`xcodebuild test` で146件成功。pushはユーザー確認待ち。

- [x] M4-6 受け入れ計測・仕上げ
