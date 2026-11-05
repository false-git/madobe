# M5.5 グリッド性能計測

- 対象：約723枚の実ライブラリ相当データでのグリッド表示・スクロール
- 作成日：2026-11-05
- 状態：CLI計測、signpost、sample、Animation Hitchesを実施。トラックパッド実操作、フィルタ切替のGUI計測は未確認

## 1. 環境

| 項目 | 値 |
| --- | --- |
| マシン | MacBook Air (Apple M5, 32GB) |
| OS | macOS 27.2 |
| Swift | 6.4.2 |
| 実行 | Debugビルドのアプリ |
| データ | 実ライブラリDBのコピー（723枚）、サムネイルキャッシュ723件 |

## 2. 修正前

### 2.1 一覧クエリ

`MadobeBench --filters`（723枚、Releaseビルド）。

| 条件 | 時間 |
| --- | ---: |
| すべて | 14.9ms |
| 最近追加 | 2.5ms |
| 最近見た | 0.7ms |
| フォルダ | 0.5ms |

アプリの `library.query` signpost は 0.7ms、1.5ms、16.6ms。一覧クエリ自体はスクロールの主因ではなかった。

### 2.2 サムネイル読み込み

スクロール中の `thumbnail.load` 170件。

| 指標 | 値 |
| --- | ---: |
| p50 | 18.2ms |
| p90 | 28.1ms |
| p95 | 76.0ms |
| 最大 | 124.2ms |

### 2.3 `sample`（1ms、メインスレッド4,706サンプル）

call graph上で各関数が現れたサンプル数の合計（同じサンプル内で複数回現れる場合は重複計上）。

| 項目 | サンプル数 |
| --- | ---: |
| `ThumbnailCell.helpText` 経路 | 5,904 |
| うち `URL.init` → `lstat` の代表分岐 | 655 |
| `finderRevealAction` を含む経路 | 941 |
| `ThumbnailCell.body` | 5,642 |
| `ThumbnailStore.thumbnailData` | 58 |
| `lstat` 全体 | 2,735 |

`helpText` の `URL(fileURLWithPath:).lastPathComponent` が、body評価のたびにメインスレッドで `lstat` を呼んでいた。

### 2.4 Animation Hitches

起動直後を含む15秒区間。

- 12件のhitch
- 最大 816.7ms、333.3ms、200.0ms、116.7ms、101.8ms など
- potential hangs は最大 767.3ms

## 3. 修正内容

- `LibraryItem` に `sourceFileName` を追加し、一覧クエリの `image_files.file_name` を保持
- `ThumbnailCell.helpText` から `URL(fileURLWithPath:)` を削除し、DBのファイル名を使う
- `LibraryStore` に `itemsByID` を持たせ、Finder表示メニューの構築ごとに全件Dictionaryを作らない

表示内容、並び、件数は変更していない。

## 4. 修正後

### 4.1 サムネイル読み込み

同じ手順でスクロールした `thumbnail.load` 185件。

| 指標 | 修正前 | 修正後 |
| --- | ---: | ---: |
| p50 | 18.2ms | 11.2ms |
| p90 | 28.1ms | 14.5ms |
| p95 | 76.0ms | 15.0ms |
| 最大 | 124.2ms | 16.9ms |

### 4.2 `sample`（1ms、メインスレッド）

call graph上の出現サンプル数の合計。

| 項目 | 修正前 | 修正後 |
| --- | ---: | ---: |
| `helpText` 経路 | 5,904 | 0 |
| `finderRevealAction` 経路 | 941 | 0 |
| `lstat` 全体 | 2,735 | 0 |
| `ThumbnailCell.body` | 5,642 | 139 |
| `ScrollPrefetch` | 688 | 89 |
| `ThumbnailStore.thumbnailData` | 58 | 76 |

`helpText`・`finderRevealAction`・`lstat` がサンプルから消えたことを確認した。

### 4.3 Animation Hitches

同じく起動直後を含む15秒区間。

- 12件のhitch
- 最大 83.3ms、66.7ms、66.7ms、66.7ms、50.0ms など
- potential hangs は最大 115.0ms

最大hitchは 816.7ms から 83.3ms に減少した。hitchの件数自体は12件だが、16.7〜83.3msの範囲に収まった。

## 5. テスト

`xcodebuild test` で184件成功。

## 6. 未確認

- トラックパッドでの実スクロール体感
- サイドバーのフィルタ切替のGUI時間
- 10,000枚グリッドでの再計測
- メモリ使用量
- 実NAS上のファイルでのスクロール
