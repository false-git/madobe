# M2 性能計測

- 対象：M2-2 初回スキャン（予備計測）
- 作成日：2026-11-04
- 状態：ローカル合成画像のみ計測。NAS実機と差分スキャンはM2-3／M2-6で追加

## 1. 今回の目的

M2-2のスキャンパイプライン（列挙 → SHA-256 → 画像プロパティ → DB登録）が、1,000枚で破綻しないことを確認する。NASの実画像とSDXL PNGのサイズはM2-6で計測する。

## 2. 環境

| 項目 | 値 |
| --- | --- |
| マシン | MacBook Air (Apple M5, 32GB) |
| OS | macOS 27.2 |
| Swift | 6.4.2 |
| DB | GRDB 7.12.0、WAL |
| 画像 | ローカルSSD上の合成16×16 PNG 1,000枚 |
| 実行 | Releaseビルドの `MadobeBench` |

DBは `MADOBE_DATA_ROOT` で一時ディレクトリに分離した。数値は1回の実行結果で、複数回の中央値ではない。並列度は `MADOBE_SCAN_CONCURRENCY` で上書きできる（既定はローカル8、ネットワーク2）。

## 3. 初回スキャン

```sh
MADOBE_DATA_ROOT=<一時DB> MadobeBench <1,000枚のフォルダ>
```

```
scan: files=1000 hashed=1000 images=+1000 files=+1000 duplicates=0 skipped=0 errors=0 cancelled=false
  enumerate=40.4ms hashWork=279.2ms write=44.4ms total=102.0ms
```

| 項目 | 値 | 備考 |
| --- | --- | --- |
| 列挙 | 40.4ms | 1,000ファイル |
| ハッシュ＋プロパティ（合計） | 279.2ms | 8並列。各ファイルの処理時間の合計で、壁時計時間ではない |
| DB書き込み | 44.4ms | 1,000画像＋1,000ファイル |
| 全体 | 102.0ms | 合成画像のためI/Oが軽い |

合成画像は数十バイト程度なので、ハッシュとImageIOの負荷は実画像よりかなり小さい。この結果は「パイプラインが線形に動く」ことの確認であり、NASのSDXL PNGに対する性能目標の判定には使わない。

## 4. 同じDBでの再実行（M2-2時点）

```
scan: files=1000 hashed=1000 images=+0 files=+0 duplicates=0 skipped=1000 errors=0 cancelled=false
  enumerate=34.9ms hashWork=264.2ms write=13.1ms total=66.6ms
```

M2-2は既存パスをDB登録時にスキップするだけで、ハッシュは再計算する。M2-3で `path + size + mtime` の高速パスを追加し、変更のないファイルのハッシュを0件にする。

## 5. 未確認

- [ ] NAS上の1,000枚（SDXL PNG）の初回スキャン
- [ ] 21,622枚の列挙と差分スキャン
- [ ] ネットワークボリュームでの並列度2の効果
- [ ] ハッシュ中のファイル変更が実際に起きる状況での再試行
