# M8 実装プラン：ComfyUIプロンプト対応と missing 記録の削除

- 対象SPEC：`docs/SPEC.md` v0.1（§2 スコープ、§6.2 補足ルール、§9.1 メインウィンドウ、§10 生成メタデータのパーサ仕様、§12 M8）
- 入力：`spec-m8.md`（2026-11-17 時点の仕様案。CR-9／CR-10）
- 前提：M7完了・mainへマージ済み（`a811c25`）。DBはv6。テスト243件。`M8` ブランチで作業する
- 参考：`docs/PLAN-M4.md`（パーサとFTS）、`docs/PLAN-M7.md`（`last_seen_path`、インスペクタのパス表示）、`docs/MEASURE-M7.md`（回帰の基準値）
- 作成日：2026-11-17
- 状態：M8-1〜M8-3完了。2026-11-17にGUI確認済み（受け入れ #1／#2／#5／#6／#7、再解析中の体感）。`docs/MEASURE-M8.md` に実測と確認結果を記録。mainへのマージは指示待ち

## 1. ゴールと受け入れ

M8は、残っている2つのCR（CR-9 ComfyUIプロンプト対応、CR-10 missing パス記録の削除）を実装する。どちらもDBスキーマは変えず、既存の列と仕組みで足りる。

- CR-9：ComfyUI／Krea2 が PNG に埋め込む `prompt` チャンク（API形式ワークフローJSON）から、プロンプト・Negative・モデル・Seed・LoRA等を抽出する。パーサ版数を上げ、登録済みの画像を再解析する。インスペクタ表示・プロンプト検索・モデル／LoRA／Seed 絞り込みの対象に含める
- CR-10：インスペクタのパス一覧で、`is_missing` のパスにだけ記録削除の操作を出す。最後の1行を削除するときは、そのパスを `images.last_seen_path` に記録してから行を消す

M8の受け入れ（SPEC §12 M8）：

1. Krea2で生成した画像のプロンプト・モデル・Seed・LoRAがインスペクタに表示される
2. ComfyUI画像がプロンプト検索にヒットし、モデル／LoRA絞り込みに出る
3. 登録済みのComfyUI画像が、再解析で遡って埋まる
4. Forge画像の従来の抽出が壊れていない
5. インスペクタでmissingのパスだけ記録を削除でき、確認ダイアログにパス全文が出る
6. 最後のパスを消した画像が、「最後に確認されたパス」付きで実体なしとして残る
7. 実在パスの表示・Finderに表示・パージなど、既存挙動を壊さない
8. DBスキーマ変更なし。一覧・検索の回帰数値が目標内（p95 150ms）

非機能の受け入れ：

- DBスキーマ・マイグレーション・既存データを変更しない（v6のまま）
- 再解析はバックグラウンドで行い、起動・閲覧・走査を妨げない。到達できないファイルは読みに行かない
- 既存243件のテストを維持し、M8分のテストを追加する
- 一覧・検索・ビューア送りを悪化させない
- 新しい依存ライブラリを追加しない（GRDB 7.12.0のみ）

## 2. このプランで決めたこと

| 項目 | 決定 | 根拠 |
| --- | --- | --- |
| 対象チャンク | `parameters` と `prompt` の両方を読む。`workflow` は読まない | spec-m8 §2.2、§7。`prompt` でプロンプト・モデル・Seed・LoRAが揃う |
| 両方ある場合 | `parameters` を優先する。`raw_parameters` も `parameters` の原文にする | spec-m8 §2.2。Forge経由の二重埋め込み対策 |
| チャンクの読み取り | PNGのテキストチャンクをIENDまで走査し、`parameters` と `prompt` を両方集める。同じキーが複数あれば最初のものを使う | 現在は最初の `parameters` を見つけた時点で返すため、両方の取得に広げる |
| 空文字 | `parameters` が空文字なら無いものとして扱い、`prompt` にフォールバックする | 既存の「空ならチャンクなし」と同じ扱い |
| 抽出の入口 | 走査とバックフィルで共通の `MetadataExtractor` を通す | 現在は `ScanCoordinator` と `MetadataBackfillEngine` に同じ分岐が重複しており、片方だけ直す事故を防ぐ |
| パーサ版数 | `MetadataParserVersion.current` を1から2へ上げる | spec-m8 §2.3。SPEC §6.2の運用どおり |
| 再解析の対象 | `metadata_state = 0` の行に加え、`metadata_parser_version < 2` の行を候補にする。状態を一括で0へ戻すことはしない | 到達できないNAS画像の表示中メタデータを、再解析完了まで「解析中」に落とさないため。SPEC §6.2に合わせる |
| 再解析の失敗 | 旧版行の再解析で読み取りに失敗したら、その画像はDB更新をスキップする。既存の解析済み値を消さず、`metadata_parser_version` も上げないため、次回以降も候補に残る | 一時的な読み取り失敗で値と再試行機会を失わないため。新規の未処理行の失敗は従来どおり `.failed` |
| 再解析の順序 | 到達可能な登録フォルダの実在行だけを対象に、画像IDの新しい順で処理する。スキャン中は既存のコーディネータが一時停止する | 直近に追加した画像を先に埋め、利用中の画像が表示されるまでの待ちを短くする。既存のバッチ・一時停止の流れは変えない |
| サンプラの特定 | 出力ノード（`SaveImage`／`PreviewImage`）から入力リンクを遡り、最も近い実行系サンプラを優先する。到達できなければ、`positive` と seed 系入力を持つノードをノードID昇順で選ぶ | 高解像度化などでサンプラが複数あるとき、最終出力に使われたものを選ぶ |
| サンプラの種類 | `KSampler`、`KSamplerAdvanced`、`SamplerCustom`、`SamplerCustomAdvanced` を扱う。`SamplerCustomAdvanced` は `guider` から positive／negative／model／cfg を取る | spec-m8 §2.2の「SamplerCustom系」 |
| プロンプトの辿り方 | 入力キーの許可リスト（`positive`／`negative`／`conditioning`／`conditioning_1`／`conditioning_2`／`conditioning_from`／`conditioning_to`）だけを辿る。positive の探索中は `negative` を辿らない（逆も同じ） | ControlNetやConditioningCombineを素通りしつつ、正負の混入を防ぐ |
| テキストの取得 | 到達したノードの文字列入力（`text`／`text_g`／`text_l`／`prompt`／`string`）を採用する。リンクなら辿る。重複を除き、出現順に改行で連結する | Krea2の専用エンコーダやSDXLの2エンコーダに対応する。class_typeの決め打ちをしない |
| ゼロ化されたNegative | `ConditioningZeroOut` など、名前に `ZeroOut` を含むノードに到達したら、その枝からはテキストを採らない | 負プロンプト無しを正常形として扱う（spec-m8 §2.2） |
| モデル | サンプラ（またはguider）の `model` 入力からリンクを辿り、最初に見つかった `unet_name`／`ckpt_name` を `model` とする | `UNETLoader` と `CheckpointLoaderSimple` の両対応。モデル加工ノードを素通りする |
| LoRA | モデル経路上の `LoraLoader`／`LoraLoaderModelOnly` をすべて拾い、`lora_name` と `strength_model` を格納する。同名は最初の1件だけ | 既存の `loras` JSON形式と重複排除に合わせる |
| Seed | サンプラの `seed`／`noise_seed`。リンクなら数値入力（`seed`／`noise_seed`／`value`）へ1段辿る。Int64に収まらない値はNULL（切り詰めない） | `KSamplerAdvanced`・`RandomNoise` と、seedを別ノードで決めるワークフローに対応する |
| Steps／CFG／Sampler | サンプラに無ければ `sigmas`（steps）、`guider`（cfg）、`sampler`（`sampler_name`）のリンク先から取る。取れたものだけ格納する | `SamplerCustomAdvanced` のように値が別ノードにある構成に対応する |
| パース失敗 | 例外にせず、`raw_parameters` にJSON原文だけを残す。他はNULL | spec-m8 §2.2。`metadata_state` は `.parsed`（チャンクあり） |
| Comfyのstate | `prompt` があり解釈できなくても `.parsed`。`prompt` も `parameters` も無ければ `.none`（2） | SPEC §6.2の「メタデータチャンクなし」の読み替え |
| 検索・絞り込み | 既存のFTSトリガーと `model`／`seed`／`loras` の検索をそのまま使う。UIは追加しない | 列が共通。spec-m8 §2.4 |
| 削除操作の置き場所 | missing のパス行にだけ、行末のゴミ箱ボタンと右クリックメニューの「記録を削除…」を出す | インスペクタは行の操作が少なく、右クリックだけでは気づきにくいため。実在行には出さない |
| 確認 | `confirmationDialog` を出し、対象パスの全文と「取り消せません」「ファイル自体は削除されません」を表示する | 既存のフォルダ登録解除と同じ作法 |
| 削除範囲 | `image_files` の1行だけ。`images`・タグ・コレクション・FTS・サムネイルキャッシュには触らない | spec-m8 §3.2。実ファイルにも触らない |
| 最後の1行 | 同じトランザクション内で、削除前に `images.last_seen_path` へ対象パスを書き、その後にファイル行を削除する | spec-m8 §3.2、SPEC §6.2 |
| 実在行の削除 | DB層でも拒否する（UIを迂回しても消えない） | 誤操作と将来の呼び出し事故を防ぐ |
| 代表パスの再選定 | 追加の処理を書かない。既存の `fetchItems` が残った行から代表を選び直す | 代表パスは列に保存されておらず、都度SQLで選んでいる |
| 周辺表示 | 削除後に一覧・サイドバー件数・インスペクタを再読み込みする。フォルダ件数は実在行だけを数えるため変わらないことをテストで固定する | spec-m8 §3.2 |
| 注記文言 | 「最後に確認されたパス」の「現在このパスには別の内容があります」は既存のまま変えない | M8の範囲外。手動削除でも出る場合があることは§12に記載し、必要なら別途提案する |
| Finderに表示 | 実在行・missing行とも、メニュー組み立て時に親ディレクトリの実在を確認し、到達できないパスは選択肢から除く。有効な項目が無ければ無効化する | グリッドで、親ディレクトリごと消えた古い実在行がFinderの選択肢に残っていたため（M8-2のフォロー） |
| 未登録行のmissing確定 | 起動時バックグラウンドで `folder_id IS NULL AND is_missing = 0` の行を確認し、ボリュームルートが到達可能でファイル／親ディレクトリの不在を確認できた行だけ `is_missing = 1` にする | 登録解除や登録外フォルダの削除で残った行が実在扱いのままになり、インスペクタとFinderに現れていたため（M8-2のフォロー） |
| テスト | Swift Testing。既存243件を維持し、Comfyの解釈・再解析・検索・削除を追加する | 既存構成に合わせる |
| 計測 | 既存の `--filters`／`--search`／`--sorts` に加え、既存の `MadobeBench --metadata` で再解析時間を測る | 実装と同じ `MetadataBackfillEngine` を通す |
| ドキュメント | `docs/MEASURE-M8.md` を追加し、実測値と未確認項目を記録する | AGENTS.md §3 |

### 2.1 spec-m8との差分・読み替え

- 再解析は「版数が古い行を0へ戻す」のではなく、「版数が古い行をバックフィルの候補に含める」方式にする。状態を一括で0にすると、NAS未接続の間だけ表示中のメタデータが「解析中」に落ちるため。処理後の `metadata_parser_version` は2になり、同じ行は次回以降の候補から外れる
- ComfyUIの `raw_parameters` は、`parameters` と `prompt` の両方がある場合 `parameters` の原文にする。`prompt` のJSONは破棄する（再解析には元ファイルを読む）
- SeedがInt64の範囲を超える場合はNULLにする。SQLiteのINTEGERは符号付き64bitで、既存のSeed検索・表示の型を変えないため
- プロンプトが複数のテキストエンコーダから取れた場合は改行で連結する。検索はトークン単位なので連結方法に依存しない
- spec-m8の「負プロンプトが無い、またはゼロ化」は、`ConditioningZeroOut` 系のノードで枝を止めることで表現する。負プロンプトの文字列が空の場合もNULLにする
- 削除操作は右クリックメニューだけでなく行末ボタンも置く。spec-m8は置き場所をPLANで決めるとしている
- 「最後に確認されたパス」の注記は既存文言のまま。上書き以外の理由で孤児になった場合に文意が合わないことがあるため、§12に提案として残す

## 3. やらないこと（M8の非目標）

- ComfyUIの `workflow` チャンク（UI形式JSON）の解析、ワークフローJSONの編集・画像への書き戻し
- 動画（MP4）の生成メタデータ抽出
- missing 行の自動掃除（実在行がある画像の missing 行を自動で消さない）
- 実在行の削除、画像そのものの削除（後者は§9.6のパージ）
- `last_seen_path` をFinderに表示・パージ対象・代表選択に使うこと
- パス履歴テーブルの追加、複数パスの一括削除UI
- 検索UI・絞り込みUIの変更、モデル名の正規化・表記統一
- DBスキーマの変更、マイグレーションの追加
- 新しい依存ライブラリの追加
- 一覧・検索・ビューア送り・スライドショーのアルゴリズム変更

## 4. M7からの移行方針と既存挙動への影響

### 4.1 データ

| 種別 | 移行 |
| --- | --- |
| DBスキーマ（v6） | 変更なし。マイグレーションを追加しない |
| `images` の生成メタデータ列 | 列を追加しない。`prompt`／`model`／`seed`／`loras` 等の既存列にComfyの値を入れる |
| `images.metadata_parser_version` | 既存行は1のまま。バックフィルが処理した行から2になる |
| `image_files` | 列を追加しない。CR-10は行の削除だけ |
| `images_fts` | スキーマ・トリガーを変えない。`images` の更新で自動同期される |
| サムネイル・表示キャッシュ | 変更なし |
| UserDefaults | 変更なし |

### 4.2 既存挙動の変更点

- ComfyUI画像のインスペクタに、プロンプト・Negative・モデル・Seed・Steps・CFG・サンプラー・LoRAが表示される
- ComfyUI画像がプロンプト検索・モデル絞り込み・LoRA絞り込み・Seed絞り込みに出る
- 起動後のバックグラウンドで、旧パーサ版の画像が再解析される。処理中はサイドバーに既存の進捗表示が出る
- インスペクタのmissingパス行に、記録削除のボタンとメニューが増える
- missing行を削除すると、その行がパス一覧から消える。最後の1行なら画像が「実体なし」になり、「最後に確認されたパス」が表示される
- Forge画像の抽出結果、実在パスの表示、Finderに表示、パージ、スキャン、FTSの挙動は変えない

### 4.3 パーサ版数と再解析の流れ

1. 起動時、`LibraryStore.start()` が `MetadataBackfillCoordinator` を開始する（既存どおり）
2. コーディネータの候補取得SQLを `metadata_state = 0 OR metadata_parser_version < 2` に広げる
3. 候補は到達可能な登録フォルダの実在行に限る（既存の `reachableFolderIDs`）
4. 1画像につき1回PNGを読み、`parameters` → `prompt` の順で解釈する
5. 更新時に `metadata_parser_version = 2` を書く。動画・非PNGも `.none` と版数2で確定する
6. 到達できない画像は候補に現れないため、状態も表示も変えない

## 5. M8-1：CR-9 ComfyUIプロンプト対応

### 5.1 テキストチャンクの読み取り

`Metadata/PNGTextChunkReader.swift` を変更する。

- `PNGTextChunks`（`parameters: String?`、`prompt: String?`）を追加する
- `read(at:) throws -> PNGTextChunks` を追加し、tEXt／iTXt／zTXtをIENDまで走査して両キーを集める
- キーの比較は小文字化して行う（既存の `parameters` 判定と同じ）
- 同じキーが複数ある場合は最初の非空の値を使う
- `parameters` と `prompt` の両方が揃ったら、残りのテキストチャンクを読まずに打ち切ってよい（IENDまでの走査を省略する最適化）
- IDAT等は既存どおりシークで飛ばす。テキストチャンクの上限16MBは変えない
- 既存の `parametersText(at:)` は削除し、呼び出し側を `read(at:)` に置き換える（テストも含む）

### 5.2 抽出の入口

`Metadata/MetadataExtractor.swift` を追加する。

```swift
enum MetadataExtractor {
    static func extract(from chunks: PNGTextChunks) -> (metadata: ParsedMetadata?, state: MetadataState)
}
```

- `parameters` が非空：`A1111ParametersParser.parse` を使い、`.parsed`
- `parameters` が空で `prompt` が非空：`ComfyWorkflowParser.parse` を使い、`.parsed`
- どちらも空：`(nil, .none)`
- 例外は投げない。ComfyのJSONが壊れていても `rawParameters` だけの `ParsedMetadata` を返す

`ScanCoordinator.readMetadata` と `MetadataBackfillEngine.makeUpdates` は、PNGの読み取り後にこの入口を呼ぶようにする。非PNG・動画は既存どおり `(nil, .none)`。

### 5.3 ComfyUIグラフの解釈

`Metadata/ComfyWorkflowParser.swift` を追加する。純粋な値変換とし、DB・UIに依存させない。

#### 5.3.1 ノードとリンク

- `JSONSerialization` でルートオブジェクトを読む。キー（ノードID）は数値文字列を `Int` に変換できたものだけ使う
- 各ノードは `class_type: String` と `inputs: [String: Any]` を持つ。欠けているノードは無視する
- 入力値が配列で、要素が2つ、1番目がノードID（文字列または数値）、2番目が出力番号（数値）ならリンクとして扱う
- それ以外の配列・オブジェクトはリンクではない
- 数値は `NSNumber` のBool判定（`CFGetTypeID`）でBoolを除外し、整数・小数・文字列をそれぞれ読む
- ノードIDは文字列として保持し、リンク解決時は `Int` に変換して引く。存在しないリンク先は無視する
- 循環と過深を防ぐため、探索ごとに訪問済み集合と深さ上限（64）を持つ

#### 5.3.2 サンプラの特定

1. `class_type` が `SaveImage`／`PreviewImage`／`SaveImageWebsocket` のノードを出力ノードとする
2. 出力ノードの入力リンクを幅優先で遡り、`class_type` がサンプラ系、または `positive`／`negative` 入力を持つノードのうち、出力ノードに最も近いものを主サンプラにする
3. 複数が同じ距離ならノードIDの小さい方を使う
4. 出力ノードが無い、または遡れない場合は、次のいずれかを満たすノードをノードID昇順で探す
   - `class_type` が `KSampler`／`KSamplerAdvanced`／`SamplerCustom`／`SamplerCustomAdvanced`
   - `positive` 入力を持つ
   - `guider` 入力と `noise`／`sigmas` 入力を持つ
5. 見つからなければ、プロンプト・モデル・Seedは空のまま `raw_parameters` だけ残す

サンプラ種別ごとの入力解決：

| 種別 | positive／negative | model | seed | steps／cfg／sampler |
| --- | --- | --- | --- | --- |
| `KSampler` | 直接の `positive`／`negative` | `model` | `seed` | `steps`／`cfg`／`sampler_name` |
| `KSamplerAdvanced` | 直接 | `model` | `noise_seed` | `steps`／`cfg`／`sampler_name` |
| `SamplerCustom` | 直接（無ければ `guider`） | `model`（無ければguider） | `noise_seed`／`noise` リンク | `steps`／`cfg`／`sampler_name` |
| `SamplerCustomAdvanced` | `guider` の `positive`／`negative`／`conditioning` | `guider` の `model` | `noise` リンク先の `noise_seed` | `sigmas` リンク先の `steps`、`guider` の `cfg`、`sampler` リンク先の `sampler_name` |

- `CFGGuider` は `positive`／`negative`／`model`／`cfg` を持つ
- `BasicGuider` は `conditioning`／`model` を持つ。`conditioning` をpositive、negativeはNULLとする
- `RandomNoise` は `noise_seed` を持つ
- `KSamplerSelect` は `sampler_name`、`BasicScheduler` は `steps` を持つ
- 上記に当てはまらない独自ノードでも、同じ名前の入力があれば同じ規則で読む

#### 5.3.3 プロンプトとNegative

`collectText(start:role:)` を実装する。

- 許可する条件付けキー：`positive`、`negative`、`conditioning`、`conditioning_1`、`conditioning_2`、`conditioning_from`、`conditioning_to`
- 許可する文字列キー：`text`、`text_g`、`text_l`、`prompt`、`string`
- positiveの探索では、途中ノードの `negative` キーを辿らない。negativeの探索では `positive` を辿らない
- 文字列キーの値が文字列なら採用する。リンクならリンク先へ進む
- 条件付けキーの値がリンクならリンク先へ進む
- `class_type` に `ZeroOut` を含むノードに到達したら、その枝は空として打ち切る
- 採用した文字列は、前後の空白を落とし、NFC正規化したうえで重複を除く
- 出現順に改行（`\n`）で連結し、空ならNULL
- 1つのエンコーダに `text_g` と `text_l` の両方がある場合は両方を候補にする（同一文字列は重複除去で1つ）
- `clip`、`vae`、`model` などのキーは辿らない

#### 5.3.4 モデルとLoRA

`collectModel(startLink:)` を実装する。

- 入力キーが `model` または `model` で始まるリンクを辿る（`model1`／`model2` を含む）。文字列の `model_name` は辿らない
- 訪問済みで循環を止める
- 各ノードで：
  - `unet_name` または `ckpt_name` の文字列があれば、モデル名の候補にする（最初に見つかったもの）
  - `class_type` が `LoraLoader`／`LoraLoaderModelOnly`、または `lora_name` 入力を持つノードなら、`lora_name` と `strength_model` をLoRAとして記録する
  - `strength_model` が無い場合は `weight` をnilにする
- LoRAはサンプラに近い順に並べる。同名（大文字小文字・濁点を無視）は最初の1件だけ残す
- モデル名が取れない場合はNULL

#### 5.3.5 Seedとパラメータ

- `seedValue(node:)` は次の順で探す：`seed` → `noise_seed` → `value`
- 値が数値ならInt64へ変換する。文字列ならInt64として読む。小数は切り捨てない（Int64に変換できない値はnil）
- 値がリンクなら、リンク先の同じキーを1段だけ辿る（深さ2まで）
- Int64の範囲外はnil
- `steps` は正の整数だけ採用する（既存のA1111パーサと同じ）
- `cfg` はDouble、`sampler_name` は文字列をそのまま採用する
- 取得できた項目だけ `ParsedMetadata` に入れる

#### 5.3.6 失敗時・優先順位

- JSONとして読めない、ルートが辞書でない、ノードが1つも無い場合は、`ParsedMetadata(rawParameters: json)` を返す
- グラフは読めても必要な値が無い場合は、取れた項目だけの `ParsedMetadata` を返す（rawは保持）
- `parameters` と `prompt` の両方がある場合、`MetadataExtractor` が `parameters` を選ぶ。Comfyパーサは呼ばない

### 5.4 再解析

- `MetadataParserVersion.current` を2にする
- `Database/MetadataQueries.swift`：
  - `fetchMetadataCandidates` の条件を `(i.metadata_state = 0 OR i.metadata_parser_version < ?)` に変える。引数に `MetadataParserVersion.current` を足す
  - `fetchPendingMetadataCount` も同じ条件にする（進捗の分母）
  - `updateMetadata` は既存どおり `metadata_parser_version = current` を書く
- `MetadataBackfillCoordinator` のループ構造は変えない。候補が増えるだけ
- `MetadataBackfillEngine.makeUpdates`：
  - 非PNGだけの画像は `.none`
  - 実在するPNGを1つ読む。`read(at:)` で両チャンクを取得し、`MetadataExtractor` で解釈する
  - 読み取り例外は従来どおり `.failed`（ファイルが存在する場合）。存在しない場合はpendingのまま
  - ただし旧版行（`metadata_parser_version < 2`）の再解析で読めなかった場合は、更新自体を作らない。既存値・状態・版数を保持し、次回のバックフィルで再試行する
  - `MetadataCandidate` に `parserVersion` を持たせ、旧版行かどうかを判定できるようにする
- 走査時の新規画像は `ScanCoordinator.readMetadata` が同じ入口を通るため、最初からComfyの値が入る
- スキャン中の一時停止・再開、バッチ25件、カーソル進行は既存のまま

### 5.5 表示・検索・絞り込み

- インスペクタは `MetadataInspectorSection` をそのまま使う。列が共通のためUI変更は不要
- `raw_parameters` は既存の「raw parameters」開閉にJSON原文が出る
- FTSは `images` 更新トリガーで同期される。追加のSQLは不要
- モデル絞り込みは `i.model = ?` の完全一致、LoRAは `loras` のJSON検索、Seedは `i.seed = ?`。Comfyの値が同じ列に入るため変更なし
- モデル一覧（`fetchModels`）にComfyの `unet_name`／`ckpt_name` が加わる。上限500件は既存のまま

### 5.6 フィクスチャとテスト

テスト用PNGは `PNGChunkFixtures` で合成する。実画像は使わない。JSONはSwiftの辞書から `JSONSerialization` で組み立て、文字列リテラルのエスケープミスを避ける。

`Tests/MetadataParserTests.swift` に追加：

1. 標準Comfy：`CheckpointLoaderSimple`＋`CLIPTextEncode`×2＋`LoraLoader`＋`KSampler`＋`VAEDecode`＋`SaveImage`
   - prompt、negative、model、seed、steps、cfg、sampler、LoRA名とweight
2. Krea2系：`UNETLoader`＋専用名のテキストエンコーダ＋`ConditioningZeroOut` のnegative
   - modelが `unet_name`、negativeがnil
3. 壊れたJSON：クラッシュせずrawのみ、stateは `.parsed`
4. `parameters` と `prompt` の両方：`parameters` のプロンプト・モデルが採用され、rawが `parameters` の原文
5. `workflow` チャンクだけ：`MetadataExtractor` が `.none`
6. 条件付けの加工：`ControlNetApplyAdvanced` と `ConditioningCombine` を挟んでもプロンプトが取れる
7. 同じテキストの2エンコーダ：重複除去されて1つになる
8. `SamplerCustomAdvanced`：`CFGGuider` からpositive／negative／model／cfg、`RandomNoise` からseed、`KSamplerSelect` からsampler、`BasicScheduler` からsteps
9. seedが別ノードのリンク：リンク先の `seed` を読む
10. モデル経路にLoRAが2つ：順序とweight
11. Int64範囲外のseed：nil（クラッシュしない）
12. 存在しないリンク・循環リンク：打ち切って他の値は読む

`Tests/MetadataParserTests.swift` のチャンク読み取りテストを更新：

- `parameters` と `prompt` が両方あるPNGで両方返る
- チャンクの順序が逆でも両方返る
- 同じキーが複数あれば最初の値
- 既存の tEXt／zTXt／iTXt（非圧縮・圧縮）のテストが通る

`Tests/MetadataStorageTests.swift` に追加：

- 旧版（version 1）の行がバックフィル候補に入り、実ファイルからComfyの値が埋まり、version 2になる
- 旧版（version 1）の解析済み行で読み取りに失敗しても、既存のprompt・model等が消えず、version 1のまま候補に残る
- 読み取り失敗が解消された次の実行で、同じ行が再解析されてversion 2になる
- 到達できないフォルダの旧版行は候補に入らず、状態・メタデータが変わらない
- version 2の行は候補に入らない
- 動画・非PNGの旧版行が `.none` とversion 2で確定する
- 進捗の分母（`fetchPendingMetadataCount`）が旧版行を含む

`Tests/SearchTests.swift` に追加：

- ComfyのpromptでFTS検索がヒットする
- Comfyのmodel（`unet_name`）で絞り込める
- ComfyのLoRA名で絞り込める
- Comfyのseedで絞り込める
- Forge画像の既存検索が変わらない（回帰）

### 5.7 実ファイルでの構造確認

- M8-1の着手時、最初に手元の実ComfyUI／Krea2 PNGの `prompt` チャンクを読み、実際の `class_type` と入力キーを確認する
- 確認は一時的なスクリプトで行い、リポジトリに実パス・共有名を書かない。記録する場合はclass_type名と入力キーだけにする
- 想定と違う構造があった場合は、許可リストとサンプラ解決を広げ、テストを追加してからコミットする。SPECの変更が必要な場合は、実装せずに報告する
- 2026-11-17：実Krea2 PNG 1件で確認済み。`UNETLoader`／`CLIPLoader`／`VAELoader`／`CLIPTextEncode`／`ConditioningZeroOut`／`EmptyLatentImage`／`KSampler`／`VAEDecode`／`SaveImage` の9ノード構成で、`prompt` チャンクのみ（`parameters`・`workflow` なし）。抽出結果と入力キーは `docs/MEASURE-M8.md` に記録した

## 6. M8-2：CR-10 missing パス記録の削除

### 6.1 操作の置き場所と確認

`Views/InspectorView.swift` を変更する。

- パス一覧の `entry.isMissing == true` の行にだけ、行末のゴミ箱ボタン（borderless、`.help("このパスの記録を削除…")`）を置く
- 同じ行のコンテキストメニューにも「記録を削除…」を置く
- 実在行（`isMissing == false`）にはボタンもメニューも出さない
- ボタン／メニューから `@State var pathPendingDeletion: ImageFilePath?` をセットする
- `confirmationDialog` のタイトルは「パスの記録を削除しますか？」、本文は次の3点
  - 対象パスの全文（省略しない）
  - 「この操作は取り消せません。」
  - 「画像ファイル自体は削除されません。」
- 実行ボタンは `role: .destructive` の「記録を削除」、キャンセルも置く
- 実行後はダイアログを閉じ、`LibraryStore` の削除メソッドを呼ぶ
- `resolvedPaths` のフォールバック（代表パスだけが残る実体なし画像）も同じ操作の対象にする。この場合も `image_files` 行は存在する

### 6.2 DBの削除処理

`Database/FileRecordDeletion.swift` を追加する。

```swift
struct MissingFileDeletionResult: Sendable, Equatable {
    let deleted: Bool
    let remainingFileCount: Int
    let lastSeenPath: String?
}

extension LibraryDatabase {
    func deleteMissingFileRecord(imageID: Int64, path: String) async throws
        -> MissingFileDeletionResult
}
```

処理は1トランザクションで行う。

1. `path` を `PathNormalizer.path` で正規化する
2. `SELECT id, image_id, is_missing FROM image_files WHERE path = ?` で行を引く
3. 行が無い、`image_id` が一致しない、`is_missing = 0` のいずれかなら `deleted = false` を返す（変更しない）
4. その画像のファイル行数を数える
5. 残りが1行（削除対象が最後）なら、`UPDATE images SET last_seen_path = ? WHERE id = ?` を実行する
6. `DELETE FROM image_files WHERE id = ?` を実行する
7. 結果を返す。最後の行を消した場合は `remainingFileCount = 0`、`lastSeenPath = 削除したパス`。それ以外は `remainingFileCount = 件数 - 1`、`lastSeenPath = nil`

- `images` 行は削除しない
- `images_fts`・タグ・コレクション・サムネイルキャッシュ・`last_seen_path` 以外の画像列に触らない
- `last_seen_path` に書く値は、DBに入っているパス文字列（正規化済み）を使う
- パスは `image_files.path` がUNIQUEなので、まずパスで1行に特定できる。`imageID` の一致確認は呼び出し元の取り違え対策

### 6.3 状態更新とキャッシュ

`Library/LibraryService.swift` に薄いラッパーを追加し、`Library/LibraryStore.swift` に次を追加する。

```swift
func deleteMissingFileRecord(imageID: Int64, path: String) async -> Bool
```

- 成功したら `filePathsByImageID[imageID]` とアクセス順から該当IDを消す
- `reloadItems()` と `refreshCounts()` を実行する
- `reloadItems` が `dataRevision` を進めるため、インスペクタの `.task(id:)` がパス一覧とメタデータを読み直す
- 失敗時は既存の `errorMessage` に出す
- 削除後も選択は維持する（画像行は残るため）
- 最後の1行を消した場合、`selectedItem` の `isMissing` と `lastSeenPath` が再読み込みで更新される

### 6.4 エッジケース

- 他の実在行がある：その行が代表として残る。`sourcePath`、Finder表示、ビューアは変わらない
- 他にmissing行だけが残る：画像は実体なしのまま。代表パスは残ったmissing行の先頭になる
- 最後の1行：画像はファイル行0件。`last_seen_path` が入り、インスペクタは「最後に確認されたパス」を表示する
- 削除対象のパスが別画像の行：`imageID` 不一致で拒否する
- 実在行を指定：拒否する
- 削除後に再スキャン：実ファイルが無ければ行は復活しない。実ファイルがあれば走査で新しい行として登録される（既存の走査どおり）
- フォルダ件数・コレクション件数：実在行だけを数えるため、missing行の削除では変わらない
- パージ：ファイル行0件の画像は従来どおりパージ対象。`last_seen_path` はパージで画像ごと消える

### 6.5 テスト

`Tests/MissingFileDeletionTests.swift` を追加する。

1. 実在行＋missing行の画像でmissing行を削除：行だけ消え、実在行・代表パス・`last_seen_path = NULL` が維持される
2. 最後の1行を削除：画像行は残り、`last_seen_path` に正規化済みパスが入り、ファイル行は0件
3. missing行が複数あり1つだけ削除：残りのmissing行が残り、`last_seen_path` はNULLのまま
4. 実在行の削除要求：`deleted = false` で何も変わらない
5. 別画像のパスを指定：拒否される
6. 存在しないパス：拒否される
7. 削除後も評価・タグ・コレクション所属・生成メタデータが残る
8. フォルダ絞り込みの件数とコレクション件数が削除前後で変わらない（missing行のみの削除）
9. 最後の1行削除後、`LibraryFilter.missing` にその画像が含まれる
10. `InspectorView.resolvedPaths` のフォールバック表示が削除後も壊れない（既存テストの範囲で確認）

GUIの確認（ユーザー確認待ち）：

- missing行にだけボタン／メニューが出る
- 確認ダイアログにパス全文と注意書きが出る
- 削除後に一覧・インスペクタ・件数が矛盾しない
- 実在行・Finderに表示・パージが従来どおり

### 6.6 未登録行の missing 確定（フォロー）

背景：`folder_id` が NULL の行は走査対象外のため、登録解除や登録外フォルダの削除で実体が消えても `is_missing = 0` のまま残る。インスペクタで「実体なし」にならず、Finderの選択肢にも出ていた。

成果物：

- `Library/PathReachability.swift`：登録フォルダ・未登録パス共通の到達性判定（`MissingPurgePlanner` と共用）
- `Database/UnregisteredMissingQueries.swift`：`folder_id IS NULL AND is_missing = 0` の候補取得と、確認済み行の missing 化
- `Library/UnregisteredMissingEngine.swift`：バッチ単位の確認。ファイルが存在すれば変更せず、親ディレクトリまたはボリュームルートの不在を確認できた行だけ missing にする。ルート到達不可は変更しない
- `LibraryStore.start()`：起動時にバックグラウンドで実行し、更新があった場合だけ一覧・件数を再読み込みする
- `Tests/UnregisteredMissingTests.swift`：親なし、ファイルあり、親ありファイルなし、未マウント、登録行除外、複数パスの一部だけ missing

非目標：

- 登録フォルダの走査・missing判定の変更
- 未登録行の自動削除（パージは従来どおり画像単位・明示操作）

## 7. M8-3：仕上げと受け入れ計測

### 7.1 計測項目

| 項目 | 方法 | 記録 |
| --- | --- | --- |
| 一覧・検索・並びの回帰 | `MadobeBench --filters`／`--search`／`--sorts`、ウォームアップ1回＋30回、p95 | p50／p95／max |
| 再解析の所要時間 | 既存の `MadobeBench --metadata`（`MetadataBackfillEngine` を実行）を使い、21,622件の合成PNGと実ライブラリのコピーで実行 | 経過時間、processed、updated、skipped |
| 再解析後の検索 | Comfy画像を含む検索・モデル／LoRA／Seed絞り込みのヒットと時間 | 件数とp95 |
| ビューア送り | 既存の `viewer.navigation` を再確認（変更の影響がないこと） | p50／p95 |
| メモリ・UI | 再解析中のスクロール・ビューア・スキャンが止まらないこと | 体感（ユーザー確認待ち） |

### 7.2 手順

1. テスト用データルートとキャッシュルートを分ける
2. M7と同じ21,622枚のDBを使い、M8-1適用前の状態（version 1）をコピーして残す
3. 既存の `MadobeBench --metadata` で再解析を通し、件数と所要時間を測る。到達できないフォルダは対象外として理由を記録する
4. `MadobeBench --filters`／`--search`／`--sorts` を実行し、p95が150ms以内であることを確認する
5. Comfy画像を検索・モデル／LoRA／Seedで絞り込み、ヒットすることを確認する
6. GUIでForge画像とComfy画像のインスペクタを並べて確認する（ユーザー確認待ち）
7. GUIでmissing行の削除、最後の1行の削除、実在行に操作が出ないことを確認する（ユーザー確認待ち）
8. 結果を `docs/MEASURE-M8.md` に記録する。未確認は「未確認」と書く

### 7.3 `docs/MEASURE-M8.md`

- 計測日、DBの件数・版（v6）、テスト件数
- 一覧・検索・並びの p50／p95／max
- 再解析の processed／updated／skipped と経過時間
- Comfy検索・絞り込みの結果
- 未確認項目（GUIの体感、Krea2実画像の表示など）
- 個人パス・共有名・ホスト名は書かない。規模と種別だけにする（AGENTS.md §3）

## 8. モジュール構成

| ファイル | 変更 |
| --- | --- |
| `Metadata/PNGTextChunkReader.swift` | 変更。`parameters` と `prompt` を両方返す `read(at:)` |
| `Metadata/ComfyWorkflowParser.swift` | 新規。グラフ解決、プロンプト／モデル／LoRA／Seedの抽出 |
| `Metadata/MetadataExtractor.swift` | 新規。チャンクから `ParsedMetadata` と `MetadataState` を決める共通入口 |
| `Metadata/ParsedMetadata.swift` | `MetadataParserVersion.current = 2`。stateのコメント更新 |
| `Metadata/MetadataBackfillEngine.swift` | 抽出の入口を共通化。読み取り処理を差し替え |
| `Scanner/ScanCoordinator.swift` | `readMetadata` を共通入口に差し替え |
| `Database/MetadataQueries.swift` | バックフィル候補と進捗の条件に旧パーサ版を含める |
| `Database/FileRecordDeletion.swift` | 新規。missingファイル行の削除と `last_seen_path` の更新 |
| `Library/LibraryService.swift` | 削除クエリのラッパー |
| `Library/LibraryStore.swift` | 削除メソッド、パスキャッシュの無効化、一覧・件数の再読み込み |
| `Views/InspectorView.swift` | missing行の削除ボタン／メニュー、確認ダイアログ |
| `Tests/MetadataParserTests.swift` | Comfyの解釈・チャンク読み取りの追加 |
| `Tests/MetadataStorageTests.swift` | 再解析・パーサ版数の追加 |
| `Tests/SearchTests.swift` | Comfyの検索・絞り込みの追加 |
| `Library/FinderRevealPlan.swift` | 到達不能な実在パスをFinderの選択肢から除外 |
| `Library/PathReachability.swift` | 新規。登録フォルダ・未登録パス共通の到達性判定 |
| `Library/UnregisteredMissingEngine.swift` | 新規。未登録行の実在確認とmissing化 |
| `Database/UnregisteredMissingQueries.swift` | 新規。未登録実在行の候補取得とmissing更新 |
| `Tests/UnregisteredMissingTests.swift` | 新規。未登録行のmissing確定 |
| `Tests/MissingFileDeletionTests.swift` | 新規。削除の全ケース |
| `Tools/library-benchmark.swift` | 既存の `--metadata` をそのまま使う（`MetadataBackfillEngine` を実行） |
| `project.yml` | 新規ファイルがMadobe／MadobeTests／MadobeBenchの対象に入ることを確認（Metadata・Databaseはディレクトリ指定で自動） |
| `docs/MEASURE-M8.md` | 新規。実測と未確認項目 |

DBスキーマ（`Migrations.swift`）、サムネイル、スライドショー、ビューアの表示ロジックは変更しない。

## 9. 段階分け

### M8-1：CR-9 ComfyUIプロンプト対応

成果物：

- `PNGTextChunkReader.read(at:)` と `MetadataExtractor`
- `ComfyWorkflowParser`（サンプラ解決、プロンプト／Negative、モデル／LoRA、Seed・パラメータ）
- パーサ版数2、バックフィル候補の拡張
- 走査とバックフィルの共通入口化
- 合成PNGフィクスチャと単体テスト、検索・絞り込みテスト、再解析テスト

確認：

- `xcodegen generate` → `xcodebuild build` → `xcodebuild test`
- Forgeの既存テストとComfyの追加テストが通る
- 旧版行が到達可能なフォルダから再解析される（テスト）
- 到達できないフォルダの行が変わらない（テスト）
- 実ファイルの構造確認（class_typeと入力キー）
- GUIの表示・検索はユーザー確認待ち

コミット：`M8-1: ComfyUI形式のプロンプト抽出と再解析`

### M8-2：CR-10 missing パス記録の削除

成果物：

- `deleteMissingFileRecord`（1トランザクション、最後の1行で `last_seen_path` を更新）
- `LibraryService`／`LibraryStore` の削除メソッドと再読み込み
- インスペクタのmissing行の削除ボタン／メニュー、確認ダイアログ
- 削除の単体テスト

確認：

- 実在行がある画像のmissing行削除で代表パスが変わらない
- 最後の1行削除で「最後に確認されたパス」が出る
- 実在行・別画像の行・存在しないパスが拒否される
- 件数・タグ・コレクション・メタデータが変わらない
- GUIはユーザー確認待ち

コミット：`M8-2: インスペクタからのmissingパス記録削除`

### M8-3：仕上げと受け入れ計測

成果物：

- 既存の `MadobeBench --metadata` による再解析時間
- `docs/MEASURE-M8.md`
- 一覧・検索・並びの回帰、再解析時間の実測
- 未確認項目の整理

確認：

- 一覧・検索のp95が150ms以内
- 再解析がバックグラウンドで完了し、閲覧・スキャンを止めない
- 受け入れテスト表を通す（GUIはユーザー確認待ち）

コミット：`M8-3: M8の受け入れ計測`

## 10. 実装順序と依存

1. **チャンク読み取りを先に固める**。`parameters` と `prompt` を両方返せないと、Comfyのテストが書けない
2. **Comfyパーサは純粋関数として先に作る**。DB・UIを付けず、合成JSONの単体テストでプロンプト・モデル・LoRA・Seedを固める
3. **共通入口を走査とバックフィルに差し込む**。ここで初めて実ファイルを読む。既存Forgeの回帰テストを同時に通す
4. **再解析の候補拡張は最後**。パーサが固まってから版数を上げ、旧版行が埋まることをテストする。先に版数を上げると、未完成のパーサで全画像を処理してしまう
5. **CR-10は独立**。M8-1とDB・UIの接点が少ないため、M8-1の後に別段階で入れる。DB削除を先にテストし、UIを後に付ける
6. **計測はM8-3で通し**。ただし再解析のprocessed／updatedと所要時間はM8-1の時点で一度ログを取り、極端に遅い場合を早く見つける

## 11. 受け入れ計測

### 11.1 目標値

| 項目 | 目標 | 備考 |
| --- | --- | --- |
| 一覧「すべて」 | p95 150ms以内 | M7の回帰を悪化させない |
| 一覧「フォルダ」 | p95 150ms以内 | 同上 |
| プロンプト検索 | p95 150ms以内 | Comfyのプロンプトも同条件 |
| モデル／LoRA／Seed／★／複合検索 | p95 150ms以内 | M7の実測を基準 |
| 画像送り | キー入力から表示まで50ms以内 | 変更の影響がないこと |
| 再解析（21,622件） | 実測を記録。バックグラウンドで完了し、操作を止めない | 目標時間は設けず、実測と未確認を記録 |
| テスト | 既存243件＋M8分が成功 | 既存回帰なし |

### 11.2 受け入れテスト表

| # | 操作 | 期待 |
| --- | --- | --- |
| 1 | Comfy標準ワークフローの画像を登録 | プロンプト・Negative・モデル・Seed・Steps・CFG・LoRAが入る |
| 2 | Krea2画像を登録 | プロンプト・モデル・Seed・LoRAが入り、Negativeは空のまま |
| 3 | 登録済みComfy画像で再解析を待つ | 遡ってメタデータが埋まる |
| 4 | 壊れた `prompt` JSON | クラッシュせずrawだけ入る |
| 5 | `parameters` と `prompt` の両方 | `parameters` の内容が優先される |
| 6 | Forge画像 | 従来の抽出結果が変わらない |
| 7 | Comfy画像のプロンプトで検索 | ヒットする |
| 8 | Comfy画像のモデル／LoRA／Seedで絞り込み | ヒットする |
| 9 | missing行のボタン／右クリック | 確認ダイアログにパス全文が出る |
| 10 | missing行を削除 | その行だけ消え、実在行・代表パスが変わらない |
| 11 | 最後の1行を削除 | 画像は実体なしで残り、「最後に確認されたパス」が出る |
| 12 | 実在行を右クリック | 削除操作が出ない |
| 13 | 削除後のサイドバー件数・コレクション件数 | 変わらない（missing行のみの削除） |
| 14 | 実在画像のFinderに表示・パージ | 従来どおり |
| 15 | 21,622枚の回帰 | 一覧・検索のp95が150ms以内 |
| 16 | 再解析中の操作 | グリッド・ビューア・スキャンが止まらない（体感） |

### 11.3 実行コマンド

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
MADOBE_DATA_ROOT=/tmp/madobe-m8-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m8-cache \
  .build/Build/Products/Release/MadobeBench --filters /tmp/madobe-m8-empty
MADOBE_DATA_ROOT=/tmp/madobe-m8-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m8-cache \
  .build/Build/Products/Release/MadobeBench --search
MADOBE_DATA_ROOT=/tmp/madobe-m8-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m8-cache \
  .build/Build/Products/Release/MadobeBench --sorts

# 再解析（DBのコピーで実行する）
MADOBE_DATA_ROOT=/tmp/madobe-m8-db \
MADOBE_CACHE_ROOT=/tmp/madobe-m8-cache \
  .build/Build/Products/Release/MadobeBench --metadata
```

### 11.4 signpost

| signpost | 意味 |
| --- | --- |
| `library.query` | 一覧・検索の回帰（既存） |
| `viewer.navigation` | 画像送り（既存のまま） |
| `inspector.paths` | インスペクタのパス取得（既存） |
| `metadata.backfill` | 追加する場合のみ。再解析バッチの所要時間 |

M8-3では `metadata.backfill` を追加し、1バッチの時間と件数を記録できるようにする。追加しない場合はベンチの経過時間で代替する。

## 12. 未確認事項・リスク

- 実ComfyUI／Krea2ワークフローの構造は、Krea2の実PNG 1件（`UNETLoader`＋`CLIPLoader`＋`CLIPTextEncode`＋`KSampler`＋`ConditioningZeroOut`）で確認済み。`SamplerCustomAdvanced` や独自ノードの実例は未確認で、その場合はrawだけになる可能性がある
- `prompt` チャンクが16MBを超える場合は既存の上限で読み取り失敗（`.failed`）になる。通常のワークフローでは起きない想定だが、実測で確認する
- 21,622件の再解析は、NASの読み取り速度によっては長時間かかる。バックグラウンド・バッチ単位・スキャン中の一時停止で操作は止めないが、完了までの時間は実測して記録する
- 「最後に確認されたパス」の注記「現在このパスには別の内容があります」は、手動でmissing行を削除した場合にも出る。上書き以外の理由では文意が合わないことがあるが、M8では文言を変えない（§13の提案）
- インスペクタの確認ダイアログは、非常に長いパスでも全文が読めることをGUIで確認する（ユーザー確認待ち）
- 実画像でのKrea2の表示・検索はユーザー確認待ち。合成フィクスチャのテストが通っても、実ファイルのclass_typeが想定と違えば値が入らない
- `SamplerCustomAdvanced` の `sigmas` からstepsを取る方法は、`BasicScheduler` など代表的なノードを対象にする。独自スケジューラではstepsが空になる可能性がある

## 13. 提案（M8の範囲外）

- 「最後に確認されたパス」の注記を、そのパスに別の画像のファイル行がある場合だけ「現在このパスには別の内容があります」と出し、それ以外は「このパスは現在登録されていません」に分ける。CR-10で手動削除が増えるため、別CRとして検討する
- missing行の一括削除（画像単位ではなくパス単位）は、誤操作の余地が大きいため今回は作らない
- ComfyUIの `workflow` チャンクからワークフロー名やノード構成を表示する機能は、必要になった時点で別途検討する
