# M1 性能計測（SPEC §8.3）

- 対象：M1 ビューア単体
- 作成日：2026-11-04
- 状態：計測用ログ実装済み・予備計測済み（1,000枚NASでの最終確認は未）

## 1. 判定基準（SPEC §8.3）

1. サムネイル生成済みの状態で、10,000枚のグリッドをスクロールしても体感の引っ掛かりがない
2. 先読みが効いている状態での次画像表示：キー入力から表示まで **50ms以内**（ローカル／NAS共通）
3. スライドショー再生中に切り替えで黒画面の待ちが出ない（M3で再計測）

M1の受け入れは、NAS上の1,000枚フォルダで 1 と 2 を確認すること。

## 2. 計測環境

| 項目 | 値 |
| --- | --- |
| マシン | MacBook Air (Apple M5, 32GB) |
| OS | macOS 27.2 |
| Swift | 6.4.2 |
| NAS | `/Volumes/qnap`（SMB） |
| 予備計測フォルダ | `/Volumes/qnap/AI/txt2img-images`（169枚、SDXL PNG） |

## 3. CLIベンチマーク

アプリ本体と同じ実装（`FolderScanner` / `ThumbnailStore` / `ImageCache`）を直接使う。

```sh
swiftc -swift-version 6 -O \
  -o .build/media-benchmark \
  Settings/AppSettings.swift App/PerformanceLog.swift \
  Scanner/FolderScanner.swift Scanner/FileFingerprint.swift \
  Thumbnail/ThumbnailSize.swift Thumbnail/ThumbnailGenerator.swift \
  Thumbnail/ThumbnailDiskCache.swift Thumbnail/ThumbnailPruner.swift \
  Thumbnail/ThumbnailStore.swift \
  ImageCache/DecodedImage.swift ImageCache/ImageDisplayMode.swift \
  ImageCache/ImageDecoder.swift ImageCache/ImageCache.swift \
  Tools/media-benchmark.swift
```

```sh
# キャッシュを分離して、既存のサムネイルに影響させない
MADOBE_CACHE_ROOT=/tmp/madobe-bench-cache \
  .build/media-benchmark /path/to/folder [limit] [maxPixelSize]
```

計測項目：

- `scan`：フォルダ列挙
- `thumbnail cold`：8並列でのサムネイル生成（256px、ディスク書き込み込み）
- `thumbnail disk read`：ディスクキャッシュ読み（メモリキャッシュを介さない）
- `viewer decode cold`：ビューア用ダウンサンプルデコード（既定 maxPixelSize 1600）
- `memory cache hit`：表示用メモリキャッシュのヒット
- `prefetch 5 concurrent`：前方3＋後方2を並列先読みした所要時間
- `navigation after prefetch`：先読み済み画像の取得（SwiftUI描画は含まない）

`MADOBE_CACHE_ROOT` は開発・計測時だけキャッシュ先を分離するための環境変数。通常起動では未設定なので `~/Library/Caches/Madobe` を使う。

## 4. アプリでの計測

### 4.1 数値ログ

`MADOBE_PERF=1` で起動すると、キー入力→表示完了とサムネイル要求→表示の所要時間をログに出す。

```sh
MADOBE_PERF=1 .build/Build/Products/Debug/Madobe.app/Contents/MacOS/Madobe
```

別ターミナルで購読：

```sh
log stream --style compact \
  --predicate 'subsystem == "net.wizard-limit.madobe" AND category == "performance"' \
  --level info | tee /tmp/madobe-perf.log
```

出力例：

```
viewer.navigation 12.3ms 00042.png
thumbnail.load 0.4ms 00042.png
```

### 4.2 Instruments（signpost）

Instruments を開き、**Points of Interest** テンプレートで Madobe を記録する。次の区間が見える。

| signpost | 意味 |
| --- | --- |
| `viewer.navigation` | キー入力から画像のデコード・表示状態反映まで |
| `thumbnail.load` | セルのサムネイル要求から表示データ取得まで |
| `image.downsample` | ImageIOのダウンサンプルデコード |
| `image.fullDecode` | 原寸モードのフルデコード |

### 4.3 手順（1,000枚）

1. 1,000枚のフォルダを開き、グリッドを最後までスクロールしてサムネイルを生成させる
2. アプリを再起動し、同じフォルダを開く
3. グリッドを上下に10秒連続スクロールし、引っ掛かりの有無を確認
4. ビューアを開き、`→` を10秒間連打する
5. ログから `viewer.navigation` の p50 / p95 / max を出す
6. 先読みが間に合わない場合、`MADOBE_PERF` のログと `viewer.navigation` 区間でデコード待ちか描画待ちかを切り分ける

p50/p95 の簡易集計：

```sh
grep 'viewer.navigation' /tmp/madobe-perf.log \
  | sed -E 's/.*viewer\.navigation ([0-9.]+)ms.*/\1/' \
  | sort -n \
  | awk '{a[NR]=$1} END {printf "n=%d p50=%.1fms p95=%.1fms max=%.1fms\n", NR, a[int(NR*0.5)], a[int(NR*0.95)], a[NR]}'
```

### 4.4 先読み枚数の調整

再ビルドせずに変えられる（設定UIはM2以降）。

```sh
defaults write net.wizard-limit.madobe prefetchForwardCount -int 5
defaults write net.wizard-limit.madobe prefetchBackwardCount -int 2
defaults delete net.wizard-limit.madobe prefetchForwardCount
```

## 5. 予備計測結果（2026-11-04）

**注意**：NAS上に1,000枚のフォルダが見つからなかったため、169枚で予備計測した。1,000枚での最終確認は未実施。

### 5.1 NAS 169枚（SDXL PNG）

`MADOBE_CACHE_ROOT` を分離したコールド状態。

```
scan: 169 images in 30.0ms
thumbnail cold: total=2644.1ms failures=0
thumbnail cold (item): n=169 avg=123.4ms p50=118.8ms p95=159.1ms max=172.7ms
thumbnail disk read:   n=169 avg=0.0ms p50=0.0ms p95=0.0ms
viewer decode cold:    n=100 avg=58.7ms p50=59.1ms p95=64.1ms max=79.6ms
memory cache hit:      n=100 avg=0.1ms p50=0.1ms p95=0.1ms max=0.3ms
prefetch 5 concurrent: total=104.4ms
navigation after prefetch: n=5 avg=0.1ms p50=0.1ms p95=0.1ms
```

考察：

- サムネイル生成は8並列で169枚2.6秒。単純比例で1,000枚約16秒（SPEC目標の1分以内）
- ビューアのコールドデコードはp50 59msで、単発では50msをわずかに超える
- 先読み5枚を並列化すると104msで完了し、その後の取得は0.1ms。**先読みが1枚分以上先行していれば50ms以内に収まる**
- 先読みを逐次実行していた場合、5枚で約300msかかっていた。並列化で約1/3に短縮

### 5.2 ローカルSSD 1,000枚（合成512px JPEG）

```
scan: 1000 images in 43.6ms
thumbnail cold: total=178.5ms failures=0
thumbnail cold (item): n=1000 avg=1.4ms p50=1.3ms p95=1.8ms
viewer decode cold:    n=100 avg=0.5ms p50=0.5ms p95=0.6ms
memory cache hit:      n=100 avg=0.0ms
```

合成画像が小さいため参考値。列挙と並列生成が枚数に対して線形に近いことの確認。

## 6. チューニング履歴

| 日付 | 変更 | 理由 |
| --- | --- | --- |
| 2026-11-04 | 先読みを逐次→前方3並列＋後方2並列 | NASのコールドデコードが約60ms/枚で、逐次5枚だと約300msかかり先読みが間に合わないため |

## 7. 未確認・残課題

- [ ] NAS上の1,000枚フォルダでグリッドスクロールの体感確認
- [ ] NAS上の1,000枚フォルダで `viewer.navigation` p95 ≤ 50ms
- [ ] メモリ使用量が512MBキャッシュ上限を守っているか（InstrumentsのAllocations）
- [ ] 原寸モードで巨大画像を開いたときのメモリピーク
- [ ] 10,000枚グリッドのスクロール（M2以降、DB導入後に再計測）
