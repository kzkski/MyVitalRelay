# Claude 向け Garmin データアクセスガイド

> **⚠️ 2026-12-11 以降、この文書の経路（`garmin_sync_request` → GitHub Actions → `garmin_*_archive` / View、`training_log` への RPE 記録）は廃止。**
> Garmin データは `garmin_daily()` / `garmin_activities()` で Personal API を都度参照し、RPE は `upsert_activity_annotation` で `activity_annotation` に書く。
> 詳細は README の「Garmin データ（2026-12 移行）」と、Claude.ai スキル `ketolog-supabase-queries` を正とする。以下は記録として残す。

MyVitalRelay が管理する Garmin 詳細データの読み方・同期依頼の出し方。

**このドキュメントを読んでから DB にアクセスすること。**

関連: `docs/garmin-sync-ops.md`, `docs/garmin-api-sync-investigation.md`

---

## 0. 最初に守ること（必読）

### 現在使えるもの

| 機能 | 備考 |
|---|---|
| ワークアウト詳細（FIT + API） | `scope=activities` |
| View: `garmin_activity_claude_summary` / `garmin_activity_claude` | 分析は View 経由 |
| 日次 Garmin | `scope=daily` / `garmin_daily_summary`（軽量）・`garmin_daily_claude`（深掘り） |
| 90 日バックフィル | Garmin Backfill workflow |
| 即時トリガー | HealthKit / Claude INSERT → pg_net → GitHub Actions（**実装済み**） |

### 同期完了の判定 — `status=complete` だけでは足りない

`garmin_sync_request.status = complete` は **「ジョブが例外なく終了した」** 意味であり、**データが取れた保証ではない**。

| status | 意味 |
|---|---|
| `pending` | キュー待ち。Sync Job 未実行 |
| `running` | 処理中 |
| `complete` | ジョブ終了。**0 件でも complete になりうる** |
| `failed` | 例外発生。`error_message` を確認 |
| `partial` | 一部 activity で FIT 等が失敗（archive 側の `sync_status`） |

**分析前に必ず確認:**

1. `garmin_activity_claude_summary` に対象期間の行があるか
2. 無ければ同期依頼 → ジョブ実行待ち → **再度 summary を確認**
3. summary が 0 件のままなら「期間内に Garmin activity なし」または「同期空振り」と報告する

**`garmin_sync_request` が complete なのに summary が空、という組み合わせは起こりうる。** 認証失敗と決め打ちしない。

### 読む View の優先順位

| 用途 | 使うもの | 使わないもの |
|---|---|---|
| 一覧・会話開始 | `garmin_activity_claude_summary` | `garmin_activity_archive`（内部テーブル） |
| 1 件の深掘り | `garmin_activity_claude` | 生テーブルへの直接 SELECT |
| 日次・回復（日常チェック） | `garmin_daily_summary` | `garmin_daily_archive`（内部テーブル） |
| 日次・回復（深掘り） | `garmin_daily_claude` | `garmin_daily_archive`（内部テーブル） |

FIT バイナリ（Storage）は Claude から読めない。`fit_parsed` / `api_responses` の JSON を使う。

---

## 1. 前提（MyVitalRelay と Supabase）

- Garmin 詳細同期は **MyVitalRelay** の機能。ketolog 等の他アプリとは **論理分離**（同じ Supabase プロジェクトを同居利用しているだけ）。
- Claude は **Supabase PostgREST + RLS** でアクセスする（refresh_token → access_token → Bearer）。
- RLS により **ログインユーザー本人の `user_id` の行のみ** 読める。
- ワークアウト概要の正: `training_log`（MyVitalRelay / HealthKit リレー）
  - **`calories_burned` の意味は `data_source` で分岐（Issue #28）:**
    - `garmin`: Garmin `summaryDTO.calories`（セッション合計 kcal・BMR 込み）。Garmin sync の link 後に反映
    - `life_fitness` / `manual`: HealthKit `activeEnergyBurned`（アクティブのみ）
  - アクティブ相当が欲しければ archive の `(summaryDTO.calories − summaryDTO.bmrCalories)`
- Garmin 詳細（FIT 解析・API 全量）の正: `garmin_activity_archive` → View 経由で読む

---

## 2. 全体フロー

```
Garmin Watch → Garmin Connect → HealthKit
                                    │
                                    ▼
                          MyVitalRelay（iOS 同期）
                                    │
                    ┌───────────────┴───────────────┐
                    ▼                               ▼
            training_log upsert          garmin_sync_request INSERT
            (概要: 距離・HR・RPE 等)         (trigger_source=healthkit)
                                                    │
Claude（会話中）──INSERT garmin_sync_request────────┤
(trigger_source=claude)                             │
                    │                               ▼
                    │              pg_net → Edge Function → GitHub Actions
                    │                               │
                    │                    Garmin Sync Job (garmin_sync_job.py)
                    │                               │
                    └────────SELECT─────────────────┤
                              garmin_activity_claude_* (View)
```

| trigger_source | 誰が INSERT するか |
|---|---|
| `healthkit` | MyVitalRelay — Garmin ワークアウト upsert 後 |
| `claude` | Claude — 分析前に不足データを補完 |
| `manual` | 運用者 / workflow 手動実行 |

---

## 3. PostgREST アクセス例

認証済み Bearer トークンで:

```http
GET /rest/v1/training_log?select=id,date,discipline,distance_km,rpe,condition_notes,data_source&date=eq.2026-07-10&data_source=eq.garmin
```

Garmin 詳細（一覧）:

```http
GET /rest/v1/garmin_activity_claude_summary?training_log_date=eq.2026-07-10&select=activity_name,cadence_spm,avg_power_w,training_log_id,garmin_activity_id,synced_at
```

Garmin 詳細（1 件深掘り）:

```http
GET /rest/v1/garmin_activity_claude?training_log_id=eq.{uuid}&select=activity_name,summary,fit_parsed,api_responses,fit_parsed_in_storage,api_responses_in_storage
```

PostgREST では `api_responses->get_activity_splits` のような JSON path フィルタは使えない。深掘り時は `api_responses` 列全体を select し、JSON 内を解析する。

大型 JSON（512KB 超）は Storage 退避。View の `fit_parsed_in_storage` / `api_responses_in_storage` が `true` ならインライン JSON は空 `{}` で正常。

---

## 4. ワークアウト詳細分析の手順

### Step 1: 対象セッションを特定

```http
GET /rest/v1/training_log?select=id,date,discipline,start_time,rpe,condition_notes&date=gte.2026-07-07&date=lte.2026-07-12&data_source=eq.garmin&order=start_time.desc
```

主観データ（RPE, condition_notes）は `training_log` にある。Garmin 詳細と **統合して** 回答する。  
**書き込み手順は §4.5（Issue #33）を必ず守る。** NULL キー INSERT は禁止。

### Step 2: Garmin 詳細があるか確認（summary View）

```http
GET /rest/v1/garmin_activity_claude_summary?training_log_id=eq.{training_log_id}&select=*
```

または日付で:

```http
GET /rest/v1/garmin_activity_claude_summary?training_log_date=eq.2026-07-10&select=*
```

**行があれば Step 4 へ。** 無ければ Step 3。

### Step 3: 同期依頼（必要な場合のみ）

```http
POST /rest/v1/garmin_sync_request
Content-Type: application/json
Prefer: return=representation

{
  "scope": "activities",
  "date_from": "2026-07-09",
  "date_to": "2026-07-11",
  "trigger_source": "claude"
}
```

- `date_from` / `date_to` は分析対象日 **±1 日** 程度
- ワークアウト詳細のみ必要なら `scope=activities`。日次指標も必要なら `daily` / `all` も可
- `user_id` は RLS / default で自動付与

進捗確認:

```http
GET /rest/v1/garmin_sync_request?id=eq.{request_id}&select=id,status,error_message,completed_at
```

**待機:** INSERT 後、pg_net トリガー経由で GitHub Actions が **数十秒〜2分** で起動する。`status` をポーリングする。Webhook / PAT 障害時のみ、ユーザーに **Garmin Sync 手動 Run** を依頼する。

**`status=complete` になったら Step 2 をやり直す。** summary に行が無ければ「同期空振り」と報告し、`error_message` や期間を確認する。

### Step 4: 深掘り分析

```http
GET /rest/v1/garmin_activity_claude?garmin_activity_id=eq.{id}&select=activity_name,summary,fit_parsed,api_responses
```

分析に使える JSON キー例:

- `api_responses.get_activity_splits` — ラップ分割
- `api_responses.get_activity_hr_in_timezones` — 心拍ゾーン
- `api_responses.get_activity_exercise_sets` — 筋トレセット
- `fit_parsed.messages` — FIT 全メッセージ（ラップ・記録等）

### 4.5 主観データ（RPE / condition_notes）の書き方（Issue #33）

`training_log` の概要行の正は **HealthKit → iOS SyncEngine**。Claude は主観列だけを載せる。

#### 禁止

- `data_source='garmin'` で次が欠落した **INSERT:**  
  **`start_time` / `end_time` / `workout_type`**
- RPE 用に「空の garmin 行」を先に作ること（Postgres UNIQUE は NULL 同士を衝突させない → 後日 HK 同期が孤児行を作る）
- 重複行を作ってから orphan を削除する運用の常態化
- `garmin_activity_archive` への直接 UPDATE

#### 必須キー（garmin INSERT する場合）

| 列 | 必須? | 備考 |
|---|---|---|
| `start_time` / `end_time` / `workout_type` | **必須** | HK 論理キーと揃える |
| `data_source` | `'garmin'` | |
| `healthkit_uuid` | **不要** | NULL 可。後続 HK upsert が同一論理キーで埋める |

#### 推奨手順（RPC・本番適用済み）

**第一選択:** `upsert_training_log_annotation`（`p_training_log_id` または `p_garmin_activity_id` 必須。引数 NULL / 省略の列は更新しない。注釈の明示クリアは不可）。

```http
POST /rest/v1/rpc/upsert_training_log_annotation
Content-Type: application/json
Authorization: Bearer <user_access_token>

{
  "p_garmin_activity_id": 24108978987,
  "p_rpe": 3,
  "p_condition_notes": "暑さでペース抑制"
}
```

既存行 id が分かっている場合:

```http
POST /rest/v1/rpc/upsert_training_log_annotation
Content-Type: application/json

{
  "p_training_log_id": "5fa5ea06-6e10-438b-b990-8d31fc631eb1",
  "p_rpe": 2
}
```

行も archive も無い場合は例外になる。先に iPhone 同期または `garmin_sync_request` を入れる。

#### 代替: 注釈列のみ PATCH

RPC が使えないときだけ。対象日の行を SELECT してから:

```http
GET /rest/v1/training_log?select=id,date,discipline,start_time,end_time,workout_type,rpe,condition_notes&date=eq.2026-08-25&data_source=eq.garmin&order=start_time.asc.nullslast
```

```http
PATCH /rest/v1/training_log?id=eq.{training_log_id}
Content-Type: application/json

{
  "rpe": 3,
  "condition_notes": "暑さでペース抑制"
}
```

メトリクス列は触らない。行が無い場合は HK 同期待ち。やむを得ず INSERT するなら **フル論理キー付き**（`start_time` / `end_time` / `workout_type`）のみ。`healthkit_uuid` は NULL でよい。

DB 側では `data_source='garmin'` かつ時刻 NULL の INSERT は CHECK で拒否される。

---

## 5. 日次データ（回復・コンディション）

日次 sync は **実装済み**。`garmin_sync_request` に `scope=daily` または `scope=all` で依頼する。

### Training Readiness と機種差（要チェック項目）

**オーナー機種: Forerunner 255** — **Training Readiness 非搭載**（955 等の上位機種専用。FW アップデートでも追加されない）。

そのため `garmin_daily_claude.training_readiness` は **全日程 `[]` が正常**（同期失敗・Connect+ 不足ではない）。

回復・コンディション判断は **代替指標** を使う:

| 指標 | `garmin_daily_summary` 列 | 用途 |
|---|---|---|
| **総消費カロリー** | `total_calories_kcal`（＋ `active_calories_kcal` / `bmr_calories_kcal`） | Connect と同じ日次合計（活動日キー。Issue #29） |
| HRV（前夜平均・週平均・ステータス） | `hrv_last_night_avg`, `hrv_weekly_avg`, `hrv_status` | ベースライン比較、オーバー/アンダー傾向 |
| Body Battery 増減 | `bb_charged`, `bb_drained`, `bb_net` | 当日のエネルギー回復・消費バランス |
| 睡眠 | `sleep_score`, `sleep_qualifier`, `sleep_minutes` | 昨夜の睡眠質・回復 |
| トレーニングステータス | `training_phrase`, `acwr`, `vo2max` | 負荷状態・VO2 Max |
| リカバリータイム | ワークアウト詳細 or 日次 JSON 内（深掘り時） | 前回練習からの回復残時間（機種・記録による） |

5 分おき HRV 配列・睡眠ステージ詳細・`api_responses` 全量が必要なときだけ `garmin_daily_claude` を使う。

```http
POST /rest/v1/garmin_sync_request
Content-Type: application/json

{
  "scope": "daily",
  "date_from": "2026-07-07",
  "date_to": "2026-07-12",
  "trigger_source": "claude"
}
```

取得後（**FR255 では `training_readiness` は見なくてよい**）:

```http
GET /rest/v1/garmin_daily_summary?date=gte.2026-07-07&date=lte.2026-07-12&select=date,total_calories_kcal,active_calories_kcal,bmr_calories_kcal,hrv_last_night_avg,hrv_weekly_avg,hrv_status,bb_net,sleep_score,sleep_qualifier,sleep_minutes,training_phrase,acwr,vo2max&order=date.desc
```

**日次カロリー（Issue #29）:**

| 見方 | 正 |
|---|---|
| Connect と同じ「その日の総消費」 | `garmin_daily_summary.total_calories_kcal`（**活動日**キー） |
| `daily_activity_summary` | Garmin `active` / `bmr` を格納。日付は **活動日 D → 格納日 D+1**。総消費 = `active_calories_kcal + basal_calories_kcal` |
| `daily_log.calories_burned` | **総消費として使わない**（歴史的にアクティブ相当のまま残っている可能性） |

**まだ sync していない日は 0 件で正常。** 上記 POST → 数十秒待ち → 再 SELECT。

ユーザーが回復状態を聞いてきた場合:

- 先に `garmin_daily_summary` を確認（**`garmin_daily_claude` は深掘り時のみ**。1 行 ~573KB のため日常参照に使わない）
- `training_readiness` が `[]` でも **異常ではない**（255 では常に空。深掘り時のみ `garmin_daily_claude` で確認）
- 無ければ `scope=daily` で同期依頼
- `training_log` / `sleep_segment` と統合して回答

---

## 6. 自動同期の範囲（バックフィル）

HealthKit 経由の自動投入は **直近約 14 日** の Garmin ワークアウト upsert 分が対象。全履歴の自動取得はしない。

| 経路 | 取得範囲 |
|---|---|
| iPhone 同期（healthkit） | upsert された Garmin ワークアウトの日付 min〜max |
| Claude 手動依頼 | 指定した `date_from`〜`date_to` |
| **Garmin Backfill workflow** | 過去 90 日（14 日 chunk、手動実行） |

---

## 7. よくある誤解

| 誤解 | 正しい理解 |
|---|---|
| `complete` = データ取得成功 | ジョブ終了のみ。summary を必ず確認 |
| `garmin_daily_summary` が空 = 失敗 | **未 sync の日は空で正常**。`scope=daily` で依頼 |
| 日次は `garmin_daily_claude` を読む | 日常は **`garmin_daily_summary`**（数百バイト/行）。深掘り時のみ `garmin_daily_claude` |
| `training_readiness` が `[]` | **FR255 では正常**（機種非搭載）。HRV / Body Battery / sleep を使う |
| `garmin_activity_archive` を直接見る | View を使う（§0 参照） |
| 認証未設定で complete になる | 認証失敗は通常 `failed`。complete で summary 空なら空振り |
| INSERT 後すぐ summary に行が出る | Webhook → GitHub Actions 起動に数十秒〜2分。`status` をポーリング |
| Webhook 失敗時 | **Garmin Sync 手動 Run** で pending 全件を処理可能 |
| RPE 用に先に空の garmin 行を作る | **禁止**（NULL キー穴 → HK が孤児を作る。§4.5） |
| archive に `training_log_id` があれば HK は挿入しない | **誤り**。Garmin job は CREATE せず、HK upsert は独立 |
| UNIQUE があるから重複しない | NULL の `start_time`/`end_time` は UNIQUE をすり抜ける（Issue #33） |
| `distance_km` が違うから別セッション | 丸め差の可能性。論理キー（start/end/workout_type）を見る |
| `healthkit_uuid` が無いと INSERT できない | **誤り**。必須は times + `workout_type`（uuid は HK 後埋め可） |

---

## 8. スキーマ参照（簡略）

### `garmin_sync_request` — 同期依頼キュー

| 列 | 説明 |
|---|---|
| `scope` | `activities` / `daily` / `all` |
| `date_from`, `date_to` | 取得期間 |
| `status` | `pending` → `running` → `complete` / `failed` |
| `error_message` | `failed` 時の理由 |
| `trigger_source` | `healthkit` / `claude` / `manual` |

### `garmin_activity_claude_summary` — 一覧 View（**最初に見る**）

`training_log` と JOIN 済み。`cadence_spm`, `avg_power_w`, `training_log_id`, `garmin_activity_id` 等。

心拍 avg/max は **`avg_hr_garmin` / `max_hr_garmin`**（`summary->summaryDTO` の `averageHR` / `maxHR`）。training_log 由来の `avg_hr` / `max_hr` は削除済み（Issue #27）。

### `garmin_activity_claude` — 詳細 View（**深掘り時**）

`summary`, `fit_parsed`, `api_responses`（大型 JSONB）を含む。

### `garmin_daily_summary` — 日次一覧 View（**最初に見る**）

`total_calories_kcal`, `active_calories_kcal`, `bmr_calories_kcal`, `hrv_last_night_avg`, `hrv_weekly_avg`, `hrv_status`, `bb_net`, `sleep_score`, `training_phrase`, `acwr`, `vo2max` 等のスカラー値のみ（数百バイト/行）。日付は **活動日**（`daily_activity_summary` の格納日 D+1 とは異なる）。

### `garmin_daily_claude` — 日次詳細 View（**深掘り時**）

`hrv`, `body_battery`, `sleep`, `api_responses`（大型 JSONB）を含む。

---

## 9. Phase 履歴（MyVitalRelay）

| Phase | 内容 | 状態 |
|---|---|---|
| **1** | ワークアウト詳細 sync + Claude View | ✅ |
| **1.5** | 日次 sync + pg_net Webhook 即時トリガー | ✅ |
| **2** | 90 日バックフィル workflow | ✅ |
| **3** | Claude ガイド整備・空振り `partial` 判定 | ✅ |
| **3.1** | 日次軽量 VIEW `garmin_daily_summary`（Issue #22） | ✅ |

ketolog 側の変更は不要。Garmin 連携は MyVitalRelay + Supabase 内で完結する。
