# M6 実装プラン：動画（MP4）対応

- 対象SPEC：`docs/SPEC.md` v0.1（§2 スコープ、§3 設計原則、§4 技術スタック、§5 モジュール、§6 データモデル、§7 走査、§8 サムネイル、§9.1 メインウィンドウ、§9.2 ビューア、§9.3 キーボードショートカット、§9.4 スライドショー、§9.5 Finderに表示、§9.6 実体なしのパージ、§10 生成メタデータ、§11 拡張候補、§12 M6）
- 入力：`spec-m6-video-draft.md`（2026-11-09 時点の差分提案）
- 前提：M5完了・mainへマージ済み。`M6` ブランチで作業する。作業ツリーには未追跡の `spec-m6-video-draft.md` がある
- 参考：`docs/PLAN-M5.md`（missingの定義・代表ファイル選択・パージ）、`docs/MEASURE-M5.md`（M5の実測と未確認項目）
- 作成日：2026-11-09
- 状態：M6-1〜M6-7完了（2026-11-09、GUI確認待ち項目あり）

## 1. ゴールと受け入れ

M6では、ComfyUI等で生成したMP4を、画像と同じフォルダ・同じライブラリ・同じ操作で扱えるようにする。対応形式はMP4のみとし、走査、ポスターフレームのサムネイル、AVPlayerによる簡易再生、スライドショーでの再生を追加する。あわせて、動画と無関係の小物として、インスペクタの全パス表示（CR-4）とキーボードショートカット一覧（CR-5）を入れる。

M6の受け入れ（SPEC §12 M6）：

1. MP4を含むフォルダを登録／再スキャンすると、動画が画像と混ざってグリッドに表示され、再生時間のバッジが付く
2. ビューアで動画の再生・一時停止・シーク・ループができる。前後のアイテムへの送りは従来どおり
3. 動画をコレクションへ追加でき、★・タグ・お気に入りが画像と同じに使える
4. 動画ファイルを削除して再スキャンすると「実体なし」になり、パージでDBとポスターフレームのキャッシュが消える
5. NAS未マウントの状態で、動画が新たに「実体なし」にならない
6. 複数パスを持つ画像で、インスペクタに登録されている全パスが表示され、missingのパスが区別できる
7. `?`キーとヘルプメニューの両方からショートカット一覧シートが開き、表示される割り当てがSPEC §9.3と一致している
8. v4→v5移行で既存の画像ライブラリのデータが保持され、一覧・検索の回帰数値が目標内にある

非機能の受け入れ：

- v4→v5の移行は既存方式（移行前バックアップ、直近3世代保持、失敗時中止）に従い、画像・★・タグ・お気に入り・コレクションを失わない
- 既存画像のグリッド、検索、ビューア送り、スライドショーを悪化させない
- 動画のハッシュ計算・ポスターフレーム生成はバックグラウンドで行い、既存のUI操作をブロックしない
- 新しい依存ライブラリを追加しない（GRDB 7.12.0のみ。AVFoundation／AVKitはOS標準）
- 動画の生成メタデータ抽出、メディア種別の絞り込み、グリッドでの再生、MOV／WebM対応は行わない

## 2. このプランで決めたこと

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| 対応形式 | MP4のみ。H.264／HEVCでAVFoundationが再生できるものを対象にする。MOV／WebMは対象外 | spec-m6 §1、2026-11-09決定 |
| 動画の判定 | 拡張子`mp4`のファイルを動画として扱い、`AVURLAsset`で情報を取得する | 走査対象の拡張子で判定する現行方式に合わせる |
| 情報取得できないMP4 | 走査エラーとして記録し、DBに登録しない。次回走査で再試行する | `images.width/height`がNOT NULLのため、寸法不明の行を作らない |
| 尺が不明な動画 | 映像サイズが取れれば登録し、`duration_ms`はNULLにする。再生時間バッジは出さず、スライドショーは間隔で送る | 尺の欠損だけで動画を登録できないのは過剰なため |
| 映像サイズ | 映像トラックの`naturalSize`に`preferredTransform`を適用し、回転後の幅・高さを四捨五入して入れる | 画像のEXIF回転と同じ見え方にする |
| 尺の単位 | `duration_ms`（ミリ秒、Int64、NULL可）。秒は四捨五入してミリ秒に変換する | SPEC §6、表示とスライドショーで同じ値を使う |
| DB | マイグレーション`v5`で`images.media_type`（TEXT NOT NULL DEFAULT 'image'、CHECKでimage/video）と`images.duration_ms`（INTEGER NULL）を追加する。v1〜v4は凍結 | SPEC §6.2、既存のマイグレーション方針 |
| 既存行 | `media_type='image'`、`duration_ms=NULL`。画像の件数・内容は変えない | v4からの移行を無損失にする |
| `media_type`の単位 | ファイル行ではなく`images`（内容）の列。動画も`images`の行として扱う | コレクション・タグ・★・履歴を画像と共通にする |
| 生成メタデータ | 動画は`metadata_state=2`（parametersなし）、プロンプト列はNULL、`metadata_parser_version=0`。PNGパーサを呼ばない | SPEC §10.1、M6では抽出しない |
| 走査の共通性 | 動画も内容SHA-256、差分判定、移動追従、missing、大量missingの安全弁を画像と同一に適用する | SPEC §7 |
| サムネイル | ポスターフレームを`AVAssetImageGenerator`で1枚抽出する。位置は総時間の10%（上限1秒）。抽出失敗時は先頭フレームへフォールバック | 黒フレームを避ける。spec-m6 §4 |
| サムネイルの保存 | 画像と同じ`~/Library/Caches/Madobe/thumbs/v2/<sha先頭2文字>/<sha>_<256/512>.jpg`。動画専用ディレクトリは作らない | 既存のパージ・容量管理をそのまま効かせる |
| サムネイルの形式 | JPEG固定。長辺256／512の2段。アニメーションしない | SPEC §8.1 |
| グリッドのバッジ | 動画のセルに再生アイコン＋再生時間を表示する。尺がNULLなら時間は出さず、動画アイコンだけにする | SPEC §9.1。動画であることが一目で分かる |
| バッジの位置 | 右下に置く。左下の★・お気に入り、右上のmissing／オフライン表示と重ねない | 既存バッジとの衝突を避ける |
| ビューアの実装 | `AVPlayerLayer`を`NSViewRepresentable`でホストし、再生コントロールはSwiftUIで作る。AVKitの`VideoPlayer`は使わない | シーク・ループ・ミュート・キー操作を既存ビューアに合わせて制御するため |
| 動画の表示 | 黒背景に全体フィット。画像用の表示モード（全体／幅／原寸）は動画に適用しない | SPEC §9.2 |
| 再生の既定 | 開いたら自動再生、ループON、ミュートしない | 2026-11-10変更（当初はループOFF） |
| ループ・ミュートの保存 | 保存しない。ビューアを開いている間だけの状態とし、次に開くと既定へ戻る | 設定項目を増やさない。SPEC §9.7 |
| 再生／一時停止キー | `P`。画像では何もしない（キーは消費する）。`Space`は従来どおりスライドショー | `Space`と競合させない。SPEC §9.3 |
| ビューアの失敗 | アセット読込・再生失敗時、§7.2の条件（登録ルート到達＋ファイル不在）を満たすときだけmissingを確定する。実ファイルがある非対応コーデック等ではmissingにしない | M5のビューア起点missingと同じ安全弁 |
| 動画の先読み | `ImageCache`のデコード・先読み対象にしない。AVPlayerが元MP4を直接読む。ポスターはディスクキャッシュのみ | 二重デコードとメモリ増を避ける |
| スライドショーの動画 | 1回再生し終わってから次へ進む。間隔は使わない。ループ設定は適用しない。手動送りで即中断 | 2026-11-09決定 |
| スライドショーの一時停止 | `Space`の一時停止・再開に合わせて動画も一時停止・再開する | 画面と音がずれないようにする |
| 尺がNULLの動画のスライドショー | 画像と同じく設定間隔で次へ進む | 再生終了を検知できないため |
| インスペクタの全パス | 選択中1件について、missingを含む全`image_files`行を取得して一覧表示する。missingは「実体なし」の印を付ける。表示だけを変え、代表ファイル選択・実体判定は変えない | spec-m6 §9、CR-4 |
| 全パスの取得 | `fetchFilePaths(imageIDs:)`を追加し、選択中画像だけオンデマンド取得する。最大64件のLRUキャッシュを持つ。一覧更新時にキャッシュを破棄する | 全画像・全パスを常時メモリに載せない |
| ショートカット一覧 | `KeyboardShortcutCatalog`を単一のデータ源にし、ビューア／グリッドの2セクションをシートに表示する。内容はSPEC §9.3の表と同じ | CR-5 |
| 一覧の開き方 | `?`キー（ビューア・グリッド）とヘルプメニューの「キーボードショートカット」。`?`はテキスト入力中に開かない | spec-m6 §10 |
| シートの表示先 | リクエストしたウィンドウ（キーウィンドウ）にだけシートを出す。ウィンドウ番号で照合する | メインとビューアの両方が開いていても二重に出さない |
| テスト | Swift Testing。既存179件を維持し、動画の走査・移行・ポスター・再生状態・スライドショー・全パス・一覧を追加 | 既存構成に合わせる |
| 計測 | `MadobeBench`に`--posters <folder>`と`--seed-videos N`を追加し、既存の`--filters`／`--search`／`--sorts`で回帰を測る | 実装と同じコードで測る |
| ドキュメント | `docs/MEASURE-M6.md`を追加し、実測値と未確認項目を記録する | AGENTS.md §3 |

### 2.1 spec-m6との差分・読み替え

- 現行コードのビューアにはフィルムストリップが未実装。M6ではフィルムストリップ自体を追加しない（SPEC §9.2の既存記載との差分はM6の範囲外として報告する）。画像と動画が混在したときの送り順は、現在の`library.items`の順序をそのまま使う。
- spec-m6の「インスペクタの全パス表示」は、既存の`fetchLiveFilePaths`（実在行だけ）をそのまま広げず、missingを含む`fetchFilePaths`を新設する。Finderに表示の対象は従来どおり実在行だけとし、挙動を変えない。
- spec-m6の「キーボードショートカット一覧」は、SPEC §9.3の表をそのまま表示する。`P`と`?`をSPECに追加したうえで、カタログのテストで表と同じ項目を持つことを確認する。
- 動画の生成メタデータ抽出は、MP4の埋め込み形式が未確定のため行わない。プロンプト検索の対象にもしない（SPEC §10.1）。

## 3. やらないこと（M6の非目標）

- MOV／WebM、AVFoundationが再生できない形式の対応
- 動画の編集・変換・結合、フレームの静止画としての切り出し保存
- 動画の生成メタデータ抽出、プロンプト検索、モデル／Seed／LoRAの抽出
- メディア種別（動画だけ）の絞り込み、サイドバーの動画専用行
- グリッドでの動画再生、ホバープレビュー、アニメーションサムネイル
- アニメーションGIF／APNGの再生
- 動画の音声波形表示、音量調整、再生速度変更、チャプター、字幕
- ビューアのフィルムストリップ新設
- 動画のドラッグ＆ドロップ以外の新しい操作方法
- 動画専用のサムネイルキャッシュディレクトリ、別のパージ経路
- ループ・ミュート設定の永続化、スライドショーとは別の動画用タイマー
- フルスクリーン動画のピクチャ・イン・ピクチャ、AirPlay、外部ディスプレイ制御
- 動画ファイルの削除・移動・変換。Finderに表示はFinderを開くだけ
- 既存の画像用表示モード（幅フィット／原寸）の動画への適用
- 新しい依存ライブラリの追加

## 4. M5からの移行方針

### 4.1 ライブラリデータ

M5のDB（v4）には`media_type`と`duration_ms`がない。M6初回起動でv5を適用し、既存行を画像として扱う。

| 種別 | 移行 |
| --- | --- |
| `folders` / `image_files` / `images` / `tags` / `image_tags` / `collections` / `collection_items` | 変更なし。v5適用後も件数・内容が同じ |
| `images.media_type` | 新規列。既存行は`'image'` |
| `images.duration_ms` | 新規列。既存行はNULL |
| `images_fts` | 変更なし。v5では触らない |
| `app_state` | 変更なし |
| `image_files.is_missing` | マイグレーションでは変更しない |
| `UserDefaults`の並び順・ターゲットコレクション・グリッド設定・スライドショー設定 | そのまま引き継ぐ |
| サムネイルディスクキャッシュ | 画像は変更なし。動画のポスターは同じキャッシュに追加される |

### 4.2 スキーマとバックアップ

- `Migrations`に`v5`を追加し、`allIdentifiers`に`v5`を足す。v1〜v4は凍結する
- `v5SQL`は次の2列だけを追加する

```sql
ALTER TABLE images ADD COLUMN media_type TEXT NOT NULL DEFAULT 'image'
  CHECK (media_type IN ('image', 'video'));
ALTER TABLE images ADD COLUMN duration_ms INTEGER;
```

- `DatabaseBackup`はM5で一般化済みの「未適用の版がある既存DBで`VACUUM INTO`」をそのまま使う。新規DBではバックアップしない
- テスト用に`Migrations.v4OnlyMigrator`を追加し、v4 DBからの移行を再現できるようにする
- v5の再適用が冪等であること、v4の件数・内容が変わらないことをテストする
- メディア種別の絞り込みはM6で追加しないため、`media_type`の索引は作らない

### 4.3 コードの置き換え

| M5 | M6 |
| --- | --- |
| `ImageRecord`（media_type／duration_msなし） | 2列を追加。`MediaType` enumを追加 |
| `ScanFileInsert`（画像の寸法・形式のみ） | `mediaType`と`durationMS`を追加 |
| `ScanCoordinator.prepareOne`（同期） | 動画のAVFoundation読み込みのため`async`へ変更。画像は従来どおり |
| `ScanRules.supportedExtensions`（png〜gif） | `mp4`を追加。`isVideo`判定を追加 |
| `ImagePropertiesReader`（画像のみ） | 画像用は維持し、`VideoPropertiesReader`を追加。`prepareOne`で振り分ける |
| `LibraryDatabase.insertImage`（画像の列のみ） | `media_type`／`duration_ms`を書き込む。動画のメタデータは`.none`固定 |
| `LibraryDatabase.fetchItems`（画像の列のみ） | `i.media_type`／`i.duration_ms`を選択し、`LibraryItem`へ渡す |
| `LibraryItem`（画像の属性のみ） | `mediaType`と`durationMS`を追加 |
| `ThumbnailStore.thumbnailData`（画像のみ） | `mediaType`を受け取り、動画は`VideoPosterGenerator`へ振り分ける |
| `ThumbnailGenerator`（ImageIO） | 画像用は維持。動画用の`VideoPosterGenerator`を追加 |
| `ThumbnailCell`（画像バッジのみ） | 動画の再生時間バッジとプレースホルダを追加 |
| `InspectorView`（代表パス1件） | 全パス一覧とmissing表示。プレビューはポスターを使う |
| `ViewerWindow`（画像のみ） | 動画の再生ビュー、コントロール、`P`、全画面、失敗時missing確認を追加 |
| `ViewerState`（表示状態のみ） | 動画のループ・ミュートの一時状態を追加 |
| `SlideshowController`（タイマーのみ） | 動画の「再生終了待ち」と一時停止・再開を追加 |
| `SlideshowEngine` | 動画の種別を扱う純粋な定義を追加 |
| `LibraryDatabase` | `fetchFilePaths(imageIDs:)`を追加 |
| `LibraryStore` | 全パスキャッシュ、一覧更新時の破棄、ショートカット一覧の状態を追加 |
| `MadobeApp` | ヘルプメニューの「キーボードショートカット」を追加 |
| `Tools/library-benchmark.swift` | `--posters`、`--seed-videos`を追加 |
| `project.yml` | 追加依存なし。MadobeBenchに動画プロパティ／ポスター生成のファイルを追加。新規ファイルがアプリ・テスト・ベンチの対象に入ることを確認 |

### 4.4 既存挙動の変更点

- フォルダ走査の対象に`mp4`が増える。画像だけのフォルダの走査結果は変わらない
- グリッドに動画が混ざる。動画のセルには再生時間バッジが付く
- 動画をビューアで開くと自動再生する。音声トラックがあれば既定で音が出る（ミュート可能）
- ビューアで動画に`P`を押すと再生／一時停止する。画像では`P`は何もしない
- スライドショーで動画に当たると、間隔ではなく再生終了で次へ進む
- インスペクタのパス欄が、代表1件から全パス一覧に変わる。missingの行には印が付く
- ビューア・グリッドで`?`を押すとショートカット一覧が出る。ヘルプメニューからも開ける
- 既存画像のDB・サムネイル・評価・タグ・コレクション・履歴は変わらない

## 5. M6-1：DB v5と走査

### 5.1 スキーマ

`Database/Migrations.swift`に`v5`を追加する。SQLは§4.2の2列。`v5SQL`は既存行の値を書き換えない。`v5`適用後に`images`の件数、`image_files`の件数、`images_fts`の検索結果が変わらないことをテストする。

`Database/Models.swift`に次を追加する。

```swift
enum MediaType: String, Codable, CaseIterable, Sendable {
    case image
    case video
}
```

`ImageRecord`に`mediaType: String`（または`MediaType`）と`durationMS: Int64?`を追加し、CodingKeysを`media_type`／`duration_ms`にする。`LibraryItem`にも`mediaType: MediaType`と`durationMS: Int64?`を追加する。

`ScanFileInsert`に`mediaType`と`durationMS`を追加する。`LibraryDatabase.insertImage`のINSERTに2列を足し、`applyUpdate`で既存画像の`sha256`が見つかった場合は既存の`media_type`を変更しない（内容が同じなら種別も同じため）。新規画像だけ`mediaType`を書く。

### 5.2 走査対象と動画プロパティ

`Scanner/ScanRules.swift`の`supportedExtensions`に`"mp4"`を追加し、`isVideo(_:)`を追加する。

`Scanner/VideoPropertiesReader.swift`を追加する。

```swift
struct VideoProperties: Sendable, Equatable {
    let width: Int
    let height: Int
    let durationMS: Int64?
    let format: String
}

enum VideoPropertiesReader {
    static func read(url: URL) async -> VideoProperties?
}
```

実装：

1. `AVURLAsset(url:)`を作る
2. `load(.isPlayable)`と`load(.duration)`、映像トラックの`load(.naturalSize)`／`load(.preferredTransform)`を非同期で読む
3. `isPlayable == false`、映像トラックがない、幅・高さが0の場合は`nil`
4. `naturalSize.applying(preferredTransform)`の絶対値を四捨五入して幅・高さにする
5. `duration.seconds`が有限で正なら`Int64((seconds * 1000).rounded())`、それ以外は`nil`
6. `format`は`"mp4"`

`ScanCoordinator.prepareOne`を`async`にし、`ScanRules.isVideo(file.url)`で分岐する。動画は`VideoPropertiesReader.read`、画像は従来の`ImagePropertiesReader.read`を使う。どちらも読み込み後に`FileStat.read`で再確認し、ハッシュ計算中にファイルが変わった場合の2回再試行は維持する。

動画のメタデータは`(nil, .none)`を返し、`metadata_parser_version`は0にする。動画で`VideoPropertiesReader`が`nil`を返した場合は`PrepareFailure(path:, reason: "動画を読み込めません")`として走査エラーにし、DBに登録しない。

### 5.3 `LibraryItem`とクエリ

`LibraryDatabase.fetchItems`のSELECTに`i.media_type`と`i.duration_ms`を追加し、`makeItem`で`MediaType(rawValue:) ?? .image`と`durationMS`を渡す。`fetchItems`の代表ファイル選択、missing、並び順、件数は変更しない。

`Tests/TestSupport.swift`の`insertImage`に`mediaType: String = "image"`と`durationMS: Int64? = nil`を追加し、生SQLのINSERTに列を足す。既存テストの呼び出しはデフォルト引数で動くようにする。

### 5.4 テスト

- v4→v5で`media_type='image'`、`duration_ms=NULL`になり、件数・評価・タグ・コレクション・FTSが変わらない
- v5を再適用しても壊れない
- 新規DBで`images`の列に`media_type`／`duration_ms`がある
- 画像だけのフォルダの走査結果がM5と同じ
- MP4を含むフォルダで、動画が`media_type='video'`、`format='mp4'`、寸法・尺が入る
- 回転情報付きのMP4で幅・高さが回転後になる
- 尺が取得できない動画でも、寸法が取れれば`duration_ms=NULL`で登録される
- 開けないMP4は走査エラーになり、DBに登録されない。次回走査で再試行される
- 動画の`metadata_state=2`、プロンプト列NULL、`images_fts`でヒットしない
- 動画の重複内容・移動追従・missing・大量missingの安全弁が画像と同じ
- 動画のパージでDB行とポスターキャッシュが消える（M6-2以降と合わせて確認）

テストフィクスチャ：

- `Tests/TestVideoFactory.swift`を追加し、`AVAssetWriter`で短いMP4（例：0.5〜1秒、16×16、H.264）を一時フォルダに書き出す。音声なしと音声ありを用意する
- 生成したMP4で寸法・尺・ポスターフレーム・走査をテストする。外部のサンプル動画には依存しない

## 6. M6-2：ポスターフレームとグリッド

### 6.1 ポスターフレーム生成

`Thumbnail/VideoPosterGenerator.swift`を追加する。

```swift
enum VideoPosterGenerator {
    static func generateJPEG(
        for url: URL,
        longEdge: Int,
        durationMS: Int64?,
        quality: Double = 0.8
    ) async -> Data?
}
```

処理：

1. `AVURLAsset`から`AVAssetImageGenerator`を作る
2. `appliesPreferredTrackTransform = true`、`maximumSize = CGSize(width: longEdge, height: longEdge)`
3. `requestedTimeToleranceBefore/After`は既定（高速側）とし、正確なフレームにこだわらない
4. 抽出位置は`durationMS`があれば`min(1.0, durationSeconds * 0.1)`秒、なければ0秒
5. `image(at:)`でCGImageを取得し、既存のJPEGエンコード処理（`CGImageDestination`、品質0.8）でDataにする
6. 指定位置で失敗したら0秒で1回だけ再試行する
7. それでも失敗したら`nil`

`ThumbnailGenerator`のJPEGエンコード部分を共通化し、画像と動画で同じ品質・形式にする。`ThumbnailStore.thumbnailData`に`mediaType: MediaType`を追加し、`.video`なら`VideoPosterGenerator`、`.image`なら従来の`ThumbnailGenerator`を呼ぶ。

- メモリキャッシュのキーは`"\(sha256)_\(longEdge)"`のまま。動画と画像で同じ内容ハッシュになることはない
- 旧M1キャッシュの移行は画像だけ行う。動画では`migrateLegacy`を呼ばない
- ディスクキャッシュの保存先・命名・パージ・容量管理は変更しない
- 生成は`Task.detached(priority: .utility)`または同等の低優先度で行い、グリッドのスクロールを待たせない

### 6.2 グリッドの表示

`Views/ThumbnailCell.swift`を変更する。

- `item.mediaType == .video`のとき、右下に`play.fill`と再生時間のカプセルを出す
- 再生時間の表記は`VideoDurationFormatter.string(milliseconds:)`で作る（例：`0:05`、`12:34`、`1:02:03`）。`durationMS`がnilなら時間を出さず、`play.fill`だけにする
- サムネイル未生成・生成失敗時は、動画なら`video`系のSF Symbolをプレースホルダに使う。missing／オフラインの既存表示を優先する
- `help`に「動画」「再生時間」を追加する
- グリッド上では再生しない。ホバー再生もしない

`Views/InspectorView.swift`のプレビューは`ThumbnailStore`に`mediaType`を渡し、動画はポスターを表示する。

### 6.3 テスト

- MP4から256／512のJPEGポスターが生成される
- 指定位置（10%・上限1秒）から抽出される（先頭が黒、少し進むと色が変わるテスト動画で確認）
- 尺がNULLでも先頭フレームから生成できる
- 壊れたMP4ではnilを返し、クラッシュしない
- 画像のサムネイル生成・旧キャッシュ移行が変わらない
- ディスクキャッシュのパスが画像と同じ規則になる
- 動画のパージで256／512のポスターが消える。他のsha256は残る
- `VideoDurationFormatter`の0秒、59秒、60秒、1時間以上、nil
- グリッドのセルにバッジが出る（GUI確認）

GUI確認（ユーザー確認待ち）：

- 動画と画像が混ざったグリッドで、動画にだけ再生時間バッジが付く
- スクロール中にポスター生成が始まっても引っ掛からない
- インスペクタのプレビューがポスターになる

## 7. M6-3：ビューア再生

### 7.1 再生コントローラ

`Views/VideoPlaybackController.swift`を追加する（`@MainActor @Observable`）。

状態：

```swift
enum VideoPlaybackStatus: Equatable, Sendable {
    case idle
    case loading
    case ready
    case playing
    case paused
    case ended
    case failed(String)
}
```

主なプロパティ：

- `player: AVPlayer`
- `status`
- `currentTimeSeconds: Double`
- `durationSeconds: Double?`
- `isLoopEnabled`
- `isMuted`
- `onPlaybackEnded: ((Int64) -> Void)?`
- `onBecameReady: ((Int64) -> Void)?`

処理：

1. `load(url:imageID:durationHint:autoplay:)`で`AVPlayerItem`を作り、`AVPlayer`に差し替える
2. `AVURLAsset.load(.isPlayable)`で再生可能か確認する。失敗・非対応なら`.failed`にし、呼び出し側へエラーを返す
3. `AVPlayerLayer`は`VideoPlayerView`が保持し、`player`を差し替える
4. `addPeriodicTimeObserver`（0.25秒）で`currentTimeSeconds`を更新する
5. `AVPlayerItemDidPlayToEndTime`で終了を検知する
   - ループON：0秒へシークして再生を続ける
   - ループOFF：`.ended`にして停止する。スライドショー中は`onPlaybackEnded`を呼ぶ
6. `AVPlayerItemFailedToPlayToEndTime`／`AVPlayerItem.status == .failed`で`.failed`にする
7. `seek(toFraction:)`、`togglePlayPause()`、`setLoop(_:)`、`setMuted(_:)`、`stop()`を用意する
8. `stop()`で再生を止め、タイマー・通知・`player`を片付ける。別アイテムへ移るときとビューアを閉じるときに必ず呼ぶ
9. 音声は`player.isMuted`で制御する。既定はfalse

`Views/VideoPlayerView.swift`は`AVPlayerLayer`を`NSViewRepresentable`でホストする。`videoGravity = .resizeAspect`、背景は黒。SwiftUI側のサイズ変更に追従する。

### 7.2 ViewerWindowへの組み込み

`Views/ViewerWindow.swift`を変更する。

- `currentItem.mediaType == .video`のとき、`content(size:)`は画像の`imageView`ではなく動画プレーヤーを表示する
- 動画の読み込みは`.task(id: videoRequest)`で行う。`videoRequest`は`imageID`、`sourcePath`、`isSourceAvailable`、`mediaType`、`slideshow.isActive`を含む
- 画像の`.task(id: loadRequest)`は`mediaType == .image`のときだけ実行する。動画を`ImageCache`へ渡さない
- `prefetch(around:)`の`imageRequest(for:)`は動画でnilを返す
- ビューアを開いたとき、`viewer.videoLoops = false`、`viewer.isVideoMuted = false`にする（既定）
- 動画のコントロールは下部に置く：再生／一時停止、シークバー、現在位置／総時間、ループ、ミュート
- シークバーは`0...durationSeconds`。ドラッグ中はプレビュー、離したら`seek`する。尺がnilのときは無効化する
- ループは`viewer.videoLoops`。スライドショー中は無効化し、「スライドショー中は1回再生」とhelpに出す
- ミュートは`viewer.isVideoMuted`。既定false。画像へ送るとき・閉じるときは`stop()`する
- 表示モードのPickerは動画では無効化する（黒背景の全体フィット固定）
- フルスクリーン中は既存どおり上部・下部バーを隠す。動画の最小コントロールはマウス移動時に表示し、一定時間で隠す。`P`と`Esc`は常に効く
- `onDisappear`で`video.stop()`する

再生開始・最初のフレーム表示後に、既存の`scheduleViewRecording`を呼ぶ。画像の`viewer.displayedImageID`と同じく、動画も表示済みとしてスライドショーへ通知する。

### 7.3 キー操作

`ViewerWindow.handleKey`に追加する。

- `P`：`currentItem.mediaType == .video`なら`video.togglePlayPause()`。画像なら何もせずキーを消費する
- `?`：ショートカット一覧を開く（M6-6）
- `Space`：従来どおりスライドショー。動画の再生／一時停止には使わない
- 左右・`J`／`K`：従来どおり前後送り。動画の再生は次のアイテムへ移った時点で止まる
- `Esc`：従来どおり。フルスクリーン中は解除、通常はビューアを閉じる

### 7.4 読み込み失敗とmissing

動画の読み込みに失敗した場合：

1. `library.isSourceAvailable(item)`がtrueのときだけ、`library.confirmMissingFromViewer(item:)`を呼ぶ
2. 登録フォルダのルートが到達可能で、対象ファイルが存在しない場合だけmissingになる（M5の条件をそのまま使う）
3. 実ファイルがあるのに再生できない場合（非対応コーデック、壊れたMP4等）はmissingにせず、「動画を再生できません」を表示する
4. missingになった場合は`reloadItems()`で代表が切り替わる。別の実在行があればその行で再読み込みする。全行missingなら「実体なし」表示になる

### 7.5 テスト

- `VideoPlaybackController`の状態遷移（idle→loading→ready→playing→paused→ended）
- ループONで終了時に0秒へ戻って再生が続く
- ループOFFで終了時に`.ended`になり、スライドショー中だけ`onPlaybackEnded`が呼ばれる
- `setMuted`が`player.isMuted`に反映される
- 別アイテムへ移ると前のプレーヤーが停止し、通知・タイマーが残らない
- `P`が動画だけで再生／一時停止になり、画像では状態を変えない（純粋なキー判定を関数に切り出してテスト）
- 動画の読み込み失敗で、ファイル不在＋ルート到達ならmissing、実ファイルありならmissingでない（既存`confirmMissingFromViewer`のテストを利用）
- `ImageCache`の先読みに動画が入らない
- 画像のビューア送り・表示モードが変わらない

GUI確認（ユーザー確認待ち）：

- 動画を開くと自動再生される。ループON、音声あり
- 再生／一時停止、シーク、ループ、ミュートが動く
- 前後送りで動画が止まり、次の画像／動画が表示される
- フルスクリーンで動画が再生でき、`P`と`Esc`が効く
- 実ファイルを消して開くと、登録ルート到達時だけ「実体なし」へ移る
- 実ファイルがある非対応MP4ではmissingにならず、エラー表示になる

## 8. M6-4：スライドショーの動画

### 8.1 SlideshowControllerの拡張

`Slideshow/SlideshowController.swift`に、動画の「再生終了待ち」を追加する。

`start(...)`に次のクロージャを追加する。

```swift
mediaKind: @escaping @MainActor (Int64) -> SlideshowMediaKind
videoDurationMS: @escaping @MainActor (Int64) -> Int64?
```

`SlideshowMediaKind`は`Slideshow/SlideshowEngine.swift`に追加する。

```swift
enum SlideshowMediaKind: Sendable, Equatable {
    case image
    case video
}
```

`noteDisplayed(imageID:)`の変更：

- 画像：従来どおりタイマーを開始する
- 動画で尺がある：タイマーを開始せず、`noteVideoFinished`を待つ
- 動画で尺がない：画像と同じくタイマーを開始する

`noteVideoFinished(imageID:)`を追加する。

- `isPlaying`、`!isPaused`、`!isTransitioning`、`imageID == currentImageID`を確認する
- 表示時間の計測を終了し、`advanceAutomatically()`を呼ぶ
- ループ設定は見ない（スライドショー中は常に1回で次へ）

`pause()`／`resume()`は既存のまま。ViewerWindowが`slideshow.isPaused`の変化を見て動画を一時停止／再開する。

`noteManualAdvance()`は既存のまま。ViewerWindowの`step`で`viewer.currentImageID`が変わり、動画の`.task`がキャンセルされて`stop()`する。これで手動送りは即座に中断する。

### 8.2 ViewerWindowとの連携

- `startSlideshow`の`start(...)`呼び出しに、`library.items`から作る`mediaKind`と`videoDurationMS`を渡す
- 動画の再生終了時に`slideshow.noteVideoFinished(imageID:)`を呼ぶ
- スライドショー中は動画のループを無効にする（`video.isLoopEnabled = false`）
- `slideshow.isPlaying`／`isPaused`の変化に合わせて、動画を再生／一時停止する。一時停止中に終了通知が来ても次へ進まない
- 動画の読み込み失敗は`slideshow.noteDisplayFailed(imageID:)`で次へ送る（既存の画像失敗と同じ）
- スライドショー停止後は、ビューアに残った動画を通常のループ設定で再開してよい。停止操作だけでは動画を止めない

### 8.3 テスト

- 画像だけのスライドショーが従来どおり間隔で進む
- 動画は`noteDisplayed`ではタイマーが始まらず、`noteVideoFinished`で1回だけ進む
- 動画の尺がNULLなら間隔で進む
- スライドショー中にループ設定がONでも、動画の終了で次へ進む
- 手動送りで動画が中断し、次のアイテムへ進む（ViewerWindowの`step`と組み合わせた状態テスト）
- 一時停止中は動画終了通知で進まず、再開後に進む
- 動画の失敗は`noteDisplayFailed`で次へ進む
- 最後の動画が終わったとき、末尾動作（ループ／停止／次のコレクション）が従来どおり効く

GUI確認（ユーザー確認待ち）：

- 画像→動画→画像の順で、動画だけ再生終了まで待って次へ進む
- 動画の再生中に`→`を押すと即座に次へ進む
- `Space`で一時停止すると動画も止まり、再開すると続きから再生される

## 9. M6-5：インスペクタの全パス表示（CR-4）

### 9.1 DBとストア

`Database/LiveFileQueries.swift`に次を追加する。

```swift
struct ImageFilePath: Sendable, Equatable {
    let path: String
    let isMissing: Bool
}

func fetchFilePaths(imageIDs: [Int64]) -> [Int64: [ImageFilePath]]
```

SQL：

```sql
SELECT image_id, path, is_missing
FROM image_files
WHERE image_id IN (...)
ORDER BY
  image_id ASC,
  is_missing ASC,
  CASE WHEN folder_id IS NULL THEN 1 ELSE 0 END ASC,
  folder_id ASC,
  id ASC
```

- `fetchLiveFilePaths`（Finder用、実在行のみ）は変更しない
- `LibraryStore`に`[Int64: [ImageFilePath]]`のLRU（上限64画像）と`filePaths(for:)`を追加する
- `reloadItems()`、missing確定、パージ、スキャン完了でキャッシュを破棄する。`dataRevision`を1つ増やし、インスペクタの`.task`のIDに含める
- 取得は選択中1件だけ。一覧更新時に全画像分を先読みしない

### 9.2 インスペクタ

`Views/InspectorView.swift`の「パス」セクションを変更する。

- `library.filePaths(for: item.imageID)`を`.task(id: "\(item.imageID)_\(library.dataRevision)")`で取得する
- 実在行を先、missing行を後に並べる
- 各行にパスを表示し、missing行には「実体なし」の小さなラベルを付け、文字色をsecondaryにする
- 行が0件なら「実体なし」と表示する
- パスはNFC正規化済みのDB値を使い、`textSelection(.enabled)`を維持する
- 代表ファイル名・プレビュー・状態表示は従来どおり。代表選択・`isSourceAvailable`・Finder表示の対象は変えない

### 9.3 テスト

- 全パスが返る（実在行とmissing行の両方）
- 並び順が実在行→missing行、登録フォルダ→未登録、`folder_id`→`id`
- パスが0件の画像で空配列が返る
- 実在パスだけを返す`fetchLiveFilePaths`の結果が変わらない
- キャッシュが一覧更新・missing確定・パージで破棄される
- 21,622枚の一覧性能に影響しない（選択時だけのクエリ）

GUI確認（ユーザー確認待ち）：

- 複数パスを持つ画像で、インスペクタに全パスが並ぶ
- missingのパスに印が付く
- パスのコピーができる
- 代表パス1件の画像でも表示が崩れない

## 10. M6-6：キーボードショートカット一覧（CR-5）

### 10.1 カタログ

`Views/KeyboardShortcutCatalog.swift`を追加する。

```swift
struct KeyboardShortcutEntry: Identifiable, Equatable, Sendable {
    let id: String
    let keys: String
    let action: String
}

struct KeyboardShortcutSection: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let entries: [KeyboardShortcutEntry]
}

enum KeyboardShortcutCatalog {
    static let sections: [KeyboardShortcutSection]
}
```

内容はSPEC §9.3の表と一致させる。ビューアには`→` / `←`、`J` / `K`、`Space`、`P`、`F`、`1`〜`5` / `0`、`T`、`C`、`I`、`⌃⌘F`、`Esc`、`⌘F`、`?`。グリッドには`←` / `→`、`↑` / `↓`、`Return`、`F`、`1`〜`5` / `0`、`T`、`C`、`?`。

`Views/KeyboardShortcutSheet.swift`を追加する。2セクションを`List`または`ScrollView`で表示し、キー列と動作列を揃える。閉じるボタンと`Esc`（シート標準）を用意する。

### 10.2 開き方

`App/KeyboardHelpState.swift`を追加する。

```swift
@MainActor
@Observable
final class KeyboardHelpState {
    struct Request: Equatable {
        let windowNumber: Int
        let nonce: Int
    }

    private(set) var request: Request?

    func present(from windowNumber: Int)
    func dismiss()
}
```

- `MadobeApp`で`@State private var keyboardHelp = KeyboardHelpState()`を作り、`ContentView`と`ViewerWindow`へenvironmentで渡す
- ヘルプメニューに`CommandGroup(replacing: .help) { Button("キーボードショートカット") { keyboardHelp.present(from: NSApp.keyWindow?.windowNumber ?? 0) } }`を追加する
- `ContentView`と`ViewerWindow`に`WindowNumberReader`（NSViewRepresentable）を付け、自分のウィンドウ番号を保持する
- 各ウィンドウの`.sheet(isPresented:)`は、`keyboardHelp.request?.windowNumber == 自分のウィンドウ番号`のときだけtrueにする。閉じたら`keyboardHelp.dismiss()`する
- グリッドの`handleKey`とビューアの`handleKey`で`?`を検出し、`keyboardHelp.present(from: event.window?.windowNumber ?? 自分の番号)`を呼ぶ
- `?`の判定は`event.charactersIgnoringModifiers == "?"`（Shiftを含む文字）で行う。`/`単体では開かない
- テキスト入力中は開かない。グリッドは既存の`firstResponder is NSTextView`判定を`?`の前にも適用する。ビューアでも同じ判定を追加する
- グリッドは選択がない状態でも`?`を処理できるよう、`selectedItem`のガードより前に`?`判定を置く

### 10.3 テスト

- カタログの項目がSPEC §9.3の表と一致する（キーと動作の組を固定）
- ビューアとグリッドの両方に`?`がある
- `P`がビューアだけにあり、動画のみと明記されている
- `KeyboardHelpState`のリクエストがウィンドウ番号で一致するときだけ表示対象になる
- `nonce`が増えて同じウィンドウで再度開ける
- テキスト入力中の`?`を無視する判定（純粋関数）
- 既存の`?`以外のキー操作が変わらない

GUI確認（ユーザー確認待ち）：

- グリッドで`?`を押すとシートが開く
- ビューアで`?`を押すとシートが開く
- ヘルプメニューの「キーボードショートカット」で同じシートが開く
- 検索フィールドやタグ入力中は`?`が文字として入り、シートが開かない
- メインウィンドウとビューアの両方が開いていても、シートが二重に出ない

## 11. モジュール構成

```text
Database/     Migrations v5、MediaType、ImageRecord／LibraryItemの列、
              ScanFileInsert、fetchFilePaths
Scanner/      ScanRules（mp4）、VideoPropertiesReader、
              ScanCoordinator（動画プロパティ・メタデータなし）
Thumbnail/    VideoPosterGenerator、ThumbnailGeneratorのJPEG共通化、
              ThumbnailStoreのメディア種別分岐
Views/        ThumbnailCell（バッジ）、InspectorView（全パス）、
              ViewerWindow（動画）、VideoPlayerView、VideoPlaybackController、
              VideoPlaybackControls、KeyboardShortcutCatalog、
              KeyboardShortcutSheet、WindowNumberReader
Slideshow/    SlideshowEngine（SlideshowMediaKind）、SlideshowController（再生終了待ち）
Library/      LibraryItem（mediaType／durationMS）、LibraryStore（全パスキャッシュ・dataRevision）
App/          ViewerState（動画の一時状態）、KeyboardHelpState、MadobeApp（ヘルプメニュー）
Tests/        動画フィクスチャ、v5移行、走査、ポスター、再生状態、
              スライドショー、全パス、ショートカット一覧
Tools/        library-benchmark（--posters、--seed-videos）
```

依存はM5までと同じ`Views → Library → Database`、`Views → Thumbnail/ImageCache`。`VideoPropertiesReader`はAVFoundationに依存するがDatabaseには依存しない。`VideoPlaybackController`と`VideoPlayerView`はSwiftUI／AVFoundationに依存し、DBへ直接アクセスしない。`KeyboardShortcutCatalog`は純粋なデータとし、UIやDBに依存させない。

## 12. 段階分け

各段階は「動くものが残る」単位。前段の完了条件を満たしてから次へ進む。各段階の終わりに`xcodegen generate` → `xcodebuild build` → `xcodebuild test`を通し、その段階の成果物だけをコミットする（`M6-1: 〜`形式）。

### M6-1：DB v5とMP4走査

成果物：

- `Migrations` v5と`v4OnlyMigrator`
- `MediaType`、`ImageRecord`／`LibraryItem`／`ScanFileInsert`の列追加
- `ScanRules`のmp4、`VideoPropertiesReader`、`ScanCoordinator`の非同期化
- `LibraryDatabase`のINSERT／SELECT
- `Tests/TestVideoFactory`、v5移行・走査のテスト

完了条件：

- v4 DBを開くとバックアップ後にv5が適用され、既存データが保持される
- MP4が画像と同じフォルダから登録され、`media_type='video'`、寸法・尺が入る
- 開けないMP4は走査エラーになり、DBを壊さない
- 画像だけの走査結果がM5と同じ
- 21,622枚の一覧・検索がM5の目標内

テスト：

- §5.4の全ケース
- v4→v5の件数・内容・FTS・評価・タグ・コレクション
- 動画の重複・移動・missing
- 動画のメタデータが`none`で、プロンプト検索に出ない

### M6-2：ポスターフレームとグリッド

成果物：

- `VideoPosterGenerator`
- `ThumbnailStore`のメディア種別分岐
- `ThumbnailCell`の再生時間バッジ、`InspectorView`のポスタープレビュー
- `VideoDurationFormatter`
- ポスター生成・キャッシュのテスト

完了条件：

- 動画のセルにポスターと再生時間バッジが出る
- 256／512が画像と同じキャッシュ規則で保存される
- 尺がNULLでも先頭フレームで表示できる
- ポスター生成がグリッドのスクロールをブロックしない
- パージで動画のポスターが消える

テスト：

- §6.3の全ケース
- 画像のサムネイル・旧キャッシュ移行の回帰
- ディスクキャッシュのパス・サイズ・削除

### M6-3：ビューア再生

成果物：

- `VideoPlaybackController`、`VideoPlayerView`、`VideoPlaybackControls`
- `ViewerWindow`の動画分岐、`P`キー、自動再生、ループ、ミュート、シーク
- フルスクリーン動画、失敗時のmissing確認
- 再生状態のテスト

完了条件：

- 動画を開くと自動再生する。ループON、ミュートなし
- 再生／一時停止・シーク・ループ・ミュートが動く
- 前後送りで再生が止まり、画像／動画が混在した順序で送れる
- フルスクリーンで再生でき、`P`と`Esc`が効く
- 実ファイルがないときだけmissingになる
- 画像のビューア送り・表示モードが変わらない

テスト：

- §7.5の全ケース
- アイテム切り替え時のプレーヤー破棄
- 失敗時のmissing条件

GUI確認（ユーザー確認待ち）：

- 再生・シーク・ループ・ミュート・音声
- フルスクリーン
- 実ファイル削除時と非対応MP4の分岐

### M6-4：スライドショーの動画

成果物：

- `SlideshowMediaKind`
- `SlideshowController`の`mediaKind`／`videoDurationMS`／`noteVideoFinished`
- `ViewerWindow`の一時停止・再開・終了連携
- スライドショーのテスト

完了条件：

- 動画は1回再生し終わってから次へ進む
- 手動送りで即中断する
- スライドショー中はループ設定が適用されない
- 一時停止・再開が動画に反映される
- 画像だけのスライドショーが従来どおり

テスト：

- §8.3の全ケース
- 末尾動作と動画終了の組み合わせ
- 尺NULLのフォールバック

GUI確認（ユーザー確認待ち）：

- 画像→動画→画像の通し
- 動画再生中の手動送り
- `Space`の一時停止・再開

### M6-5：インスペクタの全パス（CR-4）

成果物：

- `fetchFilePaths`
- `LibraryStore`の全パスキャッシュと`dataRevision`
- `InspectorView`の全パス一覧・missing表示
- DB・キャッシュのテスト

完了条件：

- 複数パスを持つ画像で全パスが表示される
- missingのパスが区別できる
- 代表選択・`isSourceAvailable`・Finder表示が変わらない
- 選択時だけ取得し、一覧性能を悪化させない

テスト：

- §9.3の全ケース
- キャッシュの破棄と再取得

GUI確認（ユーザー確認待ち）：

- 複数パス・missing混在の表示
- パスのコピー

### M6-6：キーボードショートカット一覧（CR-5）

成果物：

- `KeyboardShortcutCatalog`、`KeyboardShortcutSheet`
- `KeyboardHelpState`、`WindowNumberReader`
- グリッド・ビューアの`?`、ヘルプメニュー
- カタログとウィンドウ照合のテスト

完了条件：

- `?`とヘルプメニューの両方から同じシートが開く
- 表示内容がSPEC §9.3と一致する
- テキスト入力中は`?`が文字入力になる
- メインとビューアでシートが二重に出ない
- 既存キー操作が変わらない

テスト：

- §10.3の全ケース

GUI確認（ユーザー確認待ち）：

- グリッド・ビューア・ヘルプメニューの3経路
- 検索・タグ入力中の`?`
- 2ウィンドウ同時表示

### M6-7：受け入れ計測・仕上げ

成果物：

- `docs/MEASURE-M6.md`：v4→v5移行、MP4走査、ポスター生成、一覧・検索の回帰、動画再生の体感、スライドショー、全パス、ショートカット一覧、未確認項目
- `docs/PLAN-M6.md`の進捗更新
- 不要になったコード・コメントの整理
- `docs/SPEC.md`との最終突き合わせ

完了条件：

- §14の目標を計測し、結果と未確認項目を記録
- 失敗項目は原因と対応を記録し、M6受け入れ可否を人が判断
- M6の非目標（動画編集、MOV／WebM、メタデータ抽出、種別フィルタ、グリッド再生等）が入っていない
- docsに個人パス・共有名・ホスト名を書いていない
- 既存179件＋M6追加テストがすべて通る
- 21,622枚のv4 DBからv5へ移行し、バックアップから復元できることを確認（手動復元はユーザー確認待ち）

## 13. 実装順序と依存

```text
M6-1 DB v5とMP4走査
  ├→ M6-2 ポスターフレームとグリッド
  │    └→ M6-3 ビューア再生
  │         └→ M6-4 スライドショーの動画
  ├→ M6-5 インスペクタの全パス（CR-4）
  └→ M6-6 キーボードショートカット一覧（CR-5）
       └→ M6-7 受け入れ計測・仕上げ
```

順序の理由：

1. **DBと走査を最初に固める**。`media_type`／`duration_ms`が無いと、サムネイル・ビューア・スライドショーのどれも動画を判定できない
2. **ポスターはビューアより先**。グリッドとインスペクタの見た目が先に完成し、ビューアの動画分岐を小さくできる
3. **ビューアはポスターの後**。動画の読み込み失敗時に、ポスター表示とmissing判定のどちらが問題かを切り分けやすい
4. **スライドショーはビューアの後**。再生終了通知と一時停止・再開がビューアに依存する
5. **CR-4は独立**。DBの全パス取得だけで完結し、動画の実装を待たない。M6-1の後にいつ入れてもよいが、代表選択を触らないことを確認するため、動画の主要機能が落ち着いてから入れる
6. **CR-5は最後の機能**。`P`と`?`を含む最終的なショートカット表を表示するため、ビューアのキー操作が確定してから入れる
7. **計測は最後に通し**。ただしM6-1で移行・走査、M6-2でポスター、M6-3で再生の数値を早めに取り、悪化を早く見つける

## 14. 受け入れ計測

### 14.1 目標値

| 項目 | 目標 | 備考 |
| --- | --- | --- |
| v4→v5移行（21,622枚） | バックアップを除いて1秒以内 | 列追加のみ |
| 画像の一覧（21,622枚） | p95 150ms以内 | M5の「すべて」64.2msを悪化させない |
| 画像の検索（FTS） | p95 150ms以内 | M5の79.3msを悪化させない |
| 画像のmissingフィルタ（21,622枚） | p95 150ms以内 | 既存目標 |
| 動画を含む一覧（画像21,622＋動画N） | p95 150ms以内 | 列追加の影響だけを確認 |
| MP4の初回走査（合計1GB、ローカルSSD） | ハッシュ計算の実測を記録。画像のみの走査から大幅に悪化しない | 実ファイルで測る。NASは別記録 |
| MP4の差分走査 | 数秒以内 | path+size+mtime一致でハッシュ省略 |
| ポスター生成（1本、512、ローカルSSD） | p95 500ms以内 | 256は別記録。NASは別記録 |
| ポスター生成中のグリッド | スクロールが引っ掛からない | Hitch Timeも記録 |
| 動画のビューア表示（ローカルSSD） | 選択から最初のフレームまでp95 500ms以内 | signpostで記録。NASは別記録 |
| 動画の前後送り | 画像の50ms目標を悪化させない | 動画はロード時間が別 |
| 動画のスライドショー切り替え | 再生終了から次へ黒画面の待ちが出ない | 体感＋signpost |
| インスペクタの全パス取得（1画像） | p95 10ms以内 | 選択時のみ |
| キーボードショートカットシート | 即座に開く | 体感 |
| オフライン | 動画のmissing・ポスター・再生でクラッシュしない | NAS未接続 |

数値は3回の中央値を基本とする。1回しか取れない項目はその旨を記録する。NAS上の数値は別に記録し、ローカルの目標と混ぜない。

### 14.2 手順

1. テスト用のデータルートとキャッシュルートを分離し、クリーンな状態から始める
2. M5ブランチのビルドで21,622枚のv4 DBを作る（または既存のM5 DBをコピーする）
3. M6ビルドでそのDBを開き、バックアップが作られ、v5が適用されること、件数が変わらないことを確認する
4. `MadobeBench --filters`／`--search`／`--sorts`で画像の一覧・検索・並びの回帰を測る
5. 動画を含む一時フォルダを`MadobeBench`で走査し、`scan`のenumerate／hashWork／write／totalを記録する
6. `MadobeBench --posters <temp-folder>`で256／512のポスター生成時間を測る
7. `MadobeBench --seed-videos N`で動画行を混ぜた一覧を測る
8. GUIでMP4を含むフォルダを登録し、グリッド・バッジ・インスペクタを確認する
9. ビューアで再生・一時停止・シーク・ループ・ミュート・フルスクリーンを確認する
10. 画像と動画を混ぜたコレクションでスライドショーを通し、動画の再生終了待ちと手動中断を確認する
11. 動画ファイルをFinderで削除→再スキャン→パージし、DBとポスターが消えることを確認する
12. NASを外した状態で再スキャン・ビューア・スライドショーを動かし、新たにmissingにならないことを確認する
13. 複数パスを持つ画像でインスペクタの全パスとmissing表示を確認する
14. グリッド・ビューア・ヘルプメニューからショートカット一覧を開き、SPEC §9.3と照合する
15. 21,622枚でM5の回帰（検索、絞り込み、ビューア送り、グリッド）を再計測する
16. バックアップファイルを別の場所にコピーし、アプリで開いて復元できることを確認する（手動復元はユーザー確認待ち）

### 14.3 受け入れテスト表

| # | 操作 | 期待 |
| --- | --- | --- |
| 1 | MP4を含むフォルダを登録 | 動画が画像と混ざってグリッドに出る |
| 2 | 動画のセル | ポスターと再生時間バッジが出る |
| 3 | 動画をビューアで開く | 自動再生、ループON、ミュートなし |
| 4 | `P`／再生ボタン | 再生／一時停止する |
| 5 | シークバー | 任意の位置へ移動する |
| 6 | ループON | 終了時に先頭へ戻って再生が続く |
| 7 | ミュート | 音声が止まり、再ONで戻る |
| 8 | 前後送り | 動画が止まり、次の画像／動画へ進む |
| 9 | フルスクリーン | 動画が再生でき、`P`と`Esc`が効く |
| 10 | 動画をコレクションへ追加 | `C`で追加され、重複はスキップされる |
| 11 | 動画に★・タグ・お気に入り | 画像と同じに付く |
| 12 | 動画ファイルを削除→再スキャン | その画像だけ「実体なし」になる |
| 13 | 動画をパージ | DB行と256／512のポスターが消える。他は残る |
| 14 | NAS未マウントで再スキャン | 動画が新たにmissingにならない |
| 15 | NAS未マウントで動画を開く | missingにならず、オフライン表示になる |
| 16 | 実ファイルがある非対応MP4 | missingにならず、再生エラーになる |
| 17 | 画像と動画の混在スライドショー | 動画は1回再生後に次へ進む |
| 18 | 動画の再生中に`→` | 即座に中断して次へ進む |
| 19 | スライドショーの`Space` | 動画も一時停止し、再開で続きから |
| 20 | 複数パスを持つ画像のインスペクタ | 全パスが並び、missingに印が付く |
| 21 | グリッドで`?` | ショートカット一覧が開く |
| 22 | ビューアで`?` | 同じ一覧が開く |
| 23 | ヘルプメニュー | 同じ一覧が開く |
| 24 | 検索・タグ入力中に`?` | 文字が入力され、シートは開かない |
| 25 | メイン＋ビューアで`?` | リクエストしたウィンドウだけにシートが出る |
| 26 | v4 DBをM6で開く | バックアップ後にv5適用。件数が変わらない |
| 27 | 21,622枚の回帰 | M5の目標を悪化させない |
| 28 | MP4を含むフォルダの再スキャン | 既存動画はハッシュを省略し、差分が数秒以内 |

### 14.4 実行コマンド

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

# 一覧・検索・並びの回帰
MADOBE_DATA_ROOT=/tmp/madobe-m6-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  .build/Build/Products/Release/MadobeBench --filters /tmp/madobe-m6-empty
MADOBE_DATA_ROOT=/tmp/madobe-m6-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  .build/Build/Products/Release/MadobeBench --search
MADOBE_DATA_ROOT=/tmp/madobe-m6-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  .build/Build/Products/Release/MadobeBench --sorts

# 動画を含むフォルダの走査（計測用の一時フォルダ）
MADOBE_DATA_ROOT=/tmp/madobe-m6-scan \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  .build/Build/Products/Release/MadobeBench /tmp/madobe-m6-videos

# ポスター生成（256／512）
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  .build/Build/Products/Release/MadobeBench --posters /tmp/madobe-m6-videos

# 動画行を混ぜた一覧
MADOBE_DATA_ROOT=/tmp/madobe-m6-seed \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  .build/Build/Products/Release/MadobeBench --seed-videos 200 --filters /tmp/madobe-m6-empty
```

実ファイルの走査・ポスター生成・パージは、計測用の一時フォルダにコピーした動画だけで行う。実ライブラリでは実行しない。

### 14.5 signpost

| signpost | 意味 |
| --- | --- |
| `video.properties` | 動画の寸法・尺の読み取り |
| `video.poster` | ポスターフレームの抽出とJPEG化 |
| `video.load` | ビューアのアセット読み込みから再生可能まで |
| `video.seek` | シーク |
| `slideshow.videoWait` | 動画の再生終了待ち |
| `inspector.paths` | 全パス取得 |

既存の`library.open`、`library.query`、`search.query`、`viewer.navigation`、`thumbnail.load`、`image.downsample`、`scan.auto`等は継続する。

## 15. リスクと対応

| リスク | 影響 | 対応 |
| --- | --- | --- |
| 動画のハッシュ計算で初回走査が遅くなる | 登録が終わらない | 件数が少ない前提を確認し、実測。必要なら動画の並列度を下げ、画像を先に登録する |
| AVFoundationの読み込みがNAS上で遅い | 走査・ビューアが待つ | 走査はバックグラウンド、ビューアはローディング表示。ポスターは低優先度 |
| ポスター生成がグリッドを塞ぐ | スクロールが重い | 低優先度のdetachedタスク。未生成はプレースホルダ。生成結果だけ差し替える |
| AVAssetImageGeneratorが黒フレームを返す | サムネイルが真っ黒 | 10%・上限1秒の位置。失敗時は先頭へフォールバック。テスト動画で確認 |
| 非対応コーデックのMP4をmissingにする | 実在画像を失う | 実ファイルの不在を確認できたときだけmissing。再生失敗だけでは変更しない |
| 動画の読み込み失敗でビューアが固まる | 操作できない | エラー表示、`P`／前後送り／Escは維持。`stop()`で確実に片付ける |
| AVPlayerLayerの表示が黒いまま | 再生できない | `player`差し替えとレイヤーの接続をビューで行い、GUIで確認 |
| 音声が突然出る | 不快 | 既定はミュートしない決定。ミュートボタンと`help`を用意。設定保存はしない |
| スライドショーで動画とタイマーが二重に進む | 2枚飛ぶ | 動画は`noteDisplayed`でタイマーを開始しない。`noteVideoFinished`を1回だけ処理 |
| スライドショー中にループが効く | 次へ進まない | スライドショー中はループを無効化し、終了で必ず`advanceAutomatically` |
| 手動送りで前の動画が鳴り続ける | 音が残る | アイテム変更で`stop()`。`onDisappear`でも停止 |
| 尺が取得できない動画でスライドショーが止まる | 止まったまま | `duration_ms=NULL`はタイマー方式へフォールバック |
| 動画のパージでポスターが残る | 容量・表示不整合 | 同一sha256キャッシュの全サイズ削除を使う。既存のパージテストを拡張 |
| `duration_ms`の丸めで表示が1秒ずれる | 体感の違和感 | 表示はミリ秒から切り捨て／四捨五入を統一。テストで固定 |
| v5のALTERが既存DBで失敗する | 起動不能 | バックアップ後に適用。v4 DBからの移行テスト。失敗時は中止 |
| `media_type`のCHECKが既存行で失敗する | 移行失敗 | DEFAULT 'image'で既存行を通す。移行テスト |
| `LibraryItem`の列追加でテストが壊れる | 回帰 | デフォルト引数とテストヘルパーを追加し、既存179件を通す |
| `ThumbnailStore`の引数追加で呼び忘れ | コンパイルエラー | 呼び出しはセルとインスペクタの2箇所。テストも更新 |
| ImageCacheの先読みに動画が混ざる | 無駄なデコード・メモリ増 | `imageRequest(for:)`で動画を除外。テスト |
| ビューアの表示モードが動画に効く | 幅フィット・原寸で崩れる | 動画は全体フィット固定。Pickerを無効化 |
| 全パス取得で一覧が重くなる | グリッドが遅い | 選択時だけ取得、LRU 64。一覧更新で破棄 |
| 全パス表示で代表選択を変えてしまう | Finder表示・ビューアが変わる | 表示だけを変える。`fetchLiveFilePaths`と代表選択は触らない。回帰テスト |
| ショートカットシートが両ウィンドウに出る | 二重表示 | ウィンドウ番号で照合。リクエストしたウィンドウだけに出す |
| `?`がテキスト入力に混ざる／入力を奪う | 検索・タグが打てない | `firstResponder is NSTextView`を`?`の前にも適用。GUI確認 |
| シートが既存のタグ・コレクションシートと競合する | 表示できない | 同時に開かない導線にする。既存シートの表示中は`?`を無視するか、シートを閉じてから開く |
| ヘルプメニューの追加で標準ヘルプが消える | 使い勝手 | `CommandGroup(replacing: .help)`で1項目だけ追加。既存項目が無いことを確認 |
| ベンチが実データを壊す | データ喪失 | `MADOBE_DATA_ROOT`／`MADOBE_CACHE_ROOT`を必須にし、実ライブラリでは実行しない |

## 16. 前提・確認事項

実装前に決め切れないものは、実装中に数値を取って判断する。

- 現行のビューアにフィルムストリップは未実装。M6では新設しない（SPEC §9.2の既存記載との差分として報告する）
- 動画の対応形式はMP4のみ。MOV／WebMは走査対象外とし、必要になった時点で別途判断する
- `duration_ms`はNULL可。尺が取れない動画は登録し、バッジを出さず、スライドショーは間隔で送る
- 開けないMP4は走査エラーとして登録しない。走査の失敗件数に含め、次回走査で再試行する
- ポスター生成位置は総時間の10%・上限1秒。黒フレームが続く動画では、実装後に必要なら位置調整を検討する
- ループ・ミュートは保存しない。ビューアを開くたびに既定（ループON、ミュートなし）へ戻る
- 動画の音声は既定で出す。ミュート切替はビューアのコントロールに置く
- スライドショー中は動画のループ設定を無視する。一時停止・再開は`Space`に合わせる
- ビューアの`P`は動画のみ。画像では何もせず、キーだけ消費する
- インスペクタの全パスは表示だけ。代表ファイル選択、`isSourceAvailable`、Finder表示、サムネイル・ビューアの実体判定は変えない
- 全パスの取得は選択中1件のみ。LRU 64。一覧更新・missing確定・パージで破棄する
- ショートカット一覧の内容はSPEC §9.3を唯一の正とし、カタログのテストで一致を確認する
- ショートカットシートはリクエストしたウィンドウだけに出す。両ウィンドウ同時表示はしない
- v5の移行は列追加のみ。既存の画像・評価・タグ・コレクション・FTSを変更しない
- 動画の生成メタデータ抽出は行わない。MP4の埋め込み形式が確認できたら別途計画する
- メディア種別の絞り込みは行わない。動画は画像と同じ一覧・検索・並びに混ざる
- `MadobeBench --posters`は指定フォルダの実ファイルを読む。実ライブラリのフォルダは指定しない
- 21,622枚の回帰は、動画を混ぜない状態と混ぜた状態の両方を記録する

## 17. 進捗

2026-11-09：`spec-m6-video-draft.md`を`docs/SPEC.md`へ反映し、本プランを作成。SPECにはM6のスコープ、DB v5、走査対象mp4、ポスターフレーム、AVPlayerビューア、スライドショー、インスペクタ全パス、ショートカット一覧、受け入れ条件を追記した。実装は未着手。ユーザー承認待ち。

2026-11-09：M6-1完了。`Migrations` v5（`media_type`／`duration_ms`、v4からのバックアップ付き移行）と`v4OnlyMigrator`、`MediaType`、`ImageRecord`／`LibraryItem`／`ScanFileInsert`の列追加、`ScanRules`のmp4対応、`VideoPropertiesReader`（AVURLAssetで再生可否・映像サイズ・尺を取得）、`ScanCoordinator`の非同期準備と動画分岐、`LibraryDatabase`のINSERT／SELECT、`TestVideoFactory`（AVAssetWriterで短いMP4を生成）を追加。動画は`metadata_state=2`、`metadata_parser_version=0`、プロンプト列NULLで登録し、開けないMP4は走査エラーとして登録しない。`xcodebuild test`で196件成功。v4 DB（21,622枚）をM6で開くとバックアップ込みの`db open`は51.6ms（初回、1回のみ）、移行後の再オープンは2.3／2.4／4.6ms。一覧は「すべて」74.7／76.1／87.5ms（中央値76.1ms）、フォルダ74.0／74.8／74.1ms（中央値74.1ms）、missing 2.5〜2.6ms。並びはファイル名89.3ms、追加日時（新しい順）71.2ms、（古い順）66.8ms、ファイル日時（新しい順）73.4ms、（古い順）71.7ms、★75.6ms。検索はプロンプト77.6／74.8ms、モデル8.8ms、LoRA29.6ms、★28.9ms、複合6.1ms。3本のH.264 720p MP4（各3秒）の走査はtotal 30.8ms、`media_type=video`、`1280×720`、`duration_ms=3000`を確認。`MadobeBench --create-v4`を追加。GUIの動画表示・再生はM6-2以降。M6-1の成果物としてコミット・pushする。

2026-11-09：M6-2完了。`VideoPosterGenerator`（総時間の10%・上限1秒、失敗時は先頭へフォールバック）と`VideoDurationFormatter`、画像と動画で共通の`ThumbnailJPEGEncoder`を追加。`ThumbnailStore`にメディア種別と尺を渡し、動画は同じ内容ハッシュのディスクキャッシュにポスターを保存するようにした。旧M1キャッシュの移行は画像だけに限定。`ThumbnailCell`に右下の再生時間バッジと動画プレースホルダを追加し、`InspectorView`に再生時間とポスタープレビューを追加。`xcodebuild test`で202件成功。ポスター生成時間の単体計測、グリッドでの体感確認、実NAS上のポスター生成は未確認（M6-7／ユーザー確認待ち）。M6-2の成果物としてコミット・pushする。

2026-11-09：M6-3完了。`VideoPlaybackController`（AVPlayerの読み込み・自動再生・一時停止・シーク・ループ・ミュート・終了通知・失敗状態）、`VideoPlayerView`（AVPlayerLayer）、`VideoPlaybackControls`（再生／一時停止、シークバー、現在位置／総時間、ループ、ミュート）を追加。`ViewerWindow`は動画をAVPlayerビューで表示し、`P`で再生／一時停止、画像と動画の混在した前後送り、フルスクリーン、マウス移動時の最小コントロール表示に対応した。動画は`ImageCache`の先読み対象外とし、失敗時は§7.2の条件でmissingを確定する。`xcodebuild test`で206件成功。2026-11-09 ユーザー確認：GUIの再生・シーク・音声・ミュート・ループ・フルスクリーン・NAS上の再生・`P`キーを確認済み。スライドショーでの動画の再生終了待ちはM6-4。

2026-11-09：M6-4完了。`SlideshowMediaKind`を追加し、`SlideshowController`にメディア種別と尺の問い合わせ、動画の再生終了待ち（`isWaitingForVideo`／`noteVideoFinished`）を追加した。動画は間隔タイマーを使わず1回再生後に次へ進み、尺がない動画は従来どおり間隔で送る。手動送りでは待機を解除して即中断し、一時停止・再開は動画にも反映する。スライドショー中はビューアのループ設定を保存してOFFにし、終了時に戻す。1件だけの動画スライドショーは同じアイテムを再生し直す。`xcodebuild test`で210件成功。2026-11-09 ユーザー確認：画像→動画→画像の通し、動画再生中の手動送り、`Space`の一時停止・再開、NAS上のスライドショーを確認済み。

2026-11-09：M6-5完了。`fetchFilePaths(imageIDs:)`を追加し、missingを含む全ファイル行を実在行優先（実在→missing、登録フォルダ→未登録、`folder_id`→`id`）で返すようにした。`LibraryStore`に選択中画像だけを取得するLRUキャッシュ（上限64）と`dataRevision`を追加し、一覧更新時にキャッシュを破棄する。`InspectorView`は代表パス1件ではなく全パスを表示し、missing行に「実体なし」の印を付ける。Finderに表示用の`fetchLiveFilePaths`、代表ファイル選択、`isSourceAvailable`は変更していない。`xcodebuild test`で213件成功。2026-11-09 ユーザー確認：インスペクタの複数パス表示と、パス文字列を選択してコピーできることを確認済み。missing混在時の見え方、実NAS上の表示は未確認。

2026-11-09：M6-6完了。`KeyboardShortcutCatalog`（SPEC §9.3のビューア／グリッドの表を唯一のデータ源にする）、`KeyboardShortcutSheet`、`KeyboardHelpState`、`WindowNumberReader`を追加した。グリッドとビューアの`?`キー、およびヘルプメニューの「キーボードショートカット」から同じシートを開く。テキスト入力中は`?`を文字入力として扱い、シートを開かない。表示先はリクエストしたウィンドウ番号に一致するウィンドウだけとし、メインウィンドウとビューアの二重表示を防ぐ。`xcodebuild test`で216件成功。2026-11-09 ユーザー確認：グリッド・ビューア・ヘルプメニューの3経路、検索・タグ入力中の`?`を確認済み。2ウィンドウ同時表示は未確認。M6-6の成果物としてコミット・pushする。

2026-11-09：M6-6のGUI確認で見つかった2点を修正。キーボードショートカット一覧のシート高を620から700に広げ、行間・余白を詰めて縦スクロールバーが出ないようにした。検索結果が0件になったときに検索フィールドのフォーカスが外れる問題に対して、グリッドの空状態を「グリッドとの置き換え」ではなくオーバーレイ表示に変更し、検索空状態の「条件をクリア」ボタンを`focusable(false)`にした。`xcodebuild test`で216件成功。修正後のGUI確認はユーザー確認待ち。

2026-11-09：M6-7完了。`MadobeBench`に`--posters <folder>`と`--seed-videos N`を追加し、`VideoPropertiesReader`／`VideoPosterGenerator`／`VideoPlaybackController`／`LibraryStore.filePaths`へsignpostを追加した。`docs/MEASURE-M6.md`に、v4→v5移行（21,622画像、バックアップ込み39.2ms）、動画500件を混ぜた一覧（中央値88.9ms）、検索（プロンプト77.7ms）、MP4 5本42MBの走査（total 42.1ms）、ポスター生成（256px中央値6.7ms、512px中央値5.7ms）、テスト216件、GUI確認状況と未確認項目を記録した。動画バッジの目視、動画パージのGUI通し、2ウィンドウ同時表示、バックアップからの手動復元、NAS上のポスター生成・走査は未確認。

2026-11-09：ビューアの表示位置を変更。ファイル名と寸法を下部バーから上部バー（★・お気に入りの後）へ移動し、画像・動画共通にした。下部バーは画像の生成メタデータ（Seed等）だけにし、表示するメタデータがない画像では出さない。動画の下部は従来どおりシークバー等の再生コントロールを使う。SPEC §9.2に反映。`xcodebuild test`で216件成功。GUI確認待ち。

2026-11-10：動画のループ再生の既定をOFFからONへ変更。ビューアを開くたびに`VideoPlaybackController.resetPreferences()`でループON・ミュートなしへ戻す。スライドショー中は従来どおりループを無効化し、1回再生で次へ進む。SPEC §9.2／§12 M6と本プランを更新。既定状態のテストを追加。`xcodebuild test`で217件成功。GUI確認待ち。M6-7の成果物としてコミット・pushする。

- [x] M6-1 DB v5とMP4走査
- [x] M6-2 ポスターフレームとグリッド
- [x] M6-3 ビューア再生
- [x] M6-4 スライドショーの動画
- [x] M6-5 インスペクタの全パス（CR-4）
- [x] M6-6 キーボードショートカット一覧（CR-5）
- [x] M6-7 受け入れ計測・仕上げ
