# M7 実測メモ：サイドバーの整理とビューアの連続ズーム

- 計測日：2026-11-11〜12（M7-5は2026-11-12）
- 対象：`M7` ブランチ（M7-1〜M7-4完了時点）
- 環境：MacBook Air（Apple Silicon、32GB RAM）、ローカルSSD。macOS 27.2。M7-5ではSMBのNASに接続して計測
- ビルド：`xcodegen generate` → `xcodebuild build` → `xcodebuild test`。ベンチはRelease
- 数値：特に断らない限り反復計測の中央値。p95はnearest-rankで算出。サンプル数は各表に記す

## 1. 結果の要約

| 項目 | 実測 | 目標 | 判定 |
| --- | --- | --- | --- |
| 一覧「すべて」（21,622画像） | 81.0ms（94.7 / 80.7 / 81.0） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| 一覧「フォルダ」（21,622画像） | 82.2ms（82.2 / 80.4 / 82.2） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| ★4以上 | 30.4ms（30.4 / 29.5 / 30.4） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| 最近追加（200件上限） | 1.7ms（1.8 / 1.7 / 1.7） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| 最近見た（0件） | 0.3ms（0.2 / 0.3 / 0.3） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| missing（0件） | 2.8ms（2.8 / 3.1 / 2.8） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| プロンプト検索 | 79.8ms（94.0 / 79.8 / 79.7） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| モデル検索 | 9.6ms（9.6 / 10.0 / 9.1） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| LoRA検索 | 30.6ms（30.6 / 31.7 / 29.7） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| 複合検索 | 6.2ms（6.3 / 6.2 / 6.1） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| 並び：ファイル名 | 81.5ms（93.4 / 81.5 / 77.1） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| 並び：追加日時（新しい順） | 75.3ms（75.3 / 76.8 / 72.7） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| 並び：★ | 87.5ms（91.1 / 87.5 / 86.1） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| ズームデコード 25%（3ファイル×3回） | 中央値174.4ms、最小163.3ms、最大345.1ms | 実測を記録 | 記録のみ |
| ズームデコード 50%（3ファイル×3回） | 中央値186.2ms、最小168.9ms、最大376.8ms | 実測を記録 | 記録のみ |
| ズームデコード 100%（フルデコード、3ファイル×3回） | 中央値125.5ms、最小125.1ms、最大252.4ms | 実測を記録 | 記録のみ |
| v5→v6移行（21,622画像、バックアップ込みの初回db open） | 46.6ms | バックアップを除いて1秒以内 | 目標内 |
| v6適用後の再オープン（21,622画像） | 3.8 / 3.7 / 3.8ms（中央値3.8ms） | 起動を悪化させない | 目標内 |
| M7-4 一覧「すべて」（21,622画像） | 88.1ms（98.3 / 86.5 / 88.1） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| M7-4 一覧「フォルダ」 | 87.2ms（87.2 / 86.3 / 90.0） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内（p95は未算出） |
| M7-4 プロンプト検索 | 87.1ms（98.1 / 87.1 / 86.8） | p95 150ms以内（3回の中央値で確認） | 中央値は目標内 |
| ビューア送り ローカル（n=50） | p50 8.9ms / p95 12.4ms / max 14.2ms | p95 50ms以内 | 目標内 |
| ビューア送り NAS（n=50） | p50 10.6ms / p95 26.2ms / max 43.9ms | p95 50ms以内 | 目標内 |
| M7-5 一覧「すべて」p95（n=30） | p50 81.0ms / p95 84.3ms | p95 150ms以内 | 目標内 |
| M7-5 一覧「フォルダ」p95（n=30） | p50 82.3ms / p95 82.8ms | p95 150ms以内 | 目標内 |
| M7-5 プロンプト検索p95（n=30） | p50 80.9ms / p95 86.5ms | p95 150ms以内 | 目標内 |
| M7-5 並び「★」p95（n=30） | p50 93.9ms / p95 94.9ms | p95 150ms以内 | 目標内 |
| NASズームデコード 25%（大画像、n=60） | p50 209.5ms / p95 396.0ms | 実測を記録 | 記録のみ |
| NASズームデコード 50%（大画像、n=60） | p50 198.7ms / p95 381.7ms | 実測を記録 | 記録のみ |
| NASズームデコード 100%（大画像、n=60） | p50 150.9ms / p95 289.6ms | 実測を記録 | 記録のみ |
| テスト | 243件成功 | 既存回帰なし | 成功 |

補足：

- 21,622枚のDBは`MadobeBench --create-v4 --seed-images 21622`で作り、v5へ移行後、`--seed-metadata 21622`でメタデータを入れた。実画像ではなくシード行で測っている
- v4→v5の移行を含む初回`db open`は50.3ms。移行後の再オープンは1.8〜7.4ms
- v5→v6の移行を含む初回`db open`は46.6ms。移行後の再オープンは3.7〜3.8ms。M7-4の回帰はM7-3とは別のDBで測った
- ズームデコードは生成したPNG 3枚（4,000×3,000、3,000×4,000、6,000×4,000）をローカルSSDから読んだ。画像の内容はグラデーションで、実写真ではない
- ズームデコードは`ImageDecoder`を直接呼び、メモリキャッシュなしで測った。ビューアの実表示ではキャッシュヒットで短くなる場合がある
- 100%は実装上フルデコードと同じ経路になるため、「100%」と「フル」を分けずに1条件で測った
- ズームデコードは25%・50%より100%の方が速い結果になった。生成画像とImageIOのサムネイル生成経路の影響と考えられるが、原因は特定していない
- NAS上のズームデコードは、M7-5で実画像と同一の大画像コピーの両方を計測した（§2.7）

## 2. 計測手順と生データ

### 2.1 回帰（一覧・検索・並び）

```sh
ROOT=/tmp/madobe-m7-db
CACHE=/tmp/madobe-m7-cache

MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE \
  MadobeBench --create-v4 --seed-images 21622

MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE \
  MadobeBench --seed-metadata 21622

for i in 1 2 3; do
  MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE MadobeBench --filters
  MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE MadobeBench --search
  MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE MadobeBench --sorts
done
```

一覧・検索・並びの個別の生値は§1の括弧内のとおり。3回の中央値は全項目で150ms以内だった。p95はサンプル3件では算出していない。

### 2.2 ズームデコード

```sh
MADOBE_CACHE_ROOT=/tmp/madobe-m7-cache \
  MadobeBench --zoom-decode /tmp/madobe-m7-images
```

結果：

```text
zoom-decode file: a-4000x3000.png pixels=4000x3000
  25%  maxPixel=1024  time=171.8ms
  50%  maxPixel=2048  time=178.6ms
  100% maxPixel=full  time=125.3ms

zoom-decode file: b-3000x4000.png pixels=3000x4000
  25%  maxPixel=1024  time=170.4ms
  50%  maxPixel=2048  time=176.0ms
  100% maxPixel=full  time=125.3ms

zoom-decode file: c-6000x4000.png pixels=6000x4000
  25%  maxPixel=1536  time=341.4ms
  50%  maxPixel=3072  time=348.8ms
  100% maxPixel=full  time=251.2ms

summary 25%:  median=174.4ms min=163.3ms max=345.1ms
summary 50%:  median=186.2ms min=168.9ms max=376.8ms
summary 100%: median=125.5ms min=125.1ms max=252.4ms
```

各ファイル3回の中央値を出し、その9サンプルの中央値・最小・最大を要約に使った。

### 2.3 M7-4 v5→v6移行と回帰

```sh
ROOT=/tmp/madobe-m7-v6-db
CACHE=/tmp/madobe-m7-v6-cache

MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE \
  MadobeBench --create-v5 --seed-images 21622

MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE \
  MadobeBench --seed-metadata 21622

for i in 1 2 3; do
  MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE MadobeBench --filters
  MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE MadobeBench --search
  MADOBE_DATA_ROOT=$ROOT MADOBE_CACHE_ROOT=$CACHE MadobeBench --sorts
done
```

結果：

```text
v5→v6 migration db open: 46.6ms (includes backup and migration)
reopen: 3.8ms
reopen: 3.7ms
reopen: 3.8ms

filter all:            98.3 / 86.5 / 88.1ms (median 88.1ms)
filter folder:         87.2 / 86.3 / 90.0ms (median 87.2ms)
filter rating4:        32.2 / 32.1 / 33.3ms (median 32.2ms)
filter recentlyAdded:   1.8 /  1.8 /  1.9ms (median 1.8ms)
filter recentlyViewed:  0.2 /  0.2 /  0.2ms
filter missing:         2.8 /  3.0 /  3.5ms (median 3.0ms)
search prompt:         98.1 / 87.1 / 86.8ms (median 87.1ms)
search prompt2:        83.4 / 85.4 / 83.2ms (median 83.4ms)
search model:          10.5 / 10.5 / 10.0ms (median 10.5ms)
search lora:           32.8 / 32.8 / 31.2ms (median 32.8ms)
search rating4:        31.9 / 32.3 / 32.1ms (median 32.1ms)
search combined:        6.7 /  6.8 /  6.2ms (median 6.7ms)
sort fileName:         97.9 / 88.4 / 82.2ms (median 88.4ms)
sort addedAtDesc:      81.6 / 82.5 / 78.2ms (median 81.6ms)
sort addedAtAsc:       79.8 / 75.8 / 74.6ms (median 75.8ms)
sort fileDateDesc:     86.6 / 83.5 / 80.1ms (median 83.5ms)
sort fileDateAsc:      82.9 / 79.6 / 78.9ms (median 79.6ms)
sort rating:           97.9 / 93.8 / 92.4ms (median 93.8ms)
```

バックアップは1世代作成された。移行後の`images.last_seen_path`は既存行すべてNULLだった。M7-4以前に孤児化した既存2件もNULLのままで、パスは復元していない。

### 2.4 テスト

```sh
xcodegen generate
xcodebuild -project Madobe.xcodeproj -scheme Madobe \
  -configuration Debug -derivedDataPath .build build
xcodebuild -project Madobe.xcodeproj -scheme Madobe \
  -destination 'platform=macOS' test
```

結果：243件成功（41スイート）。M7で追加したテストは次のとおり。

- サイドバーのフォルダツリー：9件
- フォルダグループの開閉状態の保存・復元：1件
- ズームの倍率・アンカー・クランプ・パン・スクロール倍率・デコードバケット・解除：10件
- キーボードショートカット一覧の期待値更新：既存テスト内
- M7-4：v5→v6移行1件、上書き孤児化1件、複数行がある場合の非記録1件、ファイル行が戻ったときのNULL化（既存の上書きテスト内）

### 2.5 M7-5 ビューア送り（ローカル／NAS）

M2-6と同じ方法を使った。ビューアを開き、先読みが効いた状態で `→` を50回入力し、`MADOBE_PERF=1` の `viewer.navigation` を集計した。

- ローカル：1,600×1,200の生成PNG 60枚をローカルSSDの一時フォルダに置き、走査したDBで計測
- NAS：実ライブラリDBのコピーから動画と孤児行を除いたDBを使い、画像本体はNASから読んだ。ローカル計測とは画像セットが異なる
- キー間隔：0.25秒
- p95：nearest-rank

| 条件 | n | p50 | p95 | max | 最小 |
| --- | --- | --- | --- | --- | --- |
| ローカルSSD | 50 | 8.9ms | 12.4ms | 14.2ms | 3.6ms |
| NAS（SMB） | 50 | 10.6ms | 26.2ms | 43.9ms | 5.7ms |

どちらもp95 50ms以内。NASの最初の3サンプルは43.9ms、31.3ms、26.2msで、先読みが温まる前の値。M2-6の参考値（ローカルp95 7.2ms、NAS p95 6.9ms）とは画像セットと解像度が異なるため、単純比較しない。

### 2.6 M7-5 既存回帰のp95

`MadobeBench --p95` を追加し、各クエリをウォームアップ1回＋30回実行してp95を出した。21,622画像のv6 DBを使用。

```text
p95 filter all:            items=21622 n=30 median=81.0ms p95=84.3ms max=86.2ms
p95 filter favorites:      items=0     n=30 median=0.0ms  p95=0.1ms  max=0.1ms
p95 filter rating4:        items=7206  n=30 median=31.1ms p95=31.8ms max=32.1ms
p95 filter recentlyAdded:  items=200   n=30 median=0.9ms  p95=1.0ms  max=1.0ms
p95 filter recentlyViewed: items=0     n=30 median=0.2ms  p95=0.2ms  max=0.2ms
p95 filter missing:        items=0     n=30 median=2.7ms  p95=2.7ms  max=2.7ms
p95 filter folder:         items=21622 n=30 median=82.3ms p95=82.8ms max=83.2ms
p95 search prompt:         items=21622 n=30 median=80.9ms p95=86.5ms max=86.9ms
p95 search prompt2:        items=21622 n=30 median=80.8ms p95=81.8ms max=81.8ms
p95 search model:          items=2163  n=30 median=9.8ms  p95=10.0ms max=10.1ms
p95 search seed:           items=1     n=30 median=0.1ms  p95=0.1ms  max=0.1ms
p95 search lora:           items=4325  n=30 median=30.1ms p95=30.7ms max=30.7ms
p95 search rating4:        items=7206  n=30 median=30.9ms p95=31.3ms max=31.4ms
p95 search combined:       items=721   n=30 median=5.3ms  p95=5.5ms  max=5.6ms
p95 sort fileName:         items=21622 n=30 median=80.1ms p95=80.7ms max=80.7ms
p95 sort addedAtDesc:      items=21622 n=30 median=81.3ms p95=86.8ms max=88.1ms
p95 sort addedAtAsc:       items=21622 n=30 median=76.9ms p95=79.9ms max=81.0ms
p95 sort fileDateDesc:     items=21622 n=30 median=80.6ms p95=81.7ms max=82.0ms
p95 sort fileDateAsc:      items=21622 n=30 median=80.3ms p95=80.9ms max=80.9ms
p95 sort rating:           items=21622 n=30 median=93.9ms p95=94.9ms max=100.4ms
```

全項目でp95 150ms以内。

### 2.7 M7-5 NASでのズームデコード

`MadobeBench --zoom-decode` の反復回数を20回に増やし、p95を追加した。`ImageDecoder`を直接呼び、メモリキャッシュなしで測っている。

**ローカルSSD・大画像3枚（4,000×3,000、3,000×4,000、6,000×4,000）**

| 条件 | n | p50 | p95 | max |
| --- | --- | --- | --- | --- |
| 25% | 60 | 172.4ms | 351.0ms | 354.8ms |
| 50% | 60 | 174.1ms | 343.9ms | 378.5ms |
| 100%（フル） | 60 | 128.2ms | 255.8ms | 257.2ms |

**NAS（SMB）・同じ大画像3枚を一時フォルダへコピー**

| 条件 | n | p50 | p95 | max |
| --- | --- | --- | --- | --- |
| 25% | 60 | 209.5ms | 396.0ms | 456.5ms |
| 50% | 60 | 198.7ms | 381.7ms | 410.7ms |
| 100%（フル） | 60 | 150.9ms | 289.6ms | 298.8ms |

**NAS（SMB）・実ライブラリ画像6枚（1,216×832）**

| 条件 | n | p50 | p95 | max |
| --- | --- | --- | --- | --- |
| 25% | 120 | 49.8ms | 52.8ms | 54.0ms |
| 50% | 120 | 50.5ms | 53.9ms | 56.0ms |
| 100%（フル） | 120 | 47.9ms | 51.9ms | 57.5ms |

大画像の同一条件では、NASの中央値はローカルより約20〜35%遅い（25%: 172.4→209.5ms、50%: 174.1→198.7ms、100%: 128.2→150.9ms）。実ライブラリ画像は約0.8〜1MPと小さいため、数値を単純比較しない。

### 2.8 M7-5 実表示でのsignpost

- `viewer.navigation`：§2.5のローカル50件・NAS50件を数値ログで集計した。
- `viewer.zoomDecode`：実表示でNASの画像をズームし、signpostのbegin/endを15回観測した。キャッシュヒット11回はほぼ0ms、非キャッシュは38ms、44ms、47ms、90.9ms（フルデコード1回）。数値ログは出していないため、安定したp95は未算出。
- `image.downsample`：NASのビューア送り中に130〜170ms程度のバックグラウンド先読みが記録されたが、表示待ちには現れていない（先読みが先行している）。

## 3. GUI・実環境の確認状況

| 項目 | 状態 |
| --- | --- |
| サイドバーの節順（ライブラリ→コレクション→フォルダ→タグ） | ユーザー確認済み |
| フォルダの親ディレクトリごとのグループ表示 | ユーザー確認済み |
| グループの開閉 | ユーザー確認済み |
| 開閉状態の再起動後の保持 | ユーザー確認済み |
| フォルダの選択・件数・再スキャン・登録解除・到達不可表示 | ユーザー確認済み |
| 別ボリュームをまたぐ同名グループのラベル | ユーザー確認済み |
| ピンチによるズーム | ユーザー確認済み |
| `⌘`＋スクロールのズーム | ユーザー確認済み（向きは修正後に確認済み） |
| ダブルクリックのフィット⇔原寸 | ユーザー確認済み |
| ズーム時の上部バー・下部バーの表示 | ユーザー確認済み（レイアウト修正後） |
| フルスクリーン | ユーザー確認済み |
| `⌘+`／`⌘-`／`⌘0` のGUI操作 | ユーザー確認済み |
| 2本指スワイプ・ホイール・`Shift`＋ホイールのパン | ユーザー確認済み |
| `WASD` のパン、幅フィット・原寸での無効化 | ユーザー確認済み |
| 拡大後の細部の読み取り（再デコード） | ユーザー確認済み（数値は§2.2） |
| 動画・スライドショーの既存挙動 | ユーザー確認済み（自動テストも成功） |
| ショートカット一覧の新しい項目 | ユーザー確認済み（カタログの自動テストも成功） |
| 最終確認パスの表示（M7-4） | 未確認（実装・自動テストのみ） |
| ビューア送り（ローカル／NAS） | 計測済み（§2.5） |
| 実表示の`viewer.zoomDecode` | signpostのみ観測（§2.8） |
| 幅フィット・原寸からズームしたときの見た目 | ユーザー確認済み |

## 4. 未計測・未確認

- `viewer.zoomDecode` の数値ログ（signpostのbegin/endのみ。安定したp95は未算出）
- `image.downsample`の実表示でのp95（先読み中に130〜170ms程度を観測したが、サンプル集計は未実施）
- M7-4の「最後に確認されたパス」表示と注記のGUI確認
- M7-4より前に孤児化した既存2件のパス（DB・バックアップに情報が無く復元不可）
- 体感の引っ掛かり、Hitch Time（M2-6から継続して未計測）

## 5. signpost

| signpost | 意味 |
| --- | --- |
| `viewer.zoomDecode` | ズーム停止後の再デコード |
| `viewer.navigation` | 画像送り（既存） |
| `image.downsample` | ダウンサンプルデコード（ズームのサイズバケットもここを通る） |
| `image.fullDecode` | 100%以上のフルデコード |

既存の`library.open`、`library.query`、`search.query`、`thumbnail.load`、`scan.auto`等は継続する。M7-5では`viewer.navigation`（ローカル50件・NAS50件）と`viewer.zoomDecode`（実表示15回）を集計した。`viewer.zoomDecode`はsignpostのbegin/endのみで、数値ログは出していない。

## 6. 受け入れ項目との対応

| # | 受け入れ | 状態 |
| --- | --- | --- |
| 1 | フォルダが親ディレクトリごとにグループ表示され、開閉でき、再起動後も保持 | 満たした（ユーザー確認済み） |
| 2 | サイドバーの並びが ライブラリ→コレクション→フォルダ | 満たした |
| 3 | フォルダの従来操作が階層化の前後で変わらない | 満たした |
| 4 | ピンチ／`⌘`＋スクロール／`⌘+`・`⌘-` でズームし、`⌘0` でフィット | 満たした（ユーザー確認済み） |
| 5 | 拡大中に2本指スワイプと`WASD`でパン。画像送りでリセット | 満たした（ユーザー確認済み） |
| 6 | 拡大時に必要な解像度で再デコードされる | 満たした（ユーザー確認済み。数値は§2.2） |
| 7 | 動画・スライドショー・フルスクリーンの既存挙動を壊さない | 満たした（ユーザー確認済み。自動テストも成功） |
| 8 | 一覧・検索の回帰がp95 150ms以内 | M7-5でp95を算出し、全項目150ms以内（§2.6） |
| 9 | 同一パスの上書きで孤児化した画像に `last_seen_path` が記録され、インスペクタで区別表示される。ファイル行が戻るとNULLに戻る。v5→v6移行で既存データが保持される | 実装・自動テスト済み。GUI確認は未実施 |
