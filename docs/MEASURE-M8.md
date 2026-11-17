# M8 実測メモ：ComfyUIプロンプト対応と missing 記録の削除

- 計測日：2026-11-17
- 対象：`M8` ブランチ（M8-1〜M8-3完了時点）
- 環境：MacBook Air（Apple Silicon、32GB RAM）、ローカルSSD。macOS 27.2。実ライブラリの再解析はSMBのNASに接続して計測
- ビルド：`xcodegen generate` → `xcodebuild build` → `xcodebuild test`。ベンチはRelease
- GUI確認：2026-11-17、ユーザー確認済み（受け入れ #1／#2／#5／#6／#7、再解析中の体感）
- 数値：p95はnearest-rank、ウォームアップ1回＋30回。特に断らない限り1回の実行値

## 1. 結果の要約

| 項目 | 実測 | 目標 | 判定 |
| --- | --- | --- | --- |
| テスト | 279件成功 | 既存回帰なし | 成功 |
| 一覧「すべて」（21,622画像） | p50 81.9ms / p95 83.1ms | p95 150ms以内 | 目標内 |
| 一覧「フォルダ」（21,622画像） | p50 82.7ms / p95 88.6ms | p95 150ms以内 | 目標内 |
| プロンプト検索（21,622画像） | p50 80.8ms / p95 82.0ms | p95 150ms以内 | 目標内 |
| プロンプト検索2 | p50 80.0ms / p95 82.9ms | p95 150ms以内 | 目標内 |
| モデル検索 | p50 9.8ms / p95 10.1ms | p95 150ms以内 | 目標内 |
| LoRA検索 | p50 30.2ms / p95 30.5ms | p95 150ms以内 | 目標内 |
| Seed検索 | p50 0.1ms / p95 0.2ms | p95 150ms以内 | 目標内 |
| ★4以上 | p50 31.2ms / p95 31.8ms | p95 150ms以内 | 目標内 |
| 複合検索 | p50 5.6ms / p95 5.8ms | p95 150ms以内 | 目標内 |
| 並び（6種） | 最大 p95 96.4ms（★） | p95 150ms以内 | 目標内 |
| 再解析 21,622件（ローカルSSD、合成PNG） | 中央値 4,587.4ms（4,234.0 / 4,587.4 / 4,598.5） | 実測を記録 | 記録のみ |
| 再解析 1,141件（実ライブラリ、NAS） | 177,512.5ms（約2分58秒） | 実測を記録 | 記録のみ |
| 実Krea2画像の抽出 | プロンプト・モデル・Seed・Steps・CFG・サンプラーを取得 | 受け入れ1 | GUI確認済み |
| GUI確認（#1／#2／#5／#6／#7、再解析中の体感） | 2026-11-17 ユーザー確認済み | — | 完了 |
| ビューア送り | 未再計測 | p95 50ms以内 | 未確認（ビューアのコード変更なし） |

## 2. 一覧・検索・並びのp95

21,622件の合成v6 DB（`--seed-metadata 21622` 済み、ファイル実体なし）を使用した。`MadobeBench --p95` は各クエリをウォームアップ1回＋30回実行する。

```
db open: 136.2ms (includes backup and migration)
p95 filter all: items=21622 count=21622 n=30 median=81.9ms p95=83.1ms max=83.3ms
p95 filter favorites: items=0 count=0 n=30 median=0.0ms p95=0.1ms max=0.1ms
p95 filter rating4: items=7206 count=7206 n=30 median=31.8ms p95=32.1ms max=32.2ms
p95 filter recentlyAdded: items=200 count=200 n=30 median=0.9ms p95=1.0ms max=1.1ms
p95 filter recentlyViewed: items=0 count=0 n=30 median=0.2ms p95=0.2ms max=0.2ms
p95 filter missing: items=0 count=0 n=30 median=2.9ms p95=2.9ms max=2.9ms
p95 filter folder: items=21622 count=21622 n=30 median=82.7ms p95=88.6ms max=88.9ms
p95 search prompt: items=21622 count=21622 n=30 median=80.8ms p95=82.0ms max=103.4ms
p95 search prompt2: items=21622 count=21622 n=30 median=80.0ms p95=82.9ms max=84.2ms
p95 search model: items=2163 count=2163 n=30 median=9.8ms p95=10.1ms max=10.2ms
p95 search seed: items=1 count=1 n=30 median=0.1ms p95=0.2ms max=0.2ms
p95 search lora: items=4325 count=4325 n=30 median=30.2ms p95=30.5ms max=30.6ms
p95 search rating4: items=7206 count=7206 n=30 median=31.2ms p95=31.8ms max=32.1ms
p95 search combined: items=721 count=721 n=30 median=5.6ms p95=5.8ms max=5.9ms
p95 sort fileName: items=21622 n=30 median=81.3ms p95=81.6ms max=81.7ms
p95 sort addedAtDesc: items=21622 n=30 median=81.1ms p95=83.0ms max=102.4ms
p95 sort addedAtAsc: items=21622 n=30 median=76.7ms p95=78.4ms max=80.5ms
p95 sort fileDateDesc: items=21622 n=30 median=81.7ms p95=82.4ms max=83.5ms
p95 sort fileDateAsc: items=21622 n=30 median=80.5ms p95=82.6ms max=96.4ms
p95 sort rating: items=21622 n=30 median=95.5ms p95=96.4ms max=117.5ms
```

- 最大p95は並び「★」の96.4msで、目標150ms以内
- 初回の `db open` 136.2msはバックアップとv6移行を含む

## 3. 再解析の所要時間

### 3.1 21,622件の合成PNG（ローカルSSD）

1×1の合成PNG（495バイト）にComfyUI形式の `prompt` チャンクを埋め、21,622件のファイル行と一致させた。各実行前に `metadata_state = 2`、`metadata_parser_version = 1` へ戻している。

```
metadata: pendingBefore=21622 processed=21622 updated=21622 skipped=0 duration=4234.0ms
metadata states before: pending=0 parsed=0 none=21622 failed=0
metadata states after:  pending=0 parsed=21622 none=0 failed=0
```

| 実行 | 所要時間 | processed | updated | skipped |
| --- | ---: | ---: | ---: | ---: |
| 1 | 4,234.0ms | 21,622 | 21,622 | 0 |
| 2 | 4,587.4ms | 21,622 | 21,622 | 0 |
| 3 | 4,598.5ms | 21,622 | 21,622 | 0 |
| 中央値 | 4,587.4ms | 21,622 | 21,622 | 0 |

- 実行後の状態：parsed=21,622、version=2
- 2回目以降の `db open` は3.0ms
- M4のForge形式バックフィル（1,144.9ms）より遅い。`prompt` チャンクのJSON解釈と、`parameters`／`prompt` の両方の読み取りが増えたため。バックグラウンド処理で、目標時間は設けていない

### 3.2 実ライブラリ（1,191件、NAS）

実DBのコピーで、画像1,191件のうち登録フォルダ配下かつ実在行を持つ1,141件を再解析した。1回の実行。

```
metadata: pendingBefore=1141 processed=1141 updated=1141 skipped=0 duration=177512.5ms
metadata states before: pending=0 parsed=0 none=1191 failed=0
metadata states after:  pending=0 parsed=931 none=260 failed=0
```

- 所要時間：177,512.5ms（約2分58秒）
- 1,141件を処理し、読み取り失敗によるskipは0
- 残り50行は `folder_id` が NULL の未登録行のため、バックフィル候補外（version 1のまま）
- この実行でComfyUIの `raw_parameters` を持つ画像が13件になった

### 3.3 アプリ起動時の確認

- 該当のKrea2画像を旧状態（`metadata_state = 2`、`metadata_parser_version = 1`）に戻したDBコピーで、アプリ起動後12秒以内にパース済み・version 2になった
- 未登録の実体なし行11件も、起動後12秒以内に `is_missing = 1` になった
- これはM8-1の「新しい画像から再解析する」とM8-2の未登録行確認の動作確認で、通し時間の計測値ではない

## 4. ComfyUI画像の検索・絞り込み

実ライブラリの再解析後のDBで、インデックスと列の値を確認した。

| 確認 | 結果 |
| --- | ---: |
| `raw_parameters` が `{` で始まるComfyUI画像 | 13件 |
| FTSで「日本人」を含む行 | 4件 |
| モデル `Moody-Krea-Mix-v8_00001__clean-int8_convrot.safetensors` | 13件 |
| Seed `1734207933` | 1件 |

- 検索・モデル／Seed絞り込みは既存のFTS・列検索を使うため、追加のUI・SQLはない
- アプリの検索クエリ経路（`LibraryQuery` / `fetchItems`）でのComfyヒットは単体テストで確認済み

## 5. 受け入れ状況

| # | 受け入れ | 状況 |
| --- | --- | --- |
| 1 | Krea2画像のプロンプト・モデル・Seed・LoRAがインスペクタに出る | 実ファイルの抽出とGUI表示を確認済み（2026-11-17）。LoRAは対象画像に無し |
| 2 | ComfyUI画像がプロンプト検索・モデル／LoRA絞り込みに出る | 単体テスト・実DBのFTS／モデル／Seed件数・GUI操作を確認済み（2026-11-17） |
| 3 | 登録済みComfyUI画像が再解析で遡って埋まる | 実ライブラリ1,141件の再解析で確認 |
| 4 | Forge画像の抽出が壊れていない | 既存テストと21,622件の再解析（parsed）で確認 |
| 5 | missingパスだけ記録削除でき、パス全文がダイアログに出る | 単体テストとGUI操作・ダイアログ表示を確認済み（2026-11-17） |
| 6 | 最後のパス削除で「最後に確認されたパス」付きの実体なしになる | 単体テストとGUI操作を確認済み（2026-11-17） |
| 7 | 実在パス表示・Finder表示・パージを壊さない | 既存テスト・追加テスト・Finderに表示のGUI操作を確認済み（2026-11-17） |
| 8 | DBスキーマ変更なし、一覧・検索p95 150ms以内 | スキーマ変更なし。最大p95 96.4ms |

## 6. 未確認項目

- ビューア送り（キー入力から表示まで50ms）の再計測。M8ではビューアのコードを変えていないため、M7の実測（ローカルp95 12.4ms、NAS p95 26.2ms）をそのまま扱う
- 21,622件の実NAS再解析。今回はローカル21,622件（合成）と実NAS1,141件を測った
- メモリ使用量（M8では新しい常駐キャッシュを追加していない）

## 7. 実行コマンド

```sh
xcodegen generate
xcodebuild -project Madobe.xcodeproj -scheme Madobe \
  -configuration Debug -derivedDataPath .build build
xcodebuild -project Madobe.xcodeproj -scheme Madobe \
  -destination 'platform=macOS' test

xcodebuild -project Madobe.xcodeproj -scheme MadobeBench \
  -configuration Release -derivedDataPath .build build

# 一覧・検索・並びのp95
MADOBE_DATA_ROOT=/tmp/madobe-m8-bench \
MADOBE_CACHE_ROOT=/tmp/madobe-m8-cache \
  .build/Build/Products/Release/MadobeBench --p95

# 再解析（DBコピーで実行する）
MADOBE_DATA_ROOT=/tmp/madobe-m8-reanalysis \
MADOBE_CACHE_ROOT=/tmp/madobe-m8-cache \
  .build/Build/Products/Release/MadobeBench --metadata
```
