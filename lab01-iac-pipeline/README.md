# Lab 01 — IaC Pipeline 實作

用 Terraform 把 Cloud Run 需要的基礎資源建在 **dev** 環境。

## 目標

| # | 需求 | Terraform 資源 |
|---|------|----------------|
| a | 啟用 Cloud Run 需要的 Google API | `google_project_service` |
| b | 建立 Cloud Run 要綁定的 service account | `google_service_account` |
| c | 給個人 user account 呼叫 Cloud Run 的 IAM 權限 | `google_project_iam_member` |

需要啟用的 API（題目預設四個，另加一個）：

1. `run.googleapis.com`
2. `artifactregistry.googleapis.com`
3. `cloudbuild.googleapis.com`
4. `iam.googleapis.com`
5. `cloudresourcemanager.googleapis.com`（額外加的）

> 第 5 個不在題目清單內：需求 c 的 `google_project_iam_member` 要透過 Cloud Resource Manager API
> 讀寫 project 的 IAM policy；ADC 設了 quota project 後，這個 API 必須在本 project 啟用，否則 apply 會失敗。

## 前置準備

- Terraform 1.17 以上、2.0 以下（`~> 1.17`）
- gcloud CLI，並已登入：

  ```bash
  gcloud auth login
  gcloud auth application-default login   # 給 Terraform 用的憑證
  gcloud auth application-default set-quota-project <YOUR_PROJECT_ID>
  gcloud config set project <YOUR_PROJECT_ID>
  ```

  > 用個人帳號的 ADC 跑 Terraform 時，`serviceusage.googleapis.com` 等 API 需要 quota project，
  > 沒設定的話啟用 API 時可能報錯 `... API requires a quota project ...`。

- project 必須已啟用 `serviceusage.googleapis.com`：Terraform 透過它來啟用其他 API，無法用它啟用它自己。
  大多數 project 預設已啟用，可用以下指令確認（沒啟用就先手動啟用）：

  ```bash
  gcloud services list --enabled --filter="config.name=serviceusage.googleapis.com"
  # gcloud services enable serviceusage.googleapis.com
  ```

- 執行者需要的權限（Owner 已全部包含）：

  | 用途 | 需要的角色 |
  |------|-----------|
  | `terraform apply`：啟用 API | Service Usage Admin (`roles/serviceusage.serviceUsageAdmin`) |
  | `terraform apply`：建立 SA | Service Account Admin (`roles/iam.serviceAccountAdmin`) |
  | `terraform apply`：設定 IAM | Project IAM Admin (`roles/resourcemanager.projectIamAdmin`) |
  | 驗證第 3 層：部署 Cloud Run 服務 | Cloud Run Admin (`roles/run.admin`) |
  | 驗證第 3 層：用 `--service-account` 指定 SA 部署 | 對該 SA 有 Service Account User (`roles/iam.serviceAccountUser`) |
  | 驗證第 3 層：Policy Troubleshooter 讀取 IAM policy | Security Reviewer (`roles/iam.securityReviewer`) |

## 檔案結構

```
lab01-iac-pipeline/
├── README.md
├── versions.tf               # Terraform / provider 版本與 provider 設定
├── variables.tf              # 輸入變數
├── main.tf                   # 主要資源：API、SA、IAM
├── outputs.tf                # 輸出結果
├── terraform.tfvars.example  # 變數範本（可 commit）
├── terraform.tfvars          # 實際變數值（已 gitignore，不 commit）
├── .terraform.lock.hcl       # terraform init 產生，鎖定 provider 版本（已 gitignore，不 commit）
└── .terraform/               # terraform init 下載的 provider（已 gitignore，不 commit）
```

> 本 Lab 不 commit `.terraform.lock.hcl`，每次 `terraform init` 會在 `versions.tf` 的版本範圍內
> 重新挑選 provider 版本，所以不同時間 init 可能拿到不同的 8.x 版本。

## 實作步驟

### Step 1 — Provider 設定 (`versions.tf`)

宣告 Terraform 與 `hashicorp/google` provider 版本，並設定 project / region。

| 設定 | 值 | 說明 |
|------|-----|------|
| `required_version` | `~> 1.17` | Terraform 1.17 以上、2.0 以下，避免 major 版本的 breaking change |
| google provider `version` | `~> 8.0` | 8.x 皆可、不會升到 9.0 |
| provider `project` / `region` | `var.project_id` / `var.region` | 資源預設使用的 project / region（變數在 Step 2 宣告） |

> **State 存放位置**：本 Lab 先用本機 state（`terraform.tfstate`，已 gitignore）。
> 之後要讓 pipeline（如 Cloud Build）執行 Terraform 時，state 必須改放 GCS，
> 在 `versions.tf` 的 `terraform {}` 區塊加上 `backend "gcs"`，並用 `terraform init -migrate-state` 搬移現有 state。

### Step 2 — 變數 (`variables.tf`, `terraform.tfvars`)

| 變數 | 說明 | 預設值 | 驗證規則 |
|------|------|--------|----------|
| `project_id` | dev 環境的 GCP project ID | （必填） | 6–30 字元，小寫字母／數字／連字號，字母開頭、不以連字號結尾 |
| `region` | 預設 region | `asia-east1` | 格式需像 GCP region，如 `asia-east1`（寬鬆檢查，不驗證 region 是否真的存在） |
| `env` | 環境名稱，用於資源命名 | `dev` | 1–17 個小寫字母或數字，字母開頭（SA ID 上限 30 字元，扣掉 `cloud-run-` 與 `-sa`） |
| `apis` | 要啟用的 API 清單 | 上面五個 | 不可為空、不可重複，每項需以 `.googleapis.com` 結尾 |
| `invoker_user_email` | 可呼叫 Cloud Run 的個人帳號 | （必填） | email 格式，不含 `user:` 前綴，不可是 SA email（`*.gserviceaccount.com`） |

> 變數加了 `validation`，填錯時 `terraform plan` 就會擋下，不必等到呼叫 GCP API 才失敗。

```bash
cp terraform.tfvars.example terraform.tfvars
# 編輯 terraform.tfvars 填入自己的值
```

### Step 3 — 啟用 API（需求 a）

用 `for_each` 對 `var.apis` 逐一建立 `google_project_service`。
設定 `disable_on_destroy = false`，避免 `terraform destroy` 時把 API 關掉影響其他資源。

### Step 4 — 建立 Service Account（需求 b）

建立 `cloud-run-<env>-sa`，之後部署 Cloud Run 時用它當 runtime identity。
需 `depends_on` API 啟用完成（特別是 `iam.googleapis.com`）。

### Step 5 — 給個人帳號 Cloud Run Invoker 權限（需求 c）

在 project 層級授予 `roles/run.invoker` 給 `user:<invoker_user_email>`。

> 目前還沒有 Cloud Run service，所以綁在 project 層級；
> 之後有 service 時，可改用 `google_cloud_run_v2_service_iam_member` 縮小到單一 service。

- 使用 `google_project_iam_member`（只**新增一個** member），不要用 `google_project_iam_binding` 或
  `google_project_iam_policy`：後兩者是「整份覆蓋」，會把 Terraform 以外加的成員或角色移除。
- 需 `depends_on` API 啟用完成：讀寫 project IAM policy 要透過 `cloudresourcemanager.googleapis.com`。

> **API 剛啟用時的延遲**：API 第一次從關閉變成啟用後，可能要等一段時間呼叫才會成功。
> 若第一次 `terraform apply` 出現 `... API has not been used in project ... or it is disabled` 的 403，
> 等一兩分鐘再執行一次 `terraform apply` 即可。

### Step 6 — Outputs (`outputs.tf`)

輸出以下值，方便確認結果，驗證指令與後續 lab 也直接引用，不寫死：

| Output | 說明 |
|--------|------|
| `project_id` | project ID |
| `region` | region |
| `enabled_apis` | 已啟用的 API 清單 |
| `cloud_run_service_account_email` | Cloud Run SA 的 email |
| `run_invoker_member` | 被授予 `run.invoker` 的 member（`user:<email>`） |

### Step 7 — 部署

```bash
terraform init
terraform fmt
terraform validate
terraform plan
terraform apply
```

## 驗證

分三層驗證：**Terraform 層**確認 state 與實際狀態一致、**資源層**確認資源存在、**功能層**確認資源真的能用。
每層都可以用 CLI 或 Console 檢查。

### 準備：從 Terraform output 取值

以下指令都引用這些變數，不寫死 project / region / SA 名稱（在 `lab01-iac-pipeline/` 目錄執行）：

```bash
PROJECT_ID=$(terraform output -raw project_id)
REGION=$(terraform output -raw region)
SA_EMAIL=$(terraform output -raw cloud_run_service_account_email)
INVOKER_MEMBER=$(terraform output -raw run_invoker_member)   # user:<email>
INVOKER_EMAIL=${INVOKER_MEMBER#user:}
```

### 第 1 層 — Terraform：state 與 GCP 同步

```bash
terraform plan          # apply 後再跑一次，應顯示 "No changes"
terraform state list    # 確認資源數量正確
terraform output        # 確認輸出值正確
```

`terraform state list` 預期資源數 = **`apis` 數量 + 2**（SA 1 個 + IAM binding 1 個）。
以預設 5 個 API 為例共 7 個：

```
google_project_iam_member.user_run_invoker
google_project_service.apis["artifactregistry.googleapis.com"]
google_project_service.apis["cloudbuild.googleapis.com"]
google_project_service.apis["cloudresourcemanager.googleapis.com"]
google_project_service.apis["iam.googleapis.com"]
google_project_service.apis["run.googleapis.com"]
google_service_account.cloud_run
```

> apply 後 `plan` 還有變更 → code 不是 idempotent，或有人在 Terraform 外改過資源（drift）。

### 第 2 層 — 資源：是否建立成功

**CLI**

```bash
# a. API 是否已啟用：清單取自 terraform output，兩邊的數量應該相同
APIS=$(terraform output -json enabled_apis | tr -d '[]"' | tr ',' ' ')
echo "預期：$(echo $APIS | wc -w) 個"
gcloud services list --enabled --project "$PROJECT_ID" \
  --filter="config.name:(${APIS})" --format="value(config.name)"

# b. Service account 是否存在且為啟用狀態
#    DISABLED 欄位「空白」代表啟用：SA 啟用時 API 不會回傳 disabled 欄位，所以不會顯示 False；
#    停用時才會顯示 True
gcloud iam service-accounts describe "$SA_EMAIL" --project "$PROJECT_ID" \
  --format="table(email, disabled)"

# c. 個人帳號是否有 run.invoker
gcloud projects get-iam-policy "$PROJECT_ID" \
  --flatten="bindings[].members" \
  --filter="bindings.role=roles/run.invoker AND bindings.members='${INVOKER_MEMBER}'" \
  --format="table(bindings.role, bindings.members)"

# 最小權限：SA 在 project 層級不應有任何角色（預期輸出為空）
gcloud projects get-iam-policy "$PROJECT_ID" \
  --flatten="bindings[].members" \
  --filter="bindings.members='serviceAccount:${SA_EMAIL}'" \
  --format="table(bindings.role)"
```

> 本 Lab 的 SA 只是 runtime identity，還不需要任何權限；之後 lab 需要存取其他服務時再按需授權。
> 若最小權限檢查有輸出，代表有多餘的角色被綁到 SA 上。

**Console**

| 需求 | 路徑 | 確認重點 |
|------|------|----------|
| a | **APIs & Services → Enabled APIs & services** | 列表中有 Cloud Run Admin API、Artifact Registry API、Cloud Build API、Identity and Access Management (IAM) API、Cloud Resource Manager API |
| b | **IAM & Admin → Service Accounts** | 有 `cloud-run-<env>-sa@<PROJECT_ID>.iam.gserviceaccount.com`（即 `$SA_EMAIL`），狀態為 Enabled |
| c | **IAM & Admin → IAM** | 用個人 email 篩選，角色欄有 **Cloud Run Invoker** |
| 最小權限 | **IAM & Admin → IAM** | 用 SA email 篩選，應查無結果（SA 沒有任何 project 層級角色） |

### 第 3 層 — 功能：實際能不能用

部署一個臨時的範例服務，用 Lab 建立的 SA 當 runtime identity，並要求驗證。

> 需要 `roles/run.admin` 與對 SA 的 `roles/iam.serviceAccountUser`，見[前置準備](#前置準備)。

**CLI**

```bash
gcloud run deploy hello-test \
  --image us-docker.pkg.dev/cloudrun/container/hello \
  --service-account "$SA_EMAIL" \
  --no-allow-unauthenticated \
  --region "$REGION" --project "$PROJECT_ID"

URL=$(gcloud run services describe hello-test \
  --region "$REGION" --project "$PROJECT_ID" --format='value(status.url)')

# 不帶 token → 預期 403
curl -s -o /dev/null -w "%{http_code}\n" "$URL"

# 帶個人帳號的 identity token → 預期 200
curl -s -o /dev/null -w "%{http_code}\n" \
  -H "Authorization: Bearer $(gcloud auth print-identity-token)" "$URL"
```

> **服務 URL 有兩種格式，都指向同一個服務**：
> `gcloud run deploy` 印出的是 `https://hello-test-<PROJECT_NUMBER>.<REGION>.run.app`，
> `describe` 的 `status.url` 則是 `https://hello-test-<hash>-<區域代碼>.a.run.app`。
> `<hash>` 不是隨機的，同一個 project 每次部署都一樣；本 Lab 實測 asia-east1 的區域代碼是 `-de`。
> 用哪一個測都可以，結果相同。

**Console**

| 路徑 | 確認重點 |
|------|----------|
| **Cloud Run → hello-test → Security** | Authentication 為 **Require authentication**；Service account 為 Lab 建立的 SA |
| **Cloud Run → hello-test → Logs** | 看得到上面兩次請求，分別是 403 與 200 |
| 瀏覽器直接開服務 URL | 顯示 403 Forbidden（未帶 token） |

| 結果 | 證明 |
|------|------|
| 部署成功 | a. Run API 已啟用；b. SA 可作為 runtime identity |
| 無 token → 403 | 服務確實需要驗證 |
| 有 token → 200 | c. 個人帳號可以呼叫 Cloud Run |

#### 確認權限來源：Policy Troubleshooter

若個人帳號是 project Owner，Owner 本身就能呼叫服務，200 無法證明權限來自 `run.invoker`。
用 Policy Troubleshooter 檢查「是哪一條 binding 給了 `run.routes.invoke` 權限」，不需要第二個帳號。

> Policy Troubleshooter 需要啟用 `policytroubleshooter.googleapis.com`。
> 它只是驗證工具，不屬於本 Lab 的資源，所以不放進 Terraform，用完要手動關閉（見[清除](#清除)）。
> 只有在原本**沒啟用**、由本 Lab 啟用時，才留下標記檔 `.pt_enabled_by_lab`；清除時有標記檔才關閉，
> 原本就啟用的不會被誤關。標記檔已列入 `.gitignore`。

```bash
if [ -z "$(gcloud services list --enabled --project "$PROJECT_ID" \
      --filter="config.name=policytroubleshooter.googleapis.com" --format="value(config.name)")" ]; then
  gcloud services enable policytroubleshooter.googleapis.com --project "$PROJECT_ID" \
    && touch .pt_enabled_by_lab
fi
```

**CLI**

輸出是很長的 YAML（每條 binding 都會列出，約 300 行），先存到暫存檔再摘出重點：

```bash
PT_OUT=$(mktemp)
gcloud policy-intelligence troubleshoot-policy iam \
  "//run.googleapis.com/projects/${PROJECT_ID}/locations/${REGION}/services/hello-test" \
  --principal-email="$INVOKER_EMAIL" \
  --permission=run.routes.invoke > "$PT_OUT"

# 整體結果：預期 ALLOW_ACCESS_STATE_GRANTED
grep -m1 '^  allowAccessState:' "$PT_OUT"

# 哪些角色授予了權限：預期看到 roles/run.invoker（若是 Owner 也會看到 roles/owner）
awk '/^    - allowAccessState:/{s=$3} /^      role:/{if(s=="ALLOW_ACCESS_STATE_GRANTED")print "GRANTED by " $2}' "$PT_OUT"
```

預期輸出：

```
  allowAccessState: ALLOW_ACCESS_STATE_GRANTED
GRANTED by roles/owner
GRANTED by roles/run.invoker
```

> 想看完整內容可以 `less "$PT_OUT"`。結構是：最上層 `allowPolicyExplanation.allowAccessState` 是整體結果；
> `explainedPolicies` 逐一列出 service 層級與 project 層級的 policy；每條 binding 底下的
> `allowAccessState` 為 `ALLOW_ACCESS_STATE_GRANTED`，就代表這條 binding（`role` 欄位）授予了權限。

**Console**：**IAM & Admin → Policy Troubleshooter**，填入：

| 欄位 | 值 |
|------|-----|
| Principal | 個人 email |
| Resource | `//run.googleapis.com/projects/<PROJECT_ID>/locations/<REGION>/services/hello-test` |
| Permission | `run.routes.invoke` |

預期結果：存取為 **Granted**，且 project 層級 `roles/run.invoker` 這條 binding 被標示為授予權限
（若是 Owner，`roles/owner` 也會出現，但能看到 `run.invoker` 本身就足以授權）。

#### 清除臨時服務

```bash
gcloud run services delete hello-test --region "$REGION" --project "$PROJECT_ID" --quiet
# Policy Troubleshooter 的暫存輸出檔
if [ -n "$PT_OUT" ]; then
  rm -f "$PT_OUT"
fi
```

> Policy Troubleshooter API 的關閉放在[清除](#清除)段落，會依標記檔判斷是否要關。

## 清除

依序清除驗證時手動建立的東西，再 destroy Terraform 資源（在 `lab01-iac-pipeline/` 目錄執行）。

> 若已換了 terminal，`$PROJECT_ID`、`$REGION` 會不見，請先重跑
> [準備：從 Terraform output 取值](#準備從-terraform-output-取值)。
> **必須在 `terraform destroy` 之前**做，destroy 之後 output 就沒了。

```bash
# 1. 臨時服務（若驗證第 3 層時沒刪）
gcloud run services delete hello-test --region "$REGION" --project "$PROJECT_ID" --quiet

# 1-1. Policy Troubleshooter 的暫存輸出檔（換了 terminal 則 $PT_OUT 為空，不做任何事）
if [ -n "$PT_OUT" ]; then
  rm -f "$PT_OUT"
fi

# 2. Policy Troubleshooter API：只有本 Lab 啟用的（有標記檔）才關閉
if [ -f .pt_enabled_by_lab ]; then
  gcloud services disable policytroubleshooter.googleapis.com --project "$PROJECT_ID" \
    && rm .pt_enabled_by_lab
fi

# 3. Terraform 管理的資源
terraform destroy
```

> - 先刪 `hello-test` 再 destroy，避免服務還在跑時它的 SA 被刪掉。
> - Lab 啟用的 API（`var.apis`）因為 `disable_on_destroy = false` 會保持啟用。
> - 沒有標記檔時（例如沒做第 3 層驗證，或 API 原本就啟用）第 2 步什麼都不做。
