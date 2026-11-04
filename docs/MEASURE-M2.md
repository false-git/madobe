# M2 性能計測

- 対象：M2-2 初回スキャン、M2-3 差分スキャンと列挙
- 作成日：2026-11-04
- 状態：ローカル合成画像のみ計測。NAS実機はM2-6で追加

## 1. 目的

M2のスキャンパイプライン（列挙 → 差分判定 → SHA-256 → 画像プロパティ → DB登録）が、1,000枚・21,622枚で破綻しないことを確認する。NASの実画像とSDXL PNGのサイズはM2-6で計測する。

## 2. 環境

| 項目 | 値 |
| --- | --- |
| マシン | MacBook Air (Apple M5, 32GB) |
| OS | macOS 27.2 |
| Swift | 6.4.2 |
| DB | GRDB 7.12.0、WAL |
| 画像 | ローカルSSD上の合成PNG（1,000枚は16×16、21,622枚は8×8） |
| 実行 | Releaseビルドの `MadobeBench` |

DBは `MADOBE_DATA_ROOT` で一時ディレクトリに分離した。数値は1回の実行結果で、複数回の中央値ではない。並列度は `MADOBE_SCAN_CONCURRENCY`、列挙方式は `MADOBE_SCAN_WALKER=bulk|enumerator` で上書きできる（既定はローカル8並列・自動）。

## 3. 初回スキャン（M2-2）

```sh
MADOBE_DATA_ROOT=<一時DB> MadobeBench --walker bulk <1,000枚のフォルダ>
```

```
scan: files=1000 hashed=1000 images=+1000 files=+1000 duplicates=0 errors=0 cancelled=false
  enumerate=40.4ms hashWork=279.2ms write=44.4ms total=102.0ms
```

| 項目 | 値 | 備考 |
| --- | --- | --- |
| 列挙 | 40.4ms | 1,000ファイル |
| ハッシュ＋プロパティ（合計） | 279.2ms | 8並列。各ファイルの処理時間の合計で、壁時計時間ではない |
| DB書き込み | 44.4ms | 1,000画像＋1,000ファイル |
| 全体 | 102.0ms | 合成画像のためI/Oが軽い |

合成画像は数十バイト程度なので、ハッシュとImageIOの負荷は実画像よりかなり小さい。この結果は「パイプラインが線形に動く」ことの確認であり、NASのSDXL PNGに対する性能目標の判定には使わない。

## 4. 差分スキャン（M2-3）

### 4.1 1,000枚・変更なし

```
scan: files=1000 hashed=0 unchanged=1000 updated=0 relinked=0 images=+0 files=+0
  enumerate=9.8ms hashWork=0.0ms write=0.0ms total=15.4ms
```

`path + size + mtime` の高速パスが効き、ハッシュもDB書き込みも0件。M2-2時点の66.6ms（全件ハッシュ）から短縮した。

### 4.2 21,622枚・初回

```
scan: files=21622 hashed=21622 unchanged=0 updated=0 relinked=0 images=+21622 files=+21622
  enumerate=110.3ms hashWork=3746.7ms write=1527.8ms total=2499.4ms
```

DB書き込みが全体の約6割を占める。合成画像が小さいため、実画像ではハッシュとImageIOの比率が上がる見込み。

### 4.3 21,622枚・変更なし（列挙方式の比較）

| 列挙方式 | enumerate | write | total |
| --- | --- | --- | --- |
| `getattrlistbulk` | 166.4ms | 0.0ms | 245.8ms |
| `FileManager.enumerator` | 449.9ms | 0.0ms | 472.8ms |

ローカルSSDの合成画像では、`getattrlistbulk` が列挙を約2.7倍速くした。M1の21,622枚で約66秒だった列挙は、DB参照による起動回避と、この高速化＋差分高速パスで置き換える。NASのSMBでは往復の影響が大きいため、M2-6で再計測する。

## 5. 機能確認

自動テスト（33件）で以下を確認した。

- 変更なしファイルはハッシュしない
- mtimeだけ変わったファイルは画像を増やさず更新する
- 内容が変わったファイルは新しい画像になり、旧画像の★・タグは残る
- 同一フォルダ内の移動・リネームで画像IDと評価が維持される
- コピーは1画像＋複数ファイルになる
- 削除でmissing、復帰でmissing解除
- 未到達フォルダではmissingにしない
- 50%以上missingになる走査は安全弁で止まり、強制実行でのみ適用
- 走査を中止した場合、missingを確定しない
- フォルダ間移動は、全フォルダ走査後の `coalesceMoves` で統合できる

## 6. 未確認

- [ ] NAS上の1,000枚（SDXL PNG）の初回スキャン
- [ ] NAS上の21,622枚の列挙・差分スキャン
- [ ] ネットワークボリュームでの並列度2の効果
- [ ] ハッシュ中のファイル変更が実際に起きる状況での再試行
- [ ] 大量missingの安全弁を実NASの切断で確認
