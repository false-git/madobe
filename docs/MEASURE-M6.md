# M6 実測メモ：動画（MP4）対応

- 計測日：2026-11-09
- 対象：`M6` ブランチ（M6-1〜M6-6完了時点。M6-7で計測）
- 環境：MacBook Air（Apple Silicon、32GB RAM）、ローカルSSD。macOS 27.2。NASは共有名を伏せる
- ビルド：`xcodegen generate` → `xcodebuild build` → `xcodebuild test`。ベンチはRelease
- 数値：特に断らない限り3回の中央値。1回しか取っていない項目はその旨を記す

## 1. 結果の要約

| 項目 | 実測 | 目標 | 判定 |
| --- | --- | --- | --- |
| v4→v5移行（21,622画像、バックアップ込みの初回db open） | 39.2ms | バックアップを除いて1秒以内 | 目標内 |
| v5適用後の再オープン（21,622画像） | 5.8 / 6.7 / 11.0ms | 起動を悪化させない | 目標内 |
| 一覧「すべて」（21,622画像＋500動画） | 82.7 / 88.9 / 94.3ms（中央値88.9ms） | p95 150ms以内 | 目標内 |
| 一覧「フォルダ」（21,622画像） | 77.2 / 74.1 / 77.0ms（中央値77.0ms） | p95 150ms以内 | 目標内 |
| missingフィルタ（500動画） | 4.3 / 4.1 / 4.2ms（中央値4.2ms） | p95 150ms以内 | 目標内 |
| プロンプト検索（21,622画像） | 77.7 / 74.9ms | p95 150ms以内 | 目標内 |
| モデル検索 | 9.3ms | p95 150ms以内 | 目標内 |
| LoRA検索 | 29.4ms | p95 150ms以内 | 目標内 |
| ★4以上 | 28.9ms | p95 150ms以内 | 目標内 |
| 複合検索 | 5.7ms | p95 150ms以内 | 目標内 |
| MP4 5本（合計42MB、1920×1080）の初回走査 | total 42.1ms、hashWork 170.8ms、enumerate 0.2ms、write 1.1ms | 画像のみの走査から大幅に悪化しない | 記録のみ |
| ポスター生成 256px（5本、ローカルSSD） | 中央値6.7ms、最小6.0ms、最大95.9ms | p95 500ms以内 | 目標内 |
| ポスター生成 512px（5本、ローカルSSD） | 中央値5.7ms、最小5.5ms、最大12.7ms | p95 500ms以内 | 目標内 |
| テスト | 216件成功 | 既存回帰なし | 成功 |

補足：

- ポスター生成の最大95.9msは最初の256px生成（AVFoundationの初回準備を含む）。2本目以降は5.5〜12.7ms。
- 走査の`hashWork`は並列タスクの合計時間で、壁時計の`total`とは一致しない。
- 21,622画像のDBに、ファイル実体を持たない動画行500件を追加して一覧の回帰を測った。実際の動画ライブラリの件数とは異なる。

## 2. 計測手順と生データ

### 2.1 スキーマ移行

```sh
MADOBE_DATA_ROOT=/tmp/madobe-m6-db2 \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  MadobeBench --create-v4 --seed-images 21622

MADOBE_DATA_ROOT=/tmp/madobe-m6-db2 \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  MadobeBench --migrate-only
```

結果：

```text
db open: 39.2ms (includes backup and migration)
```

移行後の再オープン（3回）：

```text
db open: 11.0ms
db open: 6.7ms
db open: 5.8ms
```

`sqlite3`で、既存行が`media_type='image'`、`duration_ms=NULL`であること、`grdb_migrations`に`v5`が入ることを確認した。バックアップファイルの作成は自動テストでも確認している。バックアップからの手動復元は未確認。

### 2.2 一覧・検索・並び

動画行500件を追加したDBで計測した。

```sh
MADOBE_DATA_ROOT=/tmp/madobe-m6-db2 \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  MadobeBench --seed-videos 500 --filters /tmp/madobe-m6-empty2
```

一覧（3回）：

```text
filter all: items=22122 count=22122 query=82.7ms
filter all: items=22122 count=22122 query=94.3ms
filter all: items=22122 count=22122 query=88.9ms

filter folder: items=21622 count=21622 query=77.2ms
filter folder: items=21622 count=21622 query=74.1ms
filter folder: items=21622 count=21622 query=77.0ms

filter missing: items=500 count=500 query=4.3ms
filter missing: items=500 count=500 query=4.1ms
filter missing: items=500 count=500 query=4.2ms
```

検索：

```text
search prompt: items=21622 count=21622 query=77.7ms
search prompt2: items=21622 count=21622 query=74.9ms
search model: items=2163 count=2163 query=9.3ms
search seed: items=1 count=1 query=0.1ms
search lora: items=4325 count=4325 query=29.4ms
search rating4: items=7206 count=7206 query=28.9ms
search combined: items=721 count=721 query=5.7ms
search models: count=10 query=0.8ms
```

並び（1回）：

```text
sort fileName: items=22122 query=79.6ms
sort addedAtDesc: items=22122 query=74.6ms
sort addedAtAsc: items=22122 query=69.2ms
sort fileDateDesc: items=22122 query=76.4ms
sort fileDateAsc: items=22122 query=75.7ms
sort rating: items=22122 query=90.3ms
```

### 2.3 MP4の走査

計測用に、ローカルSSD上へ1920×1080のH.264 MP4を5本用意した。

- 尺：5秒×3本、30秒×1本、60秒×1本
- 合計サイズ：約42MB
- 内容は異なる（色・テストパターン）

```sh
MADOBE_DATA_ROOT=/tmp/madobe-m6-scan2 \
MADOBE_CACHE_ROOT=/tmp/madobe-m6-cache \
  MadobeBench /tmp/madobe-m6-videos
```

結果：

```text
scan: files=5 hashed=5 unchanged=0 updated=0 relinked=0 images=+5 files=+5
  duplicates=0 missing=0 moved=0 errors=0 cancelled=false
  enumerate=0.2ms hashWork=170.8ms write=1.1ms total=42.1ms
```

DBで`media_type='video'`、`format='mp4'`、`1920×1080`、`duration_ms`が5000／30000／60000、`metadata_state=2`、`metadata_parser_version=0`を確認した。

2回目の走査は未計測。パス・サイズ・mtimeが同じ場合にハッシュを省略する既存の差分スキャンを使う。

### 2.4 ポスターフレーム

同じ5本を対象に、256px／512pxを各1回生成した。

```sh
MadobeBench --posters /tmp/madobe-m6-videos
```

結果：

```text
poster summary: size=256 count=5 median=6.7ms min=6.0ms max=95.9ms total=124.3ms
poster summary: size=512 count=5 median=5.7ms min=5.5ms max=12.7ms total=36.7ms
```

出力は全件JPEGで、長辺が指定サイズ以下であることを単体テストで確認している。NAS上の生成時間は未計測。

### 2.5 テスト

```text
Test run with 216 tests in 39 suites passed after 8.499 seconds.
```

M6で追加した主なテスト：

- v4→v5移行、バックアップ、既存データ保持
- MP4の走査、回転後の寸法、尺、読めないMP4、動画のmissing
- ポスター位置、256／512のJPEG、共有ディスクキャッシュ、壊れたMP4
- ビューアの読み込み・自動再生・シーク・停止・終了・ループ・失敗
- スライドショーの動画終了待ち、尺なしフォールバック、一時停止・再開、単一動画のループ
- インスペクタの全パス、missingの並び、キャッシュ破棄
- ショートカット一覧の内容、`?`のテキスト入力判定、ウィンドウ照合

## 3. GUI・実環境の確認状況

| 項目 | 状態 |
| --- | --- |
| 動画の再生・シーク・音声・ミュート・ループ・フルスクリーン | ユーザー確認済み |
| NAS上の動画再生 | ユーザー確認済み |
| `P`キーの再生／一時停止 | ユーザー確認済み |
| 画像→動画→画像のスライドショー | ユーザー確認済み |
| スライドショーの手動送り、`Space`の一時停止・再開 | ユーザー確認済み |
| NAS上のスライドショー | ユーザー確認済み |
| インスペクタの複数パス表示、パスのテキスト選択 | ユーザー確認済み |
| ショートカット一覧（グリッド・ビューア・ヘルプメニュー） | ユーザー確認済み |
| 検索・タグ入力中の`?` | ユーザー確認済み |
| ショートカット一覧のスクロールバー、検索0件時のフォーカス | ユーザー確認済み |
| グリッドの動画バッジ | 明示的な報告なし（未確認） |
| 動画のポスタープレビュー | 明示的な報告なし（未確認） |
| 動画のパージ（DB＋ポスターキャッシュ） | 部品単位の自動テストのみ。GUIの通しは未確認 |
| メインとビューアの2ウィンドウ同時表示 | 未確認 |
| バックアップからの手動復元 | 未確認 |

## 4. 未計測・未確認

- 動画のビューア表示（選択から最初のフレームまで）のp95。signpost `video.load`は追加したが、GUI起動を含む数値は未計測
- NAS上のポスター生成時間、MP4の走査時間
- 10,000枚グリッドのスクロール体感・Hitch Timeの再計測
- 動画のパージ後のポスターキャッシュ削除のGUI通し確認
- 2ウィンドウ同時表示時のショートカットシートの表示先
- バックアップファイルからの手動復元
- MOV／WebM、非対応コーデックの実ファイルでの確認

## 5. signpost

M6で追加：

| signpost | 意味 |
| --- | --- |
| `video.properties` | 動画の寸法・尺の読み取り |
| `video.poster` | ポスターフレームの抽出とJPEG化 |
| `video.load` | ビューアのアセット読み込みから再生可能まで |
| `video.seek` | シーク |
| `inspector.paths` | インスペクタの全パス取得 |

既存の`library.open`、`library.query`、`search.query`、`viewer.navigation`、`thumbnail.load`、`image.downsample`、`scan.auto`等は継続する。

## 6. 受け入れ項目との対応

| SPEC §12 M6 | 状態 |
| --- | --- |
| 1. MP4が画像と混ざってグリッドに出て、再生時間バッジが付く | 走査・DB・バッジ実装済み。バッジの目視は未確認 |
| 2. ビューアで再生・一時停止・シーク・ループ、前後送り | ユーザー確認済み |
| 3. 動画をコレクションへ追加、★・タグ・お気に入り | 既存の共通経路を使用。動画での個別GUI確認は未確認 |
| 4. 削除→再スキャンでmissing、パージでDBとポスターが消える | 部品テスト済み。GUI通しは未確認 |
| 5. NAS未マウントで新たにmissingにならない | 既存のM5条件を共用。NAS切断時の動画個別確認は未確認 |
| 6. インスペクタの全パスとmissing表示 | 複数パス表示・選択はユーザー確認済み。missing混在は未確認 |
| 7. `?`とヘルプメニューで一覧、SPEC §9.3と一致 | ユーザー確認済み。カタログ一致は自動テスト済み |
| 8. v4→v5で既存データ保持、一覧・検索が目標内 | 移行39.2ms、一覧88.9ms、検索77.7ms。目標内 |
