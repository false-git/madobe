# M5 実装プラン：状態定義の修正と日常操作の改善

- 対象SPEC：`docs/SPEC.md` v0.1（§3 設計原則、§6 データモデル、§7 走査、§8 サムネイルと表示、§9.1 メインウィンドウ、§9.2 ビューア、§9.5 Finderに表示、§9.6 実体なしのパージ、§12 M5）
- 前提：M4完了・mainへマージ済み（2026-11-04）。`M5` ブランチを作成済み。作業ツリーには未追跡の `spec-m5.md` と `release.sh` がある
- 参考：`docs/PLAN-M2.md`（DB・走査）、`docs/PLAN-M3.md`（コレクション・設定）、`docs/PLAN-M4.md`（メタデータ・検索・FSEvents）、`docs/MEASURE-M4.md`（M4の実測と未確認項目）
- 作成日：2026-11-05
- 状態：計画（2026-11-05 承認済み、M5-1〜M5-6完了、GUI確認待ち）

## 1. ゴールと受け入れ

M5では、M2以降の「フォルダ登録解除で配下のファイルを missing にする」実装を改め、missing を「正常に完了した走査で確認された不在」に限定する。その上で、利用中に困っている3点（並び順の方向、Finder連携、実体なしの後片付け）と、ビューアで実体が無いことを確認したときの即時 missing 化を追加する。

M5の受け入れ（SPEC §12 M5）：

1. フォルダを登録解除しても、その画像は「すべて」に残り、「実体なし」に入らず、サムネイルが表示され、ビューアで開ける
2. 登録中フォルダの実ファイルを削除して再スキャンすると、その画像だけが「実体なし」になる
3. NAS未マウントの状態では、いかなる画像も新たに「実体なし」にならない
4. M5初回起動後、過去に登録解除で missing 化した画像のうち、ファイルが実在するものは「実体なし」から外れている
5. 追加日時・ファイル日時で、古い順に並べ替えられる
6. 「Finderに表示」で、単一パスは直接、複数パスはサブメニューから個別／すべてを選んで表示できる
7. パージで「実体なし」だけがDBとサムネイルキャッシュから消え、実体のある画像の評価・タグ・コレクション（位置詰め後）が無事である。到達できないフォルダ由来の対象は安全弁で除外される
8. ビューアで実体のない画像を開くと、登録フォルダのルートが到達可能な場合だけ「実体なし」へ移る。NAS未マウント時は移らない

非機能の受け入れ：

- v3の既存DBはv4へ自動移行し、移行前にバックアップが作られる。画像・★・タグ・お気に入り・コレクションは失われない
- 既存データの修復とパージ候補の確認はバックグラウンドで行い、起動・グリッド・ビューア・スライドショーをブロックしない
- ビューア起点のmissing確認は、ファイル存在確認だけをバックグラウンドで行い、デコード処理を止めない
- フォルダ登録解除後も、既存のサムネイルディスクキャッシュは再生成しない
- 21,622枚DBで、M4の検索・絞り込み・一覧表示の目標を悪化させない
- 新しい依存ライブラリを追加しない（GRDB 7.12.0のみ）
- パージは元ファイルを削除しない。取り消しは提供しない（確認ダイアログで明記する）

## 2. このプランで決めたこと

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| スキーマ | マイグレーション `v4` を追加。v1〜v3は凍結し、変更しない | SPEC §6.2、既存のマイグレーション方針 |
| v4の内容 | 内部管理用の `app_state(key TEXT PRIMARY KEY, value TEXT NOT NULL)` を追加するだけ。既存テーブルは変更しない | 一度だけ行う修復の完了記録に必要。ユーザー向けデータを持たない |
| `is_missing` の定義 | 「正常に完了した走査で、そのパスに実ファイルが無いことを確認できた」場合だけ1。未到達・未確認では変更しない | SPEC §6.2、spec-m5 §1 |
| 立てる主体 | フォルダ走査の差分確定、FSEventsの削除イベントによる部分走査、ビューアの読み込み失敗時の再確認（§7.5） | SPEC §7、PLAN-M4 §9 |
| 消す主体 | 走査で実在を確認したとき | SPEC §7 |
| ビューア起点のmissing | ビューアが読み込みに失敗したとき、登録フォルダのルートが到達可能で、対象パスに実ファイルが無ければ missing にする | 利用中に実体の消失へ即時追従する。SPEC §7.2 |
| 親フォルダ欠落 | 登録フォルダのルートが到達可能なら、親フォルダが無くても missing にする | サブフォルダ削除を拾う。2026-11-05承認 |
| ルート未到達 | 登録フォルダのルートが無い・到達できない場合は missing にしない | NAS未マウント時の誤判定を防ぐ。M5受け入れ3を維持 |
| 未登録ファイル | `folder_id` が NULL のファイルはビューア起点の自動missing対象外。再スキャンで確定する | 到達性の基準になる登録ルートが無いため |
| 読み込み失敗の判定 | 実ファイルがあるデコード失敗・権限エラー・読み取りエラーでは missing にしない。不在を確認できたときだけ | corrupted画像や一時エラーを「実体なし」にしない |
| フォルダ登録解除 | `image_files.folder_id` を NULL にするだけ。`is_missing` は変更しない | spec-m5 §1。登録解除で画像を失わせない |
| `image_files` のFK | `folders` の `ON DELETE SET NULL` は維持する。`removeFolder` では明示的に `folder_id = NULL` を更新してからフォルダ行を消す | 挙動をSQLで明示し、テスト可能にする |
| 画像の「実体なし」 | その画像の全ファイル行が `is_missing = 1`（ファイル行0件を含む） | SPEC §6.2、現行の `NOT EXISTS` と一致 |
| 代表ファイルの選択 | `is_missing ASC` → 現在のフォルダ一致 → 登録中フォルダ所属 → `folder_id ASC` → `image_files.id ASC` | 実在行を最優先しつつ、フォルダ表示中のパスを保つ。登録解除後は folder_id が NULL でも実在行として選ばれる |
| `LibraryItem` | `liveFileCount`（実在行数）を追加する。実在パスの全リストは持たせない | Finder表示のサブメニュー判定に件数だけ必要。全パスをグリッドに載せない |
| `isSourceAvailable` | 代表ファイルが実在し、その `folder_id` が未登録または到達可能なら true。画像単位の missing では判定しない | SPEC §8.4。フォルダ登録解除後も開けるようにする |
| サムネイル表示 | ディスクキャッシュがあれば missing・フォルダ登録状態に関係なく返す（現行どおり）。生成は実在する代表パスが必要なときだけ行う | SPEC §8.4。キャッシュを表示の原則にする |
| 既存データ修復 | M5初回起動後にバックグラウンドで一度だけ、`folder_id IS NULL AND is_missing = 1` の行を調べ、実在する行だけ0に戻す | spec-m5 §3。起動を待たせない |
| 修復の完了記録 | `app_state['missing_repair_v1']`。到達不能な候補が残る間は完了にせず、次回起動で再試行する | NAS未接続で修復を取りこぼさないため |
| 修復の判定 | 親ディレクトリが存在しない場合は「未確認」として触らない。親がありファイルがある場合は0、親がありファイルが無い場合は1のまま（確認済みの不在） | spec-m5 §3。存在確認だけで判定する |
| 並び順の表現 | `LibrarySortOrder` に `addedAtAscending` と `fileDateAscending` を追加する。既存の `addedAt` / `fileDate` は「新しい順」のまま残す | UserDefaultsに保存済みのraw値を壊さない |
| 並び順のラベル | `追加日時（新しい順）` / `追加日時（古い順）` / `ファイル日時（新しい順）` / `ファイル日時（古い順）` | spec-m5 §4 |
| 方向の適用範囲 | 「最近追加」「最近見た」はサイドバー固有の固定順のまま。それ以外の一覧では方向を選べる | 既存の `isSortEnabled` を維持し、意味を変えない |
| Finder表示の対象 | グリッドとビューアのコンテキストメニュー。実在行（`is_missing = 0`）のパスだけ | spec-m5 §5 |
| Finder表示の単一画像 | 実在行1件は直接表示。2件以上はサブメニュー（各パスと「すべて表示」） | spec-m5 §5 |
| Finder表示の複数画像 | 選択中各画像の代表ファイルをまとめて表示。サブメニューにしない | spec-m5 §5 |
| Finder表示の実在パス取得 | 一覧更新後、`liveFileCount > 1` の画像だけ実在パスをバックグラウンドで先読みしてキャッシュする。未取得時は代表ファイル1件として扱う | 全画像の全パスをメモリに載せない。重複画像は少数の想定 |
| Finder表示の対象選択 | 右クリックした画像が選択に含まれるなら選択全体、含まれないならその1枚 | 既存のコンテキストメニュー操作と揃える |
| パージの置き場所 | サイドバー「実体なし」行のコンテキストメニュー。フィルタが「実体なし」のときはツールバーにも同じ操作 | spec-m5 §6。発見しやすさを優先 |
| パージの対象 | 全ファイル行が missing の画像。ファイル行0件の画像も対象に含める（実在する手段が無いため） | SPEC §6.2の定義に合わせる |
| パージの再確認 | 実行直前に各パスの実在と親ディレクトリの到達性を確認する。実ファイルがあれば対象から外して `is_missing = 0` に戻す。到達不能なパスしか持たない画像も除外する | spec-m5 §6の安全弁。旧データ修復前でも誤削除しない |
| パージのトランザクション | 対象IDを一時テーブルに入れ、`collection_items` 削除と位置詰め、`image_files` 削除、`images` 削除を1トランザクションで行う。削除直前に実在行が無いことを再確認する | 途中失敗と競合を防ぐ |
| パージの確認 | 対象件数・除外件数・「元ファイルは削除されない」「取り消せない」を表示。100件超はチェックボックスで追加確認 | spec-m5 §6。閾値は仮置き |
| パージ後のキャッシュ | コミット後に sha256 の全サイズ（256/512）を削除し、メモリ上のサムネイル・デコード画像も該当分または全消去する | spec-m5 §6。DBとキャッシュの不一致を残さない |
| FTS | `images` の DELETE トリガーで `images_fts` を同期する。パージSQLで直接FTSを触らない | 既存v3のトリガーを再利用 |
| テスト | Swift Testing。既存146件を維持し、状態定義・修復・並び方向・Finder表示・パージを追加 | 既存構成に合わせる |
| 計測 | `MadobeBench` に `--sorts`、`--repair`、`--purge` を追加。missingフィルタは既存の `--filters` を使う | 実装と同じDBコードで測る |
| ドキュメント | `docs/MEASURE-M5.md` を追加し、実測値と未確認項目を記録する | AGENTS.md §3 |

### 2.1 spec-m5との差分・読み替え

`spec-m5.md` の削除範囲には `view_history` と `images_metadata` が挙がっているが、現行スキーマには独立したテーブルとして存在しない。閲覧履歴は `images.last_viewed_at` / `view_count`、生成メタデータは `images` の各列にある。M5では新しいテーブルを追加せず、`images` 行の削除に含める。`images_fts` は既存の DELETE トリガーで同期する。この読み替えは SPEC §9.6 に明記した。

## 3. やらないこと（M5の非目標）

- 元ファイルの削除・移動・ゴミ箱への移動。Finderに表示はFinderを開くだけ
- パージのUndo、ゴミ箱、削除履歴、自動パージ、定期パージ
- 実体なし画像の自動削除、起動時の自動クリーンアップ
- missing をボリューム単位・フォルダ到達性単位で別管理する仕組み
- フォルダ未到達の検出方法の変更（既存の `unreachableFolderIDs` を維持）
- 走査の安全弁（大量missing検出、未完了走査でのmissing抑止）の閾値変更
- ファイル名・★・手動・固定シャッフルへの方向（昇順／降順）の追加
- 関連度順、サイズ順、形式順などの新しい並び
- Finder表示以外の外部アプリ連携（「このアプリで開く」等）
- Finder表示のための全画像・全パスの常時メモリ保持
- ビューアの読み込み失敗だけで、実ファイルの存在確認をせずに missing にする
- デコード失敗・権限エラー・読み取りエラーを missing として扱う
- 未登録ファイル（`folder_id` が NULL）のビューア起点自動missing
- サムネイル生成失敗からのmissing確定
- パージ後の `VACUUM`、DBファイルの縮小
- 既存データの他の不整合（重複画像の統合、孤立タグの削除等）の修復
- 動画、ZIP/CBZ、画像編集、クラウド同期、外部送信、テレメトリ

## 4. M4からの移行方針

### 4.1 ライブラリデータ

M4のDB（v3）には `app_state` がない。M5初回起動でv4を適用し、`app_state` を作る。既存の画像・ファイル・タグ・コレクション・メタデータ・FTSは変更しない。

| 種別 | 移行 |
| --- | --- |
| `folders` / `image_files` / `images` / `tags` / `image_tags` / `collections` / `collection_items` | 変更なし。v4適用後も件数・内容が同じ |
| `images_fts` | 変更なし。v4では触らない |
| `app_state` | v4で新規作成。空で開始 |
| `image_files.is_missing` | マイグレーションでは変更しない。起動後の修復で必要な行だけ0へ戻す |
| `UserDefaults` の並び順 | `addedAt` / `fileDate` は「新しい順」としてそのまま読む。新しい `addedAtAscending` / `fileDateAscending` は未設定 |
| `UserDefaults` の `targetCollectionID` / `gridCellWidth` / スライドショー設定 | そのまま引き継ぐ |
| サムネイルディスクキャッシュ | 変更なし。再生成しない |

### 4.2 スキーマとバックアップ

- `Migrations` に `v4` を追加し、`allIdentifiers` に `v4` を足す。v1〜v3は凍結する
- v4は `CREATE TABLE app_state (...)` だけを行う。既存テーブルの再作成・列追加はしない
- `DatabaseBackup` はM4で一般化済みの「未適用の版がある既存DBで `VACUUM INTO`」をそのまま使う。新規DBではバックアップしない
- テスト用に `Migrations.v3OnlyMigrator` を追加し、v3 DBからの移行を再現できるようにする
- v4の再適用が冪等であること、v3の件数・内容が変わらないことをテストする

### 4.3 コードの置き換え

| M4 | M5 |
| --- | --- |
| `LibraryDatabase.removeFolder`（`folder_id = NULL, is_missing = 1`） | `folder_id = NULL` のみ。`is_missing` を変更しない |
| `fetchItems` の代表ファイル選択（現在フォルダ → missing → id） | missing → 現在フォルダ → 登録中フォルダ → folder_id → id に変更 |
| `LibraryItem` | `liveFileCount` を追加 |
| `LibraryStore.isSourceAvailable` | 代表ファイルの実在とフォルダ到達性で判定するよう整理 |
| `Migrations` v1〜v3 | `v4` と `v3OnlyMigrator` を追加 |
| `LibraryStore.start()` | 修復コーディネータの開始を追加 |
| `LibrarySortOrder` / `SortMenu` | 昇順ケースとラベルを追加 |
| `LibraryGridView` / `ViewerWindow` | Finderに表示のコンテキストメニューを追加。ビューアの読み込み失敗時にmissing確認を呼ぶ |
| `LibraryStore` | ビューア起点のmissing確認（登録ルート到達＋ファイル不在）を追加 |
| `SidebarView` / `ContentView` | パージの入口、確認シート、件数更新 |
| `ThumbnailDiskCache` / `ThumbnailStore` / `ImageCache` | sha256単位のキャッシュ削除を追加 |
| `LibraryService` | `markPathsMissing` を公開し、実在パス取得、修復、パージのAPIを追加 |
| `Tools/library-benchmark.swift` | `--sorts`、`--repair`、`--purge` を追加 |
| `project.yml` | 追加依存なし。新規ファイルがアプリ・テスト・ベンチの対象に入ることを確認 |

### 4.4 既存挙動の変更点

- フォルダを登録解除しても、配下の画像は missing にならない。サムネイル・ビューアもそのまま使える
- 「実体なし」に入るのは、正常な走査で不在が確認された画像だけになる
- ビューアで読み込めず、登録フォルダのルート到達とファイル不在を確認できた場合も、そのファイルが missing になる。NAS未マウント時はならない
- ビューアで代表ファイルが missing になっても、同じ画像の別の実在行があれば、その行で再表示する
- フォルダ登録解除後も `image_files` は残るため、同じフォルダを再登録して走査すると、パス一致で既存行が更新される（新規行は増えない）
- 並び替えメニューの「追加日時」「ファイル日時」の表示が「（新しい順）」に変わり、「（古い順）」が増える
- グリッド・ビューアのコンテキストメニューに「Finderに表示」が増える
- サイドバーの「実体なし」と、フィルタが「実体なし」のときのツールバーに、パージの入口が増える
- M5初回起動直後は、旧データ修復がバックグラウンドで進む。修復が終わるまで「実体なし」に旧データが残ることがあるが、アプリの操作は待たされない
- パージは明示操作のときだけ動く。自動では何も消さない

## 5. 状態定義・表示・既存データ修復（M5-1）

### 5.1 `is_missing` の確定

現行の `ScanCoordinator` は、列挙が完了し、エラーがなく、キャンセルされていない場合だけ missing を確定している。この挙動を維持し、次の条件を満たす場合だけ `markFilesMissing` を呼ぶ。

- スコープがフォルダ全体またはサブディレクトリ
- 列挙が完了している（`walkSummary.completed == true`）
- 列挙エラーがない（`walkSummary.errorCount == 0`）
- 走査がキャンセルされていない
- 大量missingの安全弁に引っかかっていない

`.files`（FSEventsの個別ファイル）は missing を確定しない。`.directory` は配下だけを対象にする。フォルダ未到達でウォーカーがエラーを返した場合は、missingを確定しない。

`is_missing = 1` を0に戻すのは、走査で同じパスを発見して `applyScanBatch` の `.unchanged` / `.updated` / `.inserted` が通ったときとする。既存の `UPDATE image_files SET ... is_missing = 0` を維持する。

ビューア起点のmissing確定は、走査とは独立した条件で行う（§7.5）。実ファイルの不在を確認できた1ファイルだけを対象にし、大量missingの安全弁は適用しない。

### 5.2 フォルダ登録解除

`LibraryDatabase.removeFolder` を次のように変える。

```sql
UPDATE image_files SET folder_id = NULL WHERE folder_id = ?;
DELETE FROM folders WHERE id = ?;
```

- `is_missing` を触らない
- `images` / `image_tags` / `collection_items` を触らない
- フォルダ行の削除による `ON DELETE SET NULL` と二重になっても問題ない
- `LibraryStore.removeFolder` は既存どおり、フォルダ一覧・到達性・FSEvents・件数・一覧を更新する
- 登録解除後に再登録した場合、`applyScanBatch` はパス一致で既存行を探すため、同じ `image_files` 行が再利用される

テストを「登録解除すると missing になる」から「登録解除しても missing にならず、`folder_id` だけ NULL になる」に変更する。

### 5.3 代表ファイルの選択

`LibraryDatabase.fetchItems` の代表ファイルサブクエリを次の順に変える。

```sql
ORDER BY
  f2.is_missing ASC,
  CASE WHEN f2.folder_id = ? THEN 0 ELSE 1 END,
  CASE WHEN f2.folder_id IS NULL THEN 1 ELSE 0 END,
  f2.folder_id ASC,
  f2.id ASC
LIMIT 1
```

- `?` は現在の `LibraryFilter.folder(id)` のID。フォルダ以外では `-1` を渡し、どの行にも一致させない
- 実在行（`is_missing = 0`）が最優先。全行missingのときだけmissing行が代表になる
- 現在のフォルダの行を次に優先する（フォルダ表示中のパス表示を保つ）
- 登録中フォルダ所属の行を未登録行より優先し、次に `folder_id`（登録順）で決める
- 同じ画像に実在行が複数ある場合も、代表は1件に決まる

`LibraryItem.liveFileCount` は次の相関サブクエリで取る。

```sql
(SELECT COUNT(*) FROM image_files lf
 WHERE lf.image_id = i.id AND lf.is_missing = 0) AS live_file_count
```

- 索引 `idx_image_files_image(image_id, is_missing)` を使う
- `isMissing` は代表行の `is_missing` から従来どおり作る。代表選択が実在行優先なので、`liveFileCount > 0` と `isMissing == false` は一致する
- 21,622枚での一覧性能をM4の目標内に保つ。悪化が大きい場合は `liveFileCount` を一覧から外し、コンテキストメニュー表示時に遅延取得する

### 5.4 `isSourceAvailable` と表示

`LibraryStore.isSourceAvailable(_:)` を次の意味に整理する。

- `item.isMissing == true`（実在行が無い）→ false
- `item.sourceFolderID == nil`（登録解除済み、または未登録の実在行）→ true
- `sourceFolderID` が `unreachableFolderIDs` に含まれる → false
- それ以外 → true

`ThumbnailCell` は現行の「メモリ → ディスク → 旧キー移行 → 生成」の順を維持する。ディスクキャッシュがある場合は `isSourceAvailable` が false でも返す。生成できない場合だけプレースホルダを出す。

`ViewerWindow` は `library.sourceURL(for:)` が nil のときだけプレースホルダを出す。`ImageCache` はsha256キーのメモリキャッシュを先に返すため、一度表示した画像はフォルダ未到達でも再表示できる（現行どおり）。

`InspectorView` の「実体なし」表示は `item.isMissing` を維持する。フォルダ未登録の実在画像は「実体なし」ではない。

### 5.5 既存データ修復

`Library/MissingRepairCoordinator.swift`（`@MainActor @Observable`）を追加する。

状態：

```swift
enum MissingRepairState: Equatable, Sendable {
    case idle
    case running(checked: Int, repaired: Int)
    case completed(repaired: Int)
    case deferred(repaired: Int, deferred: Int)
    case failed(String)
}
```

処理：

1. `LibraryStore.start()` の最後に開始する。DBを開けない場合は何もしない
2. `app_state` の `missing_repair_v1` が `done` なら開始しない
3. `SELECT id, path FROM image_files WHERE folder_id IS NULL AND is_missing = 1 AND id > ? ORDER BY id LIMIT ?` で200件ずつ取得する
4. ファイル存在確認は `Task.detached(priority: .utility)` で行う。メインアクターではDB更新だけを行う
5. 判定：
   - 親ディレクトリが存在しない → `deferred`（触らない）
   - 親が存在し、ファイルが存在する → 修復対象
   - 親が存在し、ファイルが存在しない → 確認済みの不在。`is_missing = 1` のまま
6. 修復対象を `UPDATE image_files SET is_missing = 0 WHERE id IN (...)` で1トランザクションにまとめる
7. 全候補を処理した後、`deferred == 0` なら `app_state` に `missing_repair_v1 = done` を書く。`deferred > 0` なら書かず、次回起動で再試行する
8. 修復が1件以上あったら、完了時に `LibraryStore.reloadItems()` と `refreshCounts()` を1回ずつ呼ぶ（バッチごとには呼ばない）
9. 進捗はサイドバー下部の既存ステータス領域に「実体なしを確認中: checked / repaired」と小さく出す。0件なら表示しない

補足：

- 候補の走査中にフォルダが登録された場合、その行は `folder_id` が入るため次のバッチから候補外になる。すでに取得済みのIDは、更新時に `folder_id IS NULL` を再確認してから0に戻す
- 走査と同時に動いても、`is_missing` の更新は行単位で冪等
- 完了記録はDBに持つ。DBを差し替えた場合は再実行される
- ログには件数だけを出し、個人パスは出さない

### 5.6 表示の確認

- フォルダ登録解除後、その画像が「すべて」に残る
- 同画像が「実体なし」に出ない
- サムネイルがディスクキャッシュから出る。キャッシュ未生成でも元ファイルから生成できる
- ビューアで開ける
- フォルダを再登録して再スキャンしても、画像・評価・タグ・コレクションが重複しない

### 5.7 テスト

- `removeFolder` が `is_missing` を変えない
- 登録解除後の画像が `fetchItems(filter: .all)` に残り、`fetchCount(filter: .missing)` が0
- 登録解除後の `sourceFolderID == nil`、`isMissing == false`
- 代表選択：現在フォルダのmissing行より別フォルダの実在行を優先する
- 代表選択：実在行が複数ある場合、現在フォルダ → 登録中 → 登録順で決まる
- `liveFileCount` が実在行数になる
- `isSourceAvailable`：実在行あり・フォルダ未登録は true、到達不能フォルダは false、全行missingは false
- 修復：実在する旧missing行が0になり、実在しない行は1のまま
- 修復：親ディレクトリが無い行は変更されず、完了記録が立たない
- 修復：次回実行で到達可能になった行が修復され、完了記録が立つ
- 修復：中断後に再開しても二重更新しない
- v3→v4のバックアップ、`app_state` の作成、既存件数の保持
- 修復中も `fetchItems` が動く（メインアクターを塞がない）
- 21,622件の一覧・missingフィルタの回帰

## 6. 並び順の方向（M5-2）

### 6.1 型

`Database/LibrarySortOrder.swift` を次のようにする。

```swift
enum LibrarySortOrder: String, CaseIterable, Hashable, Sendable {
    case manual
    case fileName
    case addedAt              // 新しい順（既存の保存値）
    case addedAtAscending     // 古い順（新規）
    case fileDate             // 新しい順（既存の保存値）
    case fileDateAscending    // 古い順（新規）
    case rating
    case random
}
```

- `rawValue` はケース名。既存の `addedAt` / `fileDate` の保存値はそのまま「新しい順」として読める
- `LibraryStore.init` の `manual` → `fileName` のフォールバックは維持する
- `collectionSortOrders` の保存値も同じに扱う。新ケースはそのまま保存できる

### 6.2 SQL

`orderSQL` に次を追加する。

```sql
-- .addedAt（既存）
ORDER BY i.added_at DESC, i.id DESC
-- .addedAtAscending
ORDER BY i.added_at ASC, i.id ASC
-- .fileDate（既存）
ORDER BY COALESCE(f.mtime, 0) DESC, COALESCE(f.name_sort_key, '') ASC, i.id ASC
-- .fileDateAscending
ORDER BY COALESCE(f.mtime, 0) ASC, COALESCE(f.name_sort_key, '') ASC, i.id ASC
```

- `.recentlyAdded` / `.recentlyViewed` は従来どおり固定順（`isSortEnabled == false`）
- コレクションの `.manual` は従来どおり `ci.position ASC`
- 昇順でも `id` を最終キーにして同値時の順序を安定させる
- ファイル日時は代表ファイルの `mtime` を使う（現行どおり）

### 6.3 UI

`SortMenu` のラベルを次にする。

- `.addedAt` → 「追加日時（新しい順）」
- `.addedAtAscending` → 「追加日時（古い順）」
- `.fileDate` → 「ファイル日時（新しい順）」
- `.fileDateAscending` → 「ファイル日時（古い順）」
- ほかは現行どおり

`LibraryStore.availableSortOrders` に新しい2ケースを加える。コレクションでは `.manual` を先頭にする現行順を維持する。

### 6.4 テスト

- 追加日時の降順・昇順
- ファイル日時の降順・昇順
- 同値時の `id` 安定順
- 「最近追加」「最近見た」が固定順のまま
- コレクションの手動順が方向の追加で変わらない
- `UserDefaults` の既存 `addedAt` / `fileDate` が新しい順として復元される
- 新しいケースの保存・復元
- 21,622件で昇順クエリが降順と同程度の時間

## 7. Finderに表示とmissing確定（M5-3・M5-4）

### 7.1 実在パスの取得

`LibraryItem.liveFileCount` を使い、実在パスは必要な画像だけ取得する。

- `LibraryDatabase.fetchLiveFilePaths(imageIDs:) -> [Int64: [String]]` を追加する
- `is_missing = 0` の行だけを、`image_id`、`folder_id IS NULL`、`folder_id`、`id` の順で返す
- `LibraryStore` は一覧更新後に `liveFileCount > 1` の画像IDを集め、バックグラウンドで `fetchLiveFilePaths` を呼ぶ
- 結果は `[Int64: [String]]` のLRUキャッシュ（上限128画像）に入れる。一覧が変わったら不要分を捨てる
- 取得中・未取得の画像は、代表ファイル1件として扱う。取得後にメニューを開き直せばサブメニューになる
- 実在パスが1件だけの画像は `LibraryItem.sourcePath` を使い、追加のDBアクセスをしない

### 7.2 Finder表示の組み立て

`Library/FinderRevealPlan.swift` を追加し、UIから独立した純粋関数にする。

```swift
enum FinderRevealAction: Equatable, Sendable {
    case disabled
    case reveal([String])                  // 直接表示
    case submenu(paths: [String])          // 単一画像で複数パス
}

enum FinderRevealPlan {
    static func make(
        targetImageIDs: [Int64],
        itemsByID: [Int64: LibraryItem],
        livePathsByImageID: [Int64: [String]]
    ) -> FinderRevealAction
}
```

ルール：

- 対象IDが1件で、実在パスが1件 → `.reveal([path])`
- 対象IDが1件で、実在パスが2件以上 → `.submenu(paths)`
- 対象IDが複数 → 各画像の代表 `sourcePath`（`isMissing == false` のもの）を集めて `.reveal(paths)`。重複パスは除く
- 対象IDが0件、または実在パスが1件も無い → `.disabled`
- パスはNFC正規化済みのDB値を使う。表示は末尾を省略し、helpに全文を出す

### 7.3 UI

グリッド：

- `ThumbnailCell` の `.contextMenu` に Finder の項目を追加する
- 右クリック対象が選択に含まれる場合は `library.orderedSelectionIDs`、含まれない場合は `[item.imageID]` を対象にする
- `.submenu` の場合：

```text
Finderに表示 >
  /Volumes/.../a.png
  /Volumes/.../b.png
  すべて表示
```

- `.reveal` の場合は `NSWorkspace.shared.activateFileViewerSelecting(urls)` を呼ぶ
- `.disabled` の場合は項目を無効化する。項目自体は出し、理由をhelpに出す（「実在するファイルがありません」）

ビューア：

- 画像領域（黒背景を含む）に `.contextMenu` を追加する
- 対象は `viewer.currentImageID` の1枚だけ。選択状態は使わない
- 単一画像で複数パスなら同じサブメニューを出す
- フルスクリーンでも同じメニューを使える。オーバーレイ・表示モード・スライドショーは変えない

共通：

- Finder表示はアプリのファイル操作ではない。`NSWorkspace` 以外のAPIでファイルを触らない
- メニュー項目の実行時に、対象パスが実在するかを再確認しない（表示直後の削除はFinder側の操作に任せる）

### 7.4 テスト

- 単一画像・1パス → `.reveal`
- 単一画像・複数パス → `.submenu`。パス順が代表選択順
- 複数画像 → 代表パスの集合。missing画像は除外
- 全画像missing → `.disabled`
- 選択に含まれる画像を右クリック → 選択全体。含まれない → その1枚
- 重複パスの排除
- 実在パスのDB取得が `is_missing = 0` だけを返す
- 実在パスキャッシュのLRU・一覧変更時の破棄

GUI確認（ユーザー確認待ち）：

- グリッドで1パス・複数パス・複数選択のメニューが出る
- ビューアとフルスクリーンで同じ操作ができる
- Finderで該当ファイルが選択された状態で開く

### 7.5 ビューア起点のmissing確定

ビューアの読み込み失敗を、そのままmissingにしない。実ファイルの不在を確認できた場合だけ、1ファイル単位でmissingを確定する。

処理：

1. `ViewerWindow.load` でデコード結果が `nil` になり、`library.isSourceAvailable(item)` が true のときだけ確認を開始する
2. `LibraryStore.confirmMissingFromViewer(item:)` を呼ぶ
3. 次の条件をすべて満たす場合だけ missing にする
   - `item.isMissing == false`
   - `item.sourcePath` がある
   - `item.sourceFolderID` があり、`folders` に登録フォルダが見つかる
   - 登録フォルダのルートが実在するディレクトリである
   - 対象パスに実ファイルが無い（親ディレクトリが無い場合を含む）
4. `markPathsMissing([path])` で該当ファイル行だけを `is_missing = 1` にする
5. `reloadItems()` と `refreshCounts()` を1回ずつ呼ぶ
6. 同じ画像に別の実在行があれば、代表が切り替わってビューアが再読み込みする。全行がmissingなら「実体なし」表示になる

条件の意味：

- **登録フォルダのルートが到達可能**：NAS未マウント時に `/Volumes/...` ごと消えているケースを除外する。M5受け入れ3を維持する
- **親ディレクトリが無い場合も対象**：ルートが生きているのに配下のサブフォルダが消えている場合は、確認済みの不在としてmissingにする（2026-11-05承認）
- **実ファイルがある場合**：デコード失敗・破損・権限エラー・読み取りエラーの可能性があるため、missingにしない
- **未登録ファイル（`folder_id` が NULL）**：比較する登録ルートが無いため対象外。登録フォルダの再スキャンで確定する
- **大量missingの安全弁**：ビューア起点は1ファイルずつで、ユーザーがその画像を開いた結果なので、走査の大量missing安全弁は適用しない
- **二重実行**：同じパスの確認が進行中なら、その回はスキップする。missing化後は `isSourceAvailable` が false になるため再確認しない

実装：

- `LibraryService.markPathsMissing(_:)` を追加し、既存の `LibraryDatabase.markPathsMissing` を公開する
- `LibraryStore` に `missingConfirmationInFlight: Set<String>` を追加
- `LibraryStore.confirmMissingFromViewer(item:) async -> Bool` を追加
- `ViewerWindow.load` のデコード失敗後に呼ぶ。missing化した場合は、その回の先読みを打ち切って再読み込みに任せる
- DB更新に失敗した場合は既存のエラーバナーに出し、missingにしない

テスト：

- ルートが実在し、ファイルが無い → missingになる
- ルートが実在し、親ディレクトリが無い → missingになる
- ルートが実在し、ファイルがある → missingにならない（デコード失敗扱い）
- 登録フォルダのルートが無い（NAS未マウント相当）→ missingにならない
- `folder_id` が NULL → missingにならない
- 同じ画像に別の実在行がある → 失敗した行だけmissingになり、代表が別の行へ切り替わる
- 二重実行で同じパスを同時に更新しない

GUI確認（ユーザー確認待ち）：

- ビューアでファイルを消して開き直すと、ルート到達時に「実体なし」へ移る
- NASを外した状態では「実体なし」へ移らない
- 複数実体の画像で、代表が消えても別の実体で表示が続く

## 8. 実体なしのパージ（M5-5）

### 8.1 候補の取得

`Database/MissingPurgeQueries.swift` を追加する。

候補の母集団：

```sql
SELECT i.id AS image_id, i.sha256, f.path, f.is_missing
FROM images i
LEFT JOIN image_files f ON f.image_id = i.id
WHERE NOT EXISTS (
  SELECT 1 FROM image_files live
  WHERE live.image_id = i.id AND live.is_missing = 0
)
ORDER BY i.id, f.id
```

- ファイル行0件の画像も1行（`path = NULL`）で返る
- 行を画像単位にまとめ、`PurgeCandidate(imageID, sha256, paths)` にする
- 21,622枚で「実体なし」が0件なら、このクエリは `NOT EXISTS` の索引で軽い

### 8.2 実行直前の再確認

`Library/MissingPurgePlanner.swift`（actor または `Sendable` な構造体）で、DBの候補をファイルシステムで再確認する。

```swift
struct MissingPurgePlan: Sendable, Equatable {
    var targets: [PurgeTarget]        // imageID, sha256
    var excludedUnreachable: Int
    var excludedPresent: Int
    var checkedAt: Date
}
```

判定：

- 画像がパスを1つも持たない → 対象に含める
- 各パスについて：
  - ファイルが存在する → その画像は対象外（`excludedPresent`）。同時に `is_missing = 0` に戻す
  - ファイルが無く、親ディレクトリが存在する → そのパスは「確認済みの不在」
  - ファイルが無く、親ディレクトリも存在しない → 「到達不能」
- 1つ以上の「確認済みの不在」があり、実在ファイルが無い画像 → 対象に含める
- 「到達不能」なパスを1つでも持つ画像 → 対象外（`excludedUnreachable`）。別ボリューム上の実体を巻き込まないため、安全側に倒す
- 未登録パス（`folder_id` が NULL）でも、ローカルボリュームまたはマウント中の `/Volumes/<name>` が到達可能なら、親ディレクトリの欠落を確認済みの不在として扱う。NAS未マウント時はボリュームルートが無いため対象外
- 親ディレクトリの存在確認は重複パスをまとめ、`Task.detached(priority: .utility)` で行う
- 再確認中はUIをブロックしない。パージの入口は「確認中…」を表示して無効化する
- 対象件数が100件を超える場合は、確認シートで追加のチェックを要求する

### 8.3 パージのトランザクション

`LibraryDatabase.purgeMissingImages(_ ids: [Int64]) -> PurgeResult` を追加する。1つの `pool.write` 内で行う。

1. `CREATE TEMP TABLE purge_targets (image_id INTEGER PRIMARY KEY)` を作る
2. 対象IDを500件ずつINSERTする
3. 実体が現れた画像を除外する

```sql
DELETE FROM purge_targets
WHERE EXISTS (
  SELECT 1 FROM image_files f
  WHERE f.image_id = purge_targets.image_id AND f.is_missing = 0
);
```

4. 影響するコレクションIDを控える

```sql
SELECT DISTINCT collection_id
FROM collection_items
WHERE image_id IN (SELECT image_id FROM purge_targets);
```

5. `collection_items` を削除する

```sql
DELETE FROM collection_items
WHERE image_id IN (SELECT image_id FROM purge_targets);
```

6. 影響した各コレクションの `position` を0始まりの連番に詰める。既存の `removeImages` と同じ2相更新（`position + offset` で一時的に逃がしてから連番を振る）を使い、`UNIQUE(collection_id, position)` と衝突させない
7. `image_files` を削除する（FKが `ON DELETE RESTRICT` のため、`images` より先）

```sql
DELETE FROM image_files
WHERE image_id IN (SELECT image_id FROM purge_targets);
```

8. `images` を削除する

```sql
DELETE FROM images
WHERE id IN (SELECT image_id FROM purge_targets);
```

- `image_tags` は `ON DELETE CASCADE`
- `collection_items` は手順5で削除済み
- `images_fts` はv3の `images_fts_ad` DELETEトリガーで同期
- 削除した画像の `sha256` と件数を返す
- 1トランザクションなので、途中失敗時はDBが元に戻る
- `images` 削除後にFTSの整合性を確認するテストを入れる

`PurgeResult`：

```swift
struct PurgeResult: Sendable, Equatable {
    var deletedImages: Int
    var deletedFiles: Int
    var affectedCollectionIDs: [Int64]
    var sha256Values: [String]
}
```

### 8.4 キャッシュ削除

DBコミット後に、戻り値の `sha256Values` を対象にキャッシュを消す。

- `ThumbnailDiskCache.remove(sha256:)` を追加し、`ThumbnailSize.allCases` の全サイズ（256/512）を削除する
- 削除後に空になった `<先頭2文字>/` ディレクトリも `try?` で消す
- `ThumbnailStore.removeCached(sha256:)` を追加し、メモリキャッシュの `sha256_256` / `sha256_512` を消す
- `ImageCache.removeAll()` または `evict(identities:)` を追加し、デコード済み画像を消す。全消去でよい（パージは頻繁でない）
- キャッシュ削除の失敗はログだけにし、DBの結果は成功として扱う
- 旧M1キャッシュ（`thumbs/<fingerprint>_...`）はsha256が不明なため対象外。既存の移行・掃除に任せる

### 8.5 UI

入口：

- `SidebarView` の「実体なし」行に `.contextMenu` を付ける。項目は「実体なしをライブラリから削除…」
- `ContentView` のツールバーで `library.filter == .missing` のときだけ、同じ操作のボタンを出す
- どちらも `library.beginMissingPurge()` を呼ぶ

`MissingPurgeSheet`（`Views/MissingPurgeSheet.swift`）：

- 表示内容：
  - 対象件数（`plan.targets.count`）
  - 到達できないため除外した件数
  - 実体が見つかったため除外した件数
  - 「元の画像ファイルは削除されません」
  - 「この操作は取り消せません」
  - 対象に含まれるコレクション数・タグ数（任意。取得が重い場合は出さない）
- 対象件数が100件を超える場合：
  - チェックボックス「100件を超える削除を実行します」を表示し、チェックするまで削除ボタンを無効にする
  - 削除ボタンのラベルは「N件をライブラリから削除」
- 0件の場合：
  - 「削除対象はありません」と表示し、削除ボタンを出さない
  - 除外件数だけを表示する
- 実行中はスピナーを出し、シートを閉じられないようにする
- 完了後はシートを閉じ、`TransientFeedback` で結果を出す：
  - 「実体なし N件を削除しました」
  - 除外があれば「到達できないため M件、実体あり K件を対象外にしました」
- `LibraryStore` に `purgeState`（idle / preparing / ready(plan) / executing / failed）を持たせ、シートはこれを監視する
- パージ実行後：
  - `reloadItems()`
  - `refreshCounts()`
  - `refreshCollections()`（コレクション件数の更新）
  - 削除された画像が選択に含まれる場合は選択を掃除する
  - 現在のコレクションの場合は `position` 詰め後の順で再読み込みする
  - スライドショーが再生中なら停止する（削除対象を含む可能性があるため）

### 8.6 テスト

- 候補：実在行のある画像は対象外
- 候補：全行missingの画像は対象
- 候補：ファイル行0件の画像は対象
- 再確認：実ファイルが存在する行は除外され、`is_missing = 0` に戻る
- 再確認：親ディレクトリが無いパスだけの画像は除外される
- 再確認：親がありファイルが無い画像は対象
- 100件以下・100件超の確認要否（純粋関数）
- DB：`images` / `image_files` / `image_tags` / `collection_items` が消える
- DB：実在画像の評価・タグ・コレクションが残る
- DB：削除後の `position` が0始まりで連続する
- DB：複数コレクションにまたがる削除でも位置が詰まる
- DB：`images_fts` から削除画像がヒットしない
- DB：トランザクション内で実体が現れた画像は削除されない
- DB：同じIDを再度渡しても何も起きない（冪等）
- キャッシュ：該当sha256の256/512が消え、他のsha256は残る
- メモリキャッシュ：削除後に古い画像が返らない
- `LibraryStore`：パージ後に件数・一覧・選択が更新される
- 失敗時：DBがロールバックされ、フィードバックがエラーになる

GUI確認（ユーザー確認待ち）：

- サイドバーとツールバーの入口
- 確認シートの件数・除外件数
- 100件超のチェックボックス
- 実行後の件数・コレクション順・フィードバック

## 9. モジュール構成

```text
Database/     Migrations v4、app_state、MissingPurgeQueries、
              fetchLiveFilePaths、代表ファイル選択の変更
Library/      MissingRepairCoordinator、MissingPurgePlanner、
              FinderRevealPlan、LibraryStore（修復・パージ・実在パス・ビューア起点missing）、
              LibraryService（新API）
Scanner/      missing確定条件の確認（既存ロジックの維持。必要な場合だけ小さな整理）
Thumbnail/    ThumbnailDiskCache.remove(sha256:)、ThumbnailStore.removeCached(sha256:)
ImageCache/   ImageCache.removeAll() / evict(identities:)
Views/        SortMenu、LibraryGridView、ViewerWindow、SidebarView、
              ContentView、MissingPurgeSheet、ThumbnailCell
Tests/        状態定義、修復、並び方向、Finder表示、パージ、v4移行
Tools/        library-benchmark（--sorts、--repair、--purge。missingは--filters）
```

依存はM2〜M4と同じ `Views → Library → Database`、`Views → Thumbnail/ImageCache`。`FinderRevealPlan` と `MissingPurgePlanner` はSwiftUIに依存させない。`Database/` はファイルシステムに依存させず、存在確認は `Library/` 側で行う。

## 10. 段階分け

各段階は「動くものが残る」単位。前段の完了条件を満たしてから次へ進む。各段階の終わりに `xcodegen generate` → `xcodebuild build` → `xcodebuild test` を通し、コミットする。

### M5-1：missingの定義・表示・既存データ修復

成果物：

- `Migrations` v4（`app_state`）と `v3OnlyMigrator`
- `removeFolder` の変更（`is_missing` を触らない）
- 代表ファイル選択の変更、`LibraryItem.liveFileCount`
- `isSourceAvailable` とサムネイル・ビューア表示の整理
- `MissingRepairCoordinator` とサイドバーの修復進捗
- v3→v4移行、状態定義、代表選択、修復のテスト
- SPECの状態定義との差分確認

完了条件：

- フォルダ登録解除後、画像が「すべて」に残り、「実体なし」に入らない
- 登録解除後もサムネイルが表示され、ビューアで開ける
- 実ファイルを削除して再スキャンすると、その画像だけが「実体なし」になる
- NAS未マウントでは missing が増えない（既存テストの維持）
- 旧データの実在行がバックグラウンドで0に戻る。到達不能行は触らない
- 修復が起動・閲覧をブロックしない
- 21,622件の一覧・missingフィルタがM4の目標内
- 既存146件＋追加テストが通る

テスト：

- §5.7の全ケース
- v3→v4のバックアップ、件数保持、`app_state` の作成
- 登録解除→再登録→再スキャンで行が重複しない
- 修復の中断・再開、完了記録、到達不能の再試行
- 大量missingの安全弁と未完了走査のテストが変わらない

### M5-2：並び順の方向

成果物：

- `LibrarySortOrder` の新ケース
- `orderSQL` の昇順
- `SortMenu` のラベルと `availableSortOrders`
- 保存・復元・安定順のテスト

完了条件：

- 追加日時・ファイル日時で新しい順／古い順を選べる
- 既存の保存値が「新しい順」として復元される
- 「最近追加」「最近見た」は固定順のまま
- コレクションの手動順が変わらない
- 昇順でも21,622件でM4の目標内

テスト：

- §6.4の全ケース
- 空の一覧、1件、同値、欠損 `mtime`
- UserDefaultsの旧値・新値

### M5-3：Finderに表示

成果物：

- `fetchLiveFilePaths(imageIDs:)`
- `LibraryItem.liveFileCount` を使った実在パスの先読みキャッシュ
- `FinderRevealPlan`
- グリッド・ビューア・フルスクリーンのコンテキストメニュー
- 単一／複数パス、複数選択のテスト

完了条件：

- 単一パスは直接Finderで表示する
- 複数パスはサブメニューから個別／すべてを選べる
- 複数選択は代表ファイルの集合を表示する
- missingのパスは出さない。全行missingの画像は無効
- アプリはファイルを削除・移動しない
- 21,622件の一覧性能を悪化させない

テスト：

- §7.4の全ケース
- 実在行の順序、重複パス、0件
- `NSWorkspace` の呼び出しは薄いラッパーにし、引数だけをテストする

GUI確認（ユーザー確認待ち）：

- グリッド・ビューア・フルスクリーンのメニュー
- Finderでファイルが選択された状態で開く

### M5-4：ビューア起点のmissing確定

成果物：

- `LibraryService.markPathsMissing(_:)`
- `LibraryStore.confirmMissingFromViewer(item:)`
- `ViewerWindow.load` からの読み込み失敗時の呼び出し
- 登録フォルダのルート到達確認、実ファイル不在確認、二重実行防止
- 代表ファイルがmissingになった場合の別実在行への再表示
- 単体テスト（ルート到達・親欠落・実ファイルあり・ルート欠落・未登録・複数実体）

完了条件：

- 登録フォルダのルートが到達可能で、対象ファイルが無いとき、ビューアから missing にできる
- 親ディレクトリが無い場合も、ルート到達時は missing になる
- 実ファイルがあるデコード失敗・権限エラーでは missing にならない
- 登録フォルダのルートが無い（NAS未マウント相当）では missing にならない
- `folder_id` が NULL の未登録ファイルは自動missingの対象外
- 複数実体の画像で代表がmissingになっても、別の実在行で表示が続く
- 一覧・サイドバー件数が更新される
- 既存172件＋追加テストが通る

テスト：

- §7.5の全ケース
- 同じパスの二重実行
- DB更新失敗時にmissingにしないこと

GUI確認（ユーザー確認待ち）：

- ビューアでファイルを消して開き直すと「実体なし」へ移る
- NASを外した状態では移らない
- 複数実体の画像で表示が継続する

### M5-5：実体なしのパージ

成果物：

- `MissingPurgeQueries`（候補取得、1トランザクション削除、位置詰め）
- `MissingPurgePlanner`（実行直前の実在・到達性確認）
- `MissingPurgeSheet` とサイドバー／ツールバーの入口
- 100件超の追加確認
- サムネイル・デコードキャッシュの削除
- パージのテスト

完了条件：

- 実体なしだけがDBから消える。実在画像の評価・タグ・コレクションは残る
- コレクションの `position` が0始まりで詰まる
- `images_fts` から消える
- 該当sha256のサムネイルキャッシュ（256/512）が消える
- 到達できないフォルダ由来の画像は安全弁で除外され、除外件数が出る
- 実行直前に実体が見つかった画像は削除されず、`is_missing = 0` に戻る
- 100件超はチェックボックスなしで実行できない
- パージ後、件数・一覧・コレクション順が更新される
- 元ファイルは削除されない
- 失敗時にDBがロールバックする
- 既存172件＋追加テストが通る

テスト：

- §8.6の全ケース
- 1件、100件、101件、0件
- 複数コレクション、タグ、FTS、キャッシュ
- 再実行の冪等性
- 実行中に実体が現れるケース（DB削除直前の再確認）

GUI確認（ユーザー確認待ち）：

- 入口、確認シート、結果フィードバック
- 大量対象時のチェックボックス
- パージ後のグリッド・コレクション・サイドバー件数

### M5-6：受け入れ計測・仕上げ

成果物：

- `docs/MEASURE-M5.md`：v3→v4移行、修復、並び方向、Finder表示、ビューア起点missing、パージ、M4回帰
- GUIの通し確認（登録解除→表示、実ファイル削除→再スキャン／ビューア→パージ、Finder表示、並び方向）
- `docs/PLAN-M5.md` の進捗更新
- 不要になったコード・コメントの整理
- `docs/SPEC.md` との最終突き合わせ

完了条件：

- §12の目標を計測し、結果と未確認項目を記録
- 失敗項目は原因と対応を記録し、M5受け入れ可否を人が判断
- M5の非目標（自動パージ、Undo、方向の全項目展開等）が入っていない
- docsに個人パス・共有名・ホスト名を書いていない
- 既存179件＋M5追加テストがすべて通る
- 21,622枚のv3 DBからv4へ移行し、バックアップから復元できることを確認（移行は計測済み。手動復元は未確認）

## 11. 実装順序と依存

```text
M5-1 missingの定義・表示・既存データ修復
  ├→ M5-2 並び順の方向
  ├→ M5-3 Finderに表示
  └→ M5-4 ビューア起点のmissing確定
       └→ M5-5 実体なしのパージ
            └→ M5-6 受け入れ計測・仕上げ
```

順序の理由：

1. **状態定義を最初に固める**。並び順・Finder表示・ビューア起点missing・パージはすべて「実在行」と「missing」の意味に依存する
2. **修復をM5-1に入れる**。旧データが残ったままパージを実行すると、実在する画像を消す危険がある。修復と表示の修正を先に通す
3. **並び順は独立して小さい**。M5-1の直後に通し、既存の保存値の互換を確認する
4. **Finder表示は実在行の取得を使う**。M5-1の代表選択と `liveFileCount` が安定してから入れる
5. **ビューア起点missingはパージの前**。missingの確定条件を先に固め、パージ対象の意味を変えない
6. **パージは最後**。実在行の定義・修復・代表選択・missing確定・キャッシュ削除がすべて揃ってから、破壊的な操作を入れる
7. **計測は最後に通し**。ただし各段階で移行・一覧・パージの数値を取り、悪化を早く見つける

## 12. 受け入れ計測

### 12.1 目標値

| 項目 | 目標 | 備考 |
| --- | --- | --- |
| v3→v4移行（21,622枚） | バックアップを除いて1秒以内 | `app_state` 作成のみ |
| 既存データ修復（21,622候補、ローカルSSD） | 起動後5秒以内にバックグラウンド完了 | 実ファイルあり。UIをブロックしない |
| 既存データ修復（NAS未接続） | 起動をブロックしない。完了記録を立てず次回再試行 | 実NASで確認 |
| フォルダ登録解除（21,622行） | p95 100ms以内 | `folder_id = NULL` のみ |
| 代表ファイル選択込みの一覧（21,622枚） | p95 150ms以内 | M4の「すべて」79.6msを悪化させない |
| missingフィルタ（21,622枚） | p95 150ms以内 | 既存目標 |
| 並び方向の昇順（21,622枚） | p95 150ms以内 | 降順と同程度 |
| 実在パス取得（1画像） | p95 10ms以内 | ローカルSSD |
| 重複画像の実在パス先読み（128画像） | p95 100ms以内 | 一覧更新後、バックグラウンド |
| ビューア起点のmissing確認（1ファイル） | p95 10ms以内 | ルート存在＋ファイル不在のstat。ローカルSSD |
| ビューア起点のmissing更新＋再読込 | p95 100ms以内 | 代表が別実在行へ切り替わる場合 |
| パージ候補の再確認（1,000パス、ローカルSSD） | p95 200ms以内 | UIをブロックしない |
| パージDB削除（1,000画像、コレクション・タグ込み） | p95 1秒以内 | 1トランザクション |
| パージのサムネイル削除（1,000画像×2サイズ） | p95 500ms以内 | コミット後 |
| パージ中のUI | グリッド・ビューアが操作可能 | 確認シート以外 |
| M4回帰：FTS検索 | p95 150ms以内 | M4の79.3msを悪化させない |
| M4回帰：ビューア送り | p95 50ms以内 | 未再計測ならM5で再計測 |
| M4回帰：10,000枚グリッド | 体感で引っ掛かりなし | Hitch Timeも記録 |
| オフライン | 修復・Finder表示・パージでクラッシュしない | 到達不能は対象外・後回し |

数値は3回の中央値を基本とする。1回しか取れない項目はその旨を記録する。NAS上の数値は別に記録し、ローカルの目標と混ぜない。

### 12.2 手順

1. テスト用のデータルートとキャッシュルートを分離し、クリーンな状態から始める
2. M4ブランチのビルドで21,622枚のv3 DBを作る（または既存のM4 DBをコピーする）
3. M5ビルドでそのDBを開き、バックアップが作られ、v4が適用されること、件数が変わらないことを確認する
4. `MadobeBench --sorts` で並び方向を、`--filters` で代表選択・missingフィルタを測る
5. `MadobeBench --repair` で旧データ修復の時間を測る（合成ファイルと実ファイルの両方）
6. `MadobeBench --purge` で候補取得・再確認・DB削除・キャッシュ削除を測る
7. GUIでフォルダを登録解除し、画像が「すべて」に残り、「実体なし」に入らないことを確認する
8. 登録中フォルダの実ファイルをFinderで削除し、再スキャンで「実体なし」になることを確認する
9. 並び替えメニューで追加日時・ファイル日時の新しい順／古い順を確認する
10. グリッド・ビューア・フルスクリーンで「Finderに表示」を確認する（1パス・複数パス・複数選択）
11. ビューアで実ファイルを削除して開き直し、登録フォルダのルート到達時に「実体なし」へ移ることを確認する
12. NASを外した状態でビューアを開き、missingにならないことを確認する
13. 「実体なしをライブラリから削除…」で0件・100件以下・100件超を確認する
14. パージ後、コレクションの並び・件数、タグ、評価、FTS検索を確認する
15. NASを外した状態で修復・Finder表示・パージ候補の安全弁を確認する
16. 21,622枚でM4の回帰（検索、絞り込み、ビューア送り、グリッド）を再計測する
17. バックアップファイルを別の場所にコピーし、アプリで開いて復元できることを確認する

### 12.3 受け入れテスト表

| # | 操作 | 期待 |
| --- | --- | --- |
| 1 | フォルダを登録解除 | 画像は「すべて」に残り、「実体なし」に入らない |
| 2 | 登録解除後のサムネイル | キャッシュまたは元ファイルから表示される |
| 3 | 登録解除後のビューア | 画像を開ける |
| 4 | 登録中フォルダの実ファイルを削除→再スキャン | その画像だけが「実体なし」になる |
| 5 | NAS未マウントで再スキャン | 新たに missing にならない |
| 6 | 旧missingデータでM5起動 | 実在行がバックグラウンドで0に戻る |
| 7 | 旧missingデータでNAS未接続 | 触らず、次回起動で再試行 |
| 8 | 追加日時（古い順） | 古い順に並ぶ |
| 9 | ファイル日時（古い順） | 古い順に並ぶ |
| 10 | 既存の保存値で起動 | 「新しい順」として復元される |
| 11 | 単一画像・1パスのFinder表示 | そのファイルがFinderで選択される |
| 12 | 単一画像・複数パスのFinder表示 | サブメニューに各パスと「すべて表示」が出る |
| 13 | 複数画像のFinder表示 | 代表ファイルの集合がFinderで選択される |
| 14 | 全行missingのFinder表示 | 無効化される |
| 15 | パージ0件 | 「削除対象はありません」 |
| 16 | パージ100件以下 | 件数と注意が出て、実行できる |
| 17 | パージ101件以上 | チェックボックスなしでは実行できない |
| 18 | パージ実行 | 実体なしだけが消え、評価・タグ・コレクションは残る |
| 19 | パージ後のコレクション | `position` が詰まり、順序が保たれる |
| 20 | パージ後のFTS | 削除画像が検索に出ない |
| 21 | パージ後のサムネイル | 該当sha256の256/512が消える。他は残る |
| 22 | 到達不能フォルダ由来のパージ | 安全弁で除外され、除外件数が出る |
| 23 | 実行直前に実体が現れた画像 | 削除されず、`is_missing = 0` に戻る |
| 24 | v3 DBをM5で開く | バックアップ後にv4適用。件数が変わらない |
| 25 | 21,622枚の回帰 | M4の目標を悪化させない |
| 26 | ビューアで実ファイルを削除して開く | 登録ルート到達時にそのファイルがmissingになる |
| 27 | 親ディレクトリが無い状態でビューアを開く | 登録ルート到達時はmissingになる |
| 28 | NAS未マウントでビューアを開く | missingにならない |
| 29 | 複数実体の代表がmissing | 別の実在行で表示が続く |
| 30 | 実ファイルがあるがデコード失敗 | missingにならない |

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

# 並び方向
MADOBE_DATA_ROOT=/tmp/madobe-m5-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m5-cache \
  .build/Build/Products/Release/MadobeBench --sorts

# 代表選択・missingフィルタ
MADOBE_DATA_ROOT=/tmp/madobe-m5-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m5-cache \
  .build/Build/Products/Release/MadobeBench --filters /tmp/madobe-m5-empty

# 旧missingデータの修復（合成ファイル）
MADOBE_DATA_ROOT=/tmp/madobe-m5-repair \
MADOBE_CACHE_ROOT=/tmp/madobe-m5-cache \
  .build/Build/Products/Release/MadobeBench --repair 21622

# パージ（使い捨てDB。元ファイルは作らない）
MADOBE_DATA_ROOT=/tmp/madobe-m5-purge \
MADOBE_CACHE_ROOT=/tmp/madobe-m5-cache \
  .build/Build/Products/Release/MadobeBench --purge 21622
```

実ファイルの修復・パージは、計測用の一時フォルダにコピーした画像だけで行う。実ライブラリでは実行しない。

### 12.5 signpost

| signpost | 意味 |
| --- | --- |
| `missing.repair` | 修復の1バッチ |
| `viewer.missingConfirm` | ビューア起点のmissing確認と更新 |
| `missing.purge.plan` | パージ候補の取得と再確認 |
| `missing.purge.execute` | DB削除の1トランザクション |
| `missing.purge.cache` | サムネイル・デコードキャッシュの削除 |
| `finder.reveal` | Finder表示の組み立てと実行 |

既存の `library.open`、`library.query`、`search.query`、`viewer.navigation`、`thumbnail.load`、`image.downsample`、`scan.auto` 等は継続する。

## 13. リスクと対応

| リスク | 影響 | 対応 |
| --- | --- | --- |
| 登録解除で実在画像をmissingのまま残す | サムネイル・ビューアが使えない | `removeFolder` から `is_missing = 1` を削除。テストで確認 |
| 代表選択の変更で一覧性能が悪化する | グリッドが重い | `liveFileCount` は索引を使う相関サブクエリ。21,622件で計測し、悪化時は遅延取得に切る |
| 古いmissing行が実在するのに修復されない | 誤って「実体なし」に見える | 起動後バックグラウンド修復。到達不能は次回再試行。パージ前にも実在再確認 |
| 修復が起動をブロックする | 起動が遅い | 200件バッチ、`Task.detached`、メインアクターではDB更新だけ |
| 修復がNASオフラインで毎回走る | 起動後の負荷 | 完了記録を立てない間だけ再試行。候補は `folder_id IS NULL AND is_missing = 1` に限定 |
| パージが実在画像を消す | データ喪失 | 候補は全行missingのみ。実行直前の実在確認＋トランザクション内の `NOT EXISTS` 再確認。テストで確認 |
| パージ中に実体が現れる | データ喪失 | 削除直前の再確認。対象から外す |
| 到達不能なNASを「確認済みの不在」と誤判定する | 大量パージ | 親ディレクトリの存在を必須にする。到達不能は除外し、件数を表示 |
| コレクションの位置詰めでUNIQUE制約に衝突する | パージ失敗 | 既存の2相更新（offsetで逃がしてから連番）を使う。複数コレクションのテスト |
| FTSに削除行が残る | 検索結果が残る | v3のDELETEトリガーを維持し、パージ後の検索テストを追加 |
| サムネイルキャッシュが残る | 不要な容量・古い表示 | sha256の全サイズを削除。メモリキャッシュも消す。他sha256が残ることをテスト |
| Finder表示でmissingパスを出す | 存在しないファイルを表示 | `is_missing = 0` の行だけを使う。全行missingは無効 |
| ビューアの読み込み失敗をmissingにしすぎる | 破損・一時エラーを「実体なし」にする | 実ファイルの不在を確認できたときだけmissingにする。デコード失敗では変更しない |
| NAS未マウントでビューア起点missingになる | 大量の誤missing | 登録フォルダのルート到達を必須にする。ルートが無ければ触らない |
| 親フォルダ欠落をmissingにしない | サブフォルダ削除を拾えない | ルート到達時は親ディレクトリ欠落も対象にする（2026-11-05承認） |
| 未登録ファイルをビューア起点でmissingにする | NAS切断中の誤判定 | `folder_id` が NULL のファイルは対象外。再スキャンで確定する |
| 複数実体の代表だけmissingになる | 表示が止まる | 1ファイル単位でmissingにし、`reloadItems()` で別の実在行へ代表を切り替える |
| ビューアの失敗で同じパスを何度も確認する | 無駄なstat・DB更新 | 同一パスの確認中はスキップし、missing化後は `isSourceAvailable` で再確認しない |
| 実在パスの先読みが間に合わない | サブメニューが出ない | 代表1件にフォールバック。重複画像は少数の前提。GUIで確認 |
| 一覧に全パスを載せてメモリが増える | RSS増 | `LibraryItem` は件数だけ。パスは重複画像のみLRUキャッシュ |
| 既存の保存値が昇順ケース追加で壊れる | 並びが変わる | 既存 `addedAt` / `fileDate` を「新しい順」として残す。復元テスト |
| 100件超の確認が形骸化する | 誤操作 | チェックボックスを必須にし、削除ボタンを無効化。UIテストは純粋関数で確認 |
| パージの取り消しができない | 誤削除 | 確認シートで明記。元ファイルは消さない。自動パージはしない |
| 旧データ修復とパージの競合 | 実在画像を消す | パージ候補の再確認で実在行を除外。修復とパージは同じ実在判定を使う |
| 既存テストの期待値変更 | 回帰 | `removeFolder` のテストを新仕様に更新。M5-1の時点で全テストを通す |
| `app_state` 追加で移行が重くなる | 起動が遅い | `CREATE TABLE` 1つだけ。21,622件で1秒以内を確認 |
| ベンチが実データを壊す | データ喪失 | `MADOBE_DATA_ROOT` / `MADOBE_CACHE_ROOT` を必須にし、実ライブラリでは実行しない |

## 14. 前提・確認事項

実装前に決め切れないものは、実装中に数値を取って判断する。

- `view_history` / `images_metadata` は現行スキーマに無いため、`images` 行の削除に含める（SPEC §9.6に明記済み）。独立テーブルを新設しない
- パージの閾値100件は仮置き。実データで調整する
- 実体なしのパージはファイル行0件の画像も対象にする。対象外にしたい場合は実装前に変更する
- 実在パスのサブメニューは、一覧更新後のバックグラウンド先読みを前提にする。未取得時は代表1件にフォールバックする
- 修復の完了記録は、到達不能な候補が残る間は立てない。次回起動で再試行する
- フォルダ登録解除後も `folder_id` が NULL の行は残る。同じフォルダを再登録して走査すると、パス一致で更新される
- Finder表示はフルスクリーンでも使える。オーバーレイの表示状態は変えない
- ビューア起点の自動missingは、登録フォルダのルートが到達可能な場合だけ行う。NAS未マウント時は行わない（2026-11-05承認）
- 親ディレクトリが無い場合も、登録ルートが到達可能ならmissingにする（2026-11-05承認）
- `folder_id` が NULL の未登録ファイルはビューア起点の自動missing対象外。登録フォルダの再スキャンで確定する
- パージでは、未登録ファイルでもローカルボリュームまたはマウント中の `/Volumes/<name>` の到達性を確認し、確認済みの不在なら対象にする
- ビューア起点のmissing確認は、デコード失敗後にだけ行う。サムネイル生成失敗からは行わない
- パージ後の `VACUUM` は行わない。DBサイズの縮小が必要になったら別途検討する
- 旧M1サムネイルキャッシュはsha256が不明なためパージ対象外。既存の移行・掃除に任せる
- 修復・パージの進捗表示は最小限にする。大量件数でUIが重い場合は、進捗の更新頻度を落とす
- ベンチの `--purge` は使い捨てDBだけを対象にし、実ライブラリでは実行しない

## 15. 進捗

2026-11-05：M5の仕様を `docs/SPEC.md` に反映し、本プランを作成。ユーザー承認済み。`release.sh` のRelease配置を安全側に修正。

2026-11-05：M5-1完了。`Migrations` v4（`app_state`）と `v3OnlyMigrator`、`removeFolder` の `is_missing` 非変更、代表ファイル選択の実在優先・登録フォルダ優先・登録順、`LibraryItem.liveFileCount`、`MissingRepairEngine` / `MissingRepairCoordinator` とサイドバーの修復進捗、`isSourceAvailable` の整理を追加。v3→v4移行でバックアップを作成し、既存データを保持することを確認。`xcodebuild test` で153件成功。21,622件の合成DB（Release、3回）で「すべて」63.2／76.9／64.2ms（中央値64.2ms）、フォルダ63.8／63.9／63.9ms、実体なし2.7／2.6／2.6ms。v3→v4の `db open` はバックアップ・移行込み134.3ms（初回）、移行後の再オープン7.0ms／2.3ms。GUIでの登録解除後の表示、実データの修復、NAS未接続時の再試行はユーザー確認待ち。push済み。

2026-11-05：M5-2完了。`LibrarySortOrder` に `addedAtAscending` / `fileDateAscending` を追加し、既存の `addedAt` / `fileDate` は新しい順のまま残した。並び替えメニューのラベルを「追加日時（新しい順／古い順）」「ファイル日時（新しい順／古い順）」に変更。`MadobeBench --sorts` を追加。`xcodebuild test` で156件成功。21,622件の合成DB（Release、3回）の中央値は、追加日時（新しい順）61.5ms、追加日時（古い順）57.4ms、ファイル日時（新しい順）62.2ms、ファイル日時（古い順）61.5ms。既存の `addedAt` / `fileDate` の保存値が新しい順として復元されることをテストで確認。GUIのメニュー表示・並び替え操作はユーザー確認待ち。push済み。

2026-11-05：M5-3完了。`fetchLiveFilePaths` で実在行だけのパスを取得し、`LibraryItem.liveFileCount > 1` の画像を一覧更新後に最大128件まで先読みするようにした。`FinderRevealPlan` で単一パス・複数パス（サブメニュー）・複数画像（代表の集合）・対象なし（無効）を組み立て、グリッドとビューア（フルスクリーン含む）のコンテキストメニューに「Finderに表示」を追加。`xcodebuild test` で164件成功。一覧クエリはM5-1から変更していない。実在パス取得の単体時間計測は未実施。GUIのメニュー表示、Finderで選択されること、フルスクリーンでの操作はユーザー確認待ち。push済み。

2026-11-05：M5-4完了。ビューアのデコード失敗時に、登録フォルダのルート到達と対象ファイルの不在を確認できた場合だけ、そのファイル行を missing にする `confirmMissingFromViewer` を追加。親ディレクトリが無い場合もルート到達時は対象にし、NAS未マウント相当のルート欠落・実ファイルありのデコード失敗・未登録ファイルは対象外にした。複数実体では失敗した代表だけを missing にして、別の実在行へ再表示する。`xcodebuild test` で171件成功。missing確認の単体時間計測は未実施。GUIでビューアからmissingへ移る動作、NAS未マウント時の非変更、複数実体の再表示はユーザー確認待ち。push済み。

2026-11-05：ビューア起点のmissing確定後にサイドバー件数が一部0になる問題を修正。原因は、`ViewerWindow` の `.task` が missing 化後の再読込でキャンセルされ、`refreshCounts` が `CancellationError` を通常のエラーとして握りつぶしたまま、フォルダ・タグ・コレクションを集計する前の部分的な `counts` を代入していたこと。`refreshCounts` はキャンセル時に代入せずに戻るようにし、ビューアからの missing 確定と件数更新はビューアのタスクから切り離して実行するよう変更。`xcodebuild test` で172件成功。ユーザー確認待ち。push済み。

2026-11-05：M5-5完了。`fetchMissingPurgeCandidates`、`MissingPurgePlanner`（実ファイル・親ディレクトリ・登録フォルダルートの再確認）、`purgeMissingImages`（一時テーブル、実在行の再確認、コレクション位置詰め、FTSトリガー、1トランザクション）、サムネイル全サイズとデコードキャッシュの削除、サイドバー／ツールバーの入口、`MissingPurgeSheet`（件数・除外件数・100件超のチェック）を追加。`xcodebuild test` で179件成功。DB削除・キャッシュ削除・ストア経由のパージと件数更新を単体テストで確認。GUIの入口、確認シート、実行後の件数・コレクション順、100件超のチェック、実NASでの安全弁はユーザー確認待ち。push済み。

2026-11-05：パージで「未登録ファイル＋親ディレクトリなし」が必ず「到達できない」になる問題を修正。未登録パスは、ローカルボリュームまたはマウント中の `/Volumes/<name>` が到達可能なら、親ディレクトリの欠落を確認済みの不在として扱うようにした。NAS未マウント時は従来どおり対象外。`xcodebuild test` で179件成功。push済み。

2026-11-05：M5-6完了。`docs/MEASURE-M5.md` にv3→v4移行、一覧・検索・並び方向の回帰、21,622件の修復、21,622件のパージ、テスト179件、未確認項目を記録。`MadobeBench` に `--repair` / `--purge` を追加。21,622件の修復は中央値245.7ms、パージは候補取得18.5ms・再確認67.8ms・DB削除135.7ms（いずれも合成データ、Release）。GUIの通し確認、実NAS、Finder表示時間、ビューア起点missingの単体時間、キャッシュ削除時間、バックアップからの手動復元は未確認。push済み。

- [x] M5-1 missingの定義・表示・既存データ修復
- [x] M5-2 並び順の方向
- [x] M5-3 Finderに表示
- [x] M5-4 ビューア起点のmissing確定
- [x] M5-5 実体なしのパージ
- [x] M5-6 受け入れ計測・仕上げ
