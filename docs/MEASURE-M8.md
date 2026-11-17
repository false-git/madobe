# M8 計測メモ

- 作成：2026-11-17
- 状態：M8-1・M8-2完了時点の暫定記録。M8-3の性能計測（一覧・検索のp95、再解析の通し時間）は未実施で、実施後に本書へ追記する
- 対象：`docs/PLAN-M8.md`

## 1. テスト件数

| 段階 | 件数 | 増分 |
| --- | ---: | --- |
| M7完了 | 243 | — |
| M8-1 | 264 | +21（ComfyUIパーサ、チャンク読み取り、再解析、検索・絞り込み） |
| M8-2 | 279 | +15（missing削除7、Finder表示2、未登録行のmissing確定6） |

- すべて `xcodebuild test` で成功
- M8-1の264件には、実ファイル確認後に追加したFlux形式（`clip_l`／`t5xxl`）と、再解析順（新しい順）のテストを含む

## 2. 実ファイル構造確認（M8-1 §5.7）

2026-11-17に、Krea2で生成された実PNG 1件の `prompt` チャンクを確認した。個人パスは記載しない。

### 2.1 チャンク

- `prompt`（tEXt、1,189バイト）のみ
- `parameters` なし、`workflow` なし
- ノード数：9
- 入力値のリンクは `[ノードID, 出力番号]` の配列

### 2.2 class_type と入力キー

| ノード | class_type | 入力キー |
| --- | --- | --- |
| 1 | `UNETLoader` | `unet_name`, `weight_dtype` |
| 2 | `CLIPLoader` | `clip_name`, `type`, `device`（`type` は `krea2`） |
| 3 | `VAELoader` | `vae_name` |
| 4 | `CLIPTextEncode` | `clip`, `text` |
| 5 | `ConditioningZeroOut` | `conditioning` |
| 6 | `EmptyLatentImage` | `batch_size`, `height`, `width` |
| 7 | `KSampler` | `cfg`, `denoise`, `latent_image`, `model`, `negative`, `positive`, `sampler_name`, `scheduler`, `seed`, `steps` |
| 8 | `VAEDecode` | `samples`, `vae` |
| 9 | `SaveImage` | `filename_prefix`, `images` |

### 2.3 抽出結果

| 項目 | 結果 |
| --- | --- |
| プロンプト | 抽出できた（日本語の1文） |
| Negative | NULL（`ConditioningZeroOut` 経由） |
| モデル | `unet_name` の値 |
| Seed | 1734207933 |
| Steps | 8 |
| CFG | 1.0 |
| サンプラー | `euler_ancestral` |
| LoRA | なし |

### 2.4 確認できたこと・未確認のこと

確認できたこと：

- Krea2の実ファイルは、標準的な `KSampler` ワークフローで、専用のテキストエンコードは `CLIPTextEncode` の `text` だった
- 負プロンプトは `ConditioningZeroOut` でゼロ化されており、`negative_prompt` をNULLにする扱いで正しい
- モデルは `UNETLoader` の `unet_name`、Seed・Steps・CFG・サンプラーは `KSampler` から取れた
- パーサは実ファイルで受け入れ条件1のプロンプト・モデル・Seedを満たした（LoRAはこの画像に無し）

未確認のこと：

- Krea2の他のテンプレート（専用ノードを使う別構成）
- `SamplerCustomAdvanced` の実ファイル例
- 独自ノードで `text` 以外の入力キーを使うワークフロー

## 3. 再解析の動作確認（暫定）

- M8-1の修正後、DBコピー上で該当画像を旧状態（`metadata_state = 2`、`metadata_parser_version = 1`）に戻し、アプリを起動したところ、12秒以内に `metadata_state = 1`、`metadata_parser_version = 2` になり、プロンプト・モデル・Seedが入った
- これはM8-1の「新しい画像から再解析する」変更の確認であり、ライブラリ全体の通し時間はM8-3で測る

### 3.1 未登録行の missing 確定（M8-2フォロー）

- 実DBに、親ディレクトリごと消えた未登録行（`folder_id = NULL`、`is_missing = 0`）が11行（8画像）あった
- 実DBのコピーでこの11行を `is_missing = 0` に戻し、アプリを起動したところ、12秒以内に11行すべてが `is_missing = 1` になった
- 同じ内容を持つ登録フォルダ内の2行は、ファイルが実在するため `is_missing = 0` のまま維持された
- 対象のボリュームルート（`/Volumes/<name>`）が到達可能な場合だけ確定するため、NAS未マウント時は変更しない
- GUIの表示反映はユーザー確認待ち

## 4. M8-3で計測する項目

- 一覧・検索・並びの p50／p95／max（21,622件のDB、ウォームアップ1回＋30回）
- 再解析の通し時間（processed／updated／skipped、経過時間）
- 再解析後のComfy画像の検索・モデル／LoRA／Seed絞り込み
- ビューア送りの回帰（`viewer.navigation`）
- GUIの体感（インスペクタ表示、グリッドのFinder表示、missing削除）はユーザー確認待ち

## 5. 未確認項目

- 実Krea2画像のインスペクタ表示・検索のGUI確認（ユーザー確認待ち）
- M8-2のインスペクタ操作（ゴミ箱ボタン／確認ダイアログ／右クリックメニュー）のGUI確認（ユーザー確認待ち）
- グリッドのFinder表示から到達不能パスを除外したことのGUI確認（ユーザー確認待ち）
- 一覧・検索のp95、再解析の通し時間（M8-3）
