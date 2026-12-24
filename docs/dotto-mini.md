# dotto-mini

学内に設置した Mac mini（dotto-mini）で Kubernetes クラスタを動かし、学内ネットワークからしかアクセスできないシステムを使うジョブを実行する。
この文書では、構成とその理由、構築から切り替えまでの手順、運用方法をまとめる。

- 対象のジョブ: `get-dodai-campus-reservations`（施設予約の取得）。ほかの Firebase Functions は学内からのアクセスが不要なため移さない。
- 前提: 大学の許可、Mac mini の無人復旧、遠隔管理は対応済み。
- このリポジトリは公開されているため、学内の IP アドレス、認証情報、シークレットの名前は書かない。

## 構成

```mermaid
flowchart LR
  subgraph github[GitHub]
    functions[firebase-functions<br/>ジョブのコード]
    infra[infra<br/>Terraform・マニフェスト]
  end
  subgraph gcp[Google Cloud]
    ar[Artifact Registry]
    wif[Workload Identity 連携]
    sm[Secret Manager]
    rtdb[Realtime Database]
  end
  subgraph mini[dotto-mini / Linux VM / k3s]
    argocd[Argo CD]
    eso[External Secrets Operator]
    job[CronJob]
    cloudflared[cloudflared]
  end
  campus[学内システム]
  user[開発者のブラウザ]
  cf[Cloudflare Access / Tunnel]

  functions -->|イメージを push| ar
  argocd -->|マニフェストを取得| infra
  argocd -->|同期| job
  eso -->|pull 用トークンを発行| wif
  ar -->|イメージを pull| job
  job -->|SA を借用| wif
  job -->|ログイン情報を取得| sm
  job -->|予約を取得| campus
  job -->|保存| rtdb
  user -->|HTTPS| cf
  cloudflared -->|トンネルを張る| cf
  cloudflared -->|HTTPS| argocd
```

通信はすべてクラスタから外向きに始まる。ダッシュボードも cloudflared が外向きに張ったトンネルを通るため、学外からクラスタへの受信ポートは開けない。

| 要素 | 採用したもの | 理由 |
| --- | --- | --- |
| VM | Lima | k3s は Linux が必要。macOS の起動時に、ログインなしで VM を起動できる |
| Kubernetes | k3s（1 ノード） | 1 台で完結し軽量。Traefik と ServiceLB は使わないため無効にする |
| デプロイ | Argo CD | infra リポジトリの `main` をクラスタの正とする。公開リポジトリのため取得用の認証情報も不要 |
| Google Cloud の認証 | Workload Identity 連携 + 専用 SA の借用 | 鍵ファイルを置かずに済む（次の節を参照） |
| イメージ取得の認証 | External Secrets Operator | 1 時間で切れるトークンを連携で発行し、30 分ごとに更新する |
| ダッシュボードの公開 | Cloudflare Tunnel + Access | 受信ポートを開けず、GitHub の Members チームだけに限定できる |
| クラスタ内の証明書 | cert-manager の内部 CA + trust-manager | 次の「ダッシュボードへの経路」を参照 |

1 台構成のため冗長性はない。Mac mini が止まっている間はジョブも止まり、Realtime Database には最後に取得したデータが残る。

### ダッシュボードへの経路

Argo CD のダッシュボードは <https://dotto-mini.fun-dotto.com> で開く。

| 区間 | 暗号化 | 確認すること |
| --- | --- | --- |
| ブラウザ → Cloudflare | HTTPS（Cloudflare の証明書） | Access が GitHub の Members チームかどうかを確認する |
| Cloudflare → cloudflared | トンネル（TLS） | トンネルのトークン |
| cloudflared → Argo CD | HTTPS（内部 CA の証明書） | cloudflared が証明書と Access の JWT を検証する |

- Access を通った後に、Argo CD 自体のログインも必要。Argo CD はクラスタ全体を操作できるため、二重にしている。
- cloudflared も JWT を検証するので、Access の設定が誤って外れても Argo CD には届かない。
- 証明書は、cert-manager が作るクラスタ専用の CA で発行する。Let's Encrypt を使わないのは、`fun-dotto.com` の DNS を編集できる Cloudflare のトークンを学内の端末に置かなければならないため。この証明書を検証するのは cloudflared だけなので、公開 CA である必要もない。
- CA の証明書は、trust-manager がラベル `dotto-mini.fun-dotto.com/internal-ca: "true"` の付いた Namespace に配る。秘密鍵は `cert-manager` Namespace から出ない。
- トンネルのトークンは Terraform が Secret Manager に保存し、External Secrets Operator が Workload Identity 連携で読み取る。Cloud Run 用の `dotto` トンネルとは分けている。

### ファイルの置き場所

| 内容 | 場所 |
| --- | --- |
| ジョブのコードと Dockerfile | `fun-dotto/firebase-functions` の `get-dodai-campus-reservations/` |
| イメージのリポジトリ | `terraform/google/foundation/artifact-registry/dotto-mini.tf` |
| 連携プール、SA、権限 | `terraform/google/foundation/iam-workload-identity/` の `*dotto-mini.tf` と `service_account_get-dodai-campus-reservations.tf` |
| Argo CD の Application | `kubernetes/dotto-mini/applications/` |
| Argo CD 本体 | `kubernetes/dotto-mini/argocd/` |
| 内部 CA と Argo CD の証明書 | `kubernetes/dotto-mini/certificates/` |
| cloudflared | `kubernetes/dotto-mini/cloudflared/` |
| トンネル、Access、DNS、トークンの保存 | `terraform/cloudflare/dotto-mini.tf` |
| ジョブのマニフェスト | `kubernetes/dotto-mini/get-dodai-campus-reservations/` |

## Google Cloud の認証方式

**OIDC フェデレーション（Workload Identity 連携）で認証し、新しく作る専用の SA を借用する。**

k3s は ServiceAccount ごとに署名付きの OIDC トークンを発行する。クラスタの公開鍵（JWKS）を Google Cloud に登録しておけば、クラスタを外部に公開しなくてもトークンを検証できる（[公式手順](https://docs.cloud.google.com/iam/docs/workload-identity-federation-with-kubernetes)）。

| 方式 | 長期の鍵 | 権限の範囲 | 判断 |
| --- | --- | --- | --- |
| 連携 + **新しい SA** の借用 | なし | このジョブに必要な分だけ | **採用** |
| 連携 + 既存の SA の借用 | なし | 広すぎる。`firebase-adminsdk` は Storage や Functions の管理権限を、Compute Engine の既定 SA は Firebase Auth の管理権限を持つ | 不採用 |
| 連携のみ（SA なしの直接アクセス） | なし | 必要な分だけ | Realtime Database は[対応サービスの一覧](https://docs.cloud.google.com/iam/docs/federated-identity-supported-services)に記載がないため、ジョブでは不採用。対応が明記されている Artifact Registry と、トンネルのトークンを読む Secret Manager では採用 |
| SA の秘密鍵（JSON） | **あり** | SA による | 不採用。学内の端末に期限のない鍵が残り、漏えい時の影響が大きく、ローテーションも手作業になる |

SA と権限の対応:

| 主体 | 権限 | 用途 |
| --- | --- | --- |
| SA `get-dodai-campus-reservations` | プロジェクトの `roles/firebasedatabase.admin` | 予約の書き込み |
| 同上 | ログイン情報のシークレット 2 件だけの `roles/secretmanager.secretAccessor` | 学内システムへのログイン |
| Kubernetes の `reservations/get-dodai-campus-reservations` | 上の SA の `roles/iam.workloadIdentityUser` | SA の借用 |
| Kubernetes の `reservations/artifact-registry-reader` | リポジトリ `dotto-mini` の `roles/artifactregistry.reader` | イメージの pull |
| Kubernetes の `cloudflared/tunnel-token-reader` | シークレット `cloudflared-tunnel-token-dotto-mini` の `roles/secretmanager.secretAccessor` | トンネルのトークンの取得 |
| GitHub の `fun-dotto/firebase-functions` | リポジトリ `dotto-mini` の `roles/artifactregistry.writer` | イメージの push |

注意点:

- ジョブは Realtime Database のルール上 `my-service-worker` として書き込む。ただしこれはアプリ側の指定であり、SA 自体はデータベース全体を読み書きできる。
- クラスタの管理者はプール内の任意の ServiceAccount を名乗れる。クラスタの管理権限を持つ人は、上の権限をすべて持つとみなす。そのため GitHub Actions 用のプールとは分けている。

## 構築手順

「Mac」は dotto-mini の macOS、「VM」は Lima の中の Ubuntu、「手元」は `gcloud` と `gh` を使える開発者の端末を指す。

### 1. Google Cloud のリソースを作る（手元）

この文書を追加した Pull Request で行う。

1. Pull Request を Ready for review にし、`digger plan` とコメントする。Ready for review にしただけでは、Digger のチェックが成功しても plan は実行されない。
2. コメントで届く 3 件（`foundation-artifact-registry`、`foundation-iam-workload-identity`、`cloudflare`）の plan の結果を確認する。リソースの追加だけで、既存リソースの変更や削除がないこと。
3. Repository secret の `CLOUDFLARE_API_TOKEN` に、Cloudflare Tunnel と Access（アプリケーション・ポリシー）の**編集**権限があることを確認する。読み取りだけだと、plan は通っても apply が失敗する。
4. レビューの承認を得てから、次の順にコメントして apply する。2 つ目は 1 つ目で作るリポジトリに、3 つ目は 2 つ目で作るプールに権限を付けるため、順番を守る。

   ```text
   digger apply -p foundation-artifact-registry
   digger apply -p foundation-iam-workload-identity
   digger apply -p cloudflare
   ```

5. すべての apply が成功したら、Pull Request をマージする。Argo CD は `main` のマニフェストを読むため、手順 7 までに必要。

確認:

```sh
gcloud artifacts repositories describe dotto-mini --location=asia-northeast1 --project=swift2023groupc
gcloud iam service-accounts describe get-dodai-campus-reservations@swift2023groupc.iam.gserviceaccount.com
```

### 2. ログイン情報を読めるようにする（手元）

学内システムのログイン情報は別の Google Cloud プロジェクトの Secret Manager にあり、このリポジトリの Terraform では管理していない。参照先はジョブの `main.py` の `USER_ID_SECRET` と `USER_PASSWORD_SECRET` で確認する。そのプロジェクトの管理者が、2 件それぞれに付与する。

```sh
gcloud secrets add-iam-policy-binding <シークレット名> \
  --project=<シークレットのあるプロジェクト> \
  --member=serviceAccount:get-dodai-campus-reservations@swift2023groupc.iam.gserviceaccount.com \
  --role=roles/secretmanager.secretAccessor
```

### 3. 最初のイメージを push する（手元）

1. 対象年度の計算を確認する。ジョブは 4 月始まりの年度（1〜3 月は前年）を学内システムに送る。学内システムのログイン画面で選ぶ年度と合っていることを確かめ、違う場合は `main.py` の `_academic_year` を直す。
2. 手順 1 が終わってから、`fun-dotto/firebase-functions` のコンテナ化の Pull Request をマージする。
3. GitHub Actions の `get-dodai-campus-reservations` が成功したことを確認する。
4. push されたタグ（コミット SHA）を確認する。

   ```sh
   gcloud artifacts docker tags list \
     asia-northeast1-docker.pkg.dev/swift2023groupc/dotto-mini/get-dodai-campus-reservations
   ```

5. `kubernetes/dotto-mini/get-dodai-campus-reservations/kustomization.yaml` の `newTag` をその SHA に変える Pull Request を作り、マージする。

元の Function は Google Cloud 上に残り、手順 9 まで動き続ける。それまで Function を削除しない。

### 4. VM を作る（Mac）

`limactl autostart` には Lima 2.2 以上が必要。CPU とメモリは Mac mini の搭載量に合わせて調整する。

```sh
brew install lima
limactl --version
limactl create --name=dotto-mini --vm-type=vz --cpus=2 --memory=6 --disk=60 \
  --mount-none --containerd=none template:ubuntu-lts
limactl start dotto-mini
limactl autostart enable --condition=boot dotto-mini
```

`--condition=boot` により、誰もログインしていなくても macOS の起動時に VM が立ち上がる。

VM から学内システムと Cloudflare に届くことを確認する。`<学内システムのログイン URL>` は `main.py` を参照する。

```sh
limactl shell dotto-mini curl -sS -o /dev/null -w '%{http_code} %{remote_ip}\n' <学内システムのログイン URL>
limactl shell dotto-mini bash -c 'timeout 5 bash -c "</dev/tcp/region1.v2.argotunnel.com/7844" && echo ok'
```

cloudflared は外向きの TCP 7844 番を使い、443 番では代用できない。`ok` が出なければ、学内のファイアウォールで `region1.v2.argotunnel.com` と `region2.v2.argotunnel.com` の 7844 番への通信を許可してもらう。届かなくてもダッシュボードが使えないだけで、ジョブは動く。

### 5. k3s を入れる（VM）

k3s は Pod に `10.42.0.0/16`、Service に `10.43.0.0/16` を使う。学内システムや DNS サーバーのアドレスがこの範囲に入る場合は、下の設定に `cluster-cidr` と `service-cidr` を追加して避ける。**構築後は変更できない**ので、先に `ip route` と `resolvectl status` で確認する。

`limactl shell dotto-mini` で VM に入り、実行する。

```sh
sudo mkdir -p /etc/rancher/k3s
sudo tee /etc/rancher/k3s/config.yaml <<'EOF'
disable:
  - traefik
  - servicelb
secrets-encryption: true
write-kubeconfig-mode: "0600"
EOF
curl -sfL https://get.k3s.io | sudo INSTALL_K3S_VERSION=v1.37.4+k3s1 sh -
sudo k3s kubectl get nodes
```

ノードが `Ready` になれば完了。以降の `kubectl` は、VM 内の `sudo k3s kubectl` を指す。

### 6. クラスタを Google Cloud に登録する

1. VM で発行者と公開鍵を取り出す。

   ```sh
   sudo k3s kubectl get --raw /.well-known/openid-configuration
   sudo k3s kubectl get --raw /openid/v1/jwks
   ```

2. `issuer` が `https://kubernetes.default.svc.cluster.local` であることを確認する。違う場合は、次の `issuer_uri` を実際の値に合わせる。
3. 公開鍵を `terraform/google/foundation/iam-workload-identity/dotto-mini-jwks.json` として保存する。公開鍵だけなのでコミットしてよい。`kty`・`n`・`e` などのほかに `d`・`p`・`q` があれば秘密鍵なので、コミットしない。
4. 同じディレクトリの `identity_pool_dotto-mini.tf` に次を追加し、Pull Request を作って `digger apply` する。

   ```hcl
   resource "google_iam_workload_identity_pool_provider" "dotto_mini_kubernetes" {
     workload_identity_pool_id          = google_iam_workload_identity_pool.dotto_mini.workload_identity_pool_id
     workload_identity_pool_provider_id = "kubernetes"
     display_name                       = "Kubernetes"

     attribute_mapping = {
       "google.subject" = "assertion.sub"
     }
     attribute_condition = <<-EOT
       assertion.sub.startsWith("system:serviceaccount:reservations:") ||
       assertion.sub.startsWith("system:serviceaccount:cloudflared:")
     EOT

     oidc {
       issuer_uri = "https://kubernetes.default.svc.cluster.local"
       # 公開鍵のみで秘密情報は含まない。クラスタを作り直したら更新する
       jwks_json = file("${path.module}/dotto-mini-jwks.json")
     }
   }
   ```

別の Namespace のジョブを追加するときは、`attribute_condition` にその Namespace を加える。

### 7. Argo CD を入れる（VM）

最初の 1 回だけ手動で適用する。以降は Argo CD が自分自身も含めて `main` に合わせる。

```sh
sudo k3s kubectl apply --server-side --force-conflicts \
  -k 'https://github.com/fun-dotto/infra//kubernetes/dotto-mini/argocd?ref=main'
sudo k3s kubectl -n argocd wait --for=condition=Available deployment --all --timeout=10m
sudo k3s kubectl apply \
  -f https://raw.githubusercontent.com/fun-dotto/infra/main/kubernetes/dotto-mini/applications/root.yaml
```

`root` が `applications/` の Application をすべて作る。External Secrets Operator と cert-manager の CRD ができるまで、それを使う Application は失敗と再試行を繰り返す。

```sh
sudo k3s kubectl -n argocd get applications
sudo k3s kubectl get externalsecret,certificate -A
sudo k3s kubectl -n cloudflared logs deployment/cloudflared --tail=20
```

すべての Application が `Synced` / `Healthy` に、ExternalSecret と Certificate が `Ready=True` になり、cloudflared のログに `Registered tunnel connection` が出れば完了。

シークレットウィンドウで <https://dotto-mini.fun-dotto.com> を開き、先に Cloudflare Access のログイン画面が出ること、GitHub でログインすると Argo CD のログイン画面に進むことを確認する。

初期パスワード（ユーザー名は `admin`）は次で取得する。ログインしてすぐにパスワードを変え、この Secret は削除する。

```sh
sudo k3s kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d
```

### 8. 動作を確認する（VM）

CronJob は `suspend: true` なので、まだ定期実行されない。まず `DRY_RUN` で、データベースに書き込まずに取得だけを試す。

```sh
kubectl() { sudo k3s kubectl -n reservations "$@"; }

kubectl create job dry-run --from=cronjob/get-dodai-campus-reservations --dry-run=client -o yaml \
  | kubectl set env --local -f - DRY_RUN=true -o yaml \
  | kubectl apply -f -
kubectl logs -f job/dry-run
```

`予約を取得しました` と `DRY_RUN のため書き込みを省略しました` が出れば、イメージの pull、SA の借用、シークレットの取得、学内システムへのアクセスがすべて通っている。件数が学内システムの画面と大きく違わないことも確認する。

| エラー | 確認する場所 |
| --- | --- |
| `ErrImagePull` | ExternalSecret の状態、`newTag`、手順 1 の pull 権限 |
| `Error connecting to the given credential's issuer` | 手順 6 の JWKS と `issuer_uri` |
| `iam.serviceAccounts.getAccessToken` の 403 | SA の `roles/iam.workloadIdentityUser` の付与先 |
| `secretmanager.versions.access` の 403 | 手順 2 |
| `予約 API の応答が JSON ではありません` | ログイン情報、対象年度、学内システムの変更 |
| 接続のタイムアウト | Pod の CIDR の重複（手順 5）、学内の経路 |

### 9. 切り替える

ジョブと元の Function は同じ場所を丸ごと上書きする。並行して動いても壊れないが、切り替え後は片方だけにする。

1. 本番に 1 回書き込む。Realtime Database への書き込みは、ここで初めて確認できる。

   ```sh
   kubectl create job manual-1 --from=cronjob/get-dodai-campus-reservations
   kubectl logs -f job/manual-1
   ```

2. Firebase コンソールで `/map` と `/map_room_schedule` が更新されたこと、アプリで予約が正しく表示されることを確認する。
3. 次の「監視」を用意する。
4. `cronjob.yaml` の `suspend` を `false` にする Pull Request をマージする。
5. 予定時刻（JST の 0 時と、8〜20 時の 2 時間ごと）に自動で成功することを、少なくとも 1 日確認する。
6. 元の Function を削除する（手元）。

   ```sh
   firebase functions:delete getReservationsFromDodaiCampus --region asia-northeast1 --project swift2023groupc
   ```

**切り戻し:** `suspend` を `true` に戻す。Function を削除した後なら、`fun-dotto/firebase-functions` のコンテナ化の Pull Request を revert して再デプロイする。ただし IP 制限で動かない問題も元に戻る。

## ダッシュボードにつながらないとき

| 症状 | 確認する場所 |
| --- | --- |
| Cloudflare の 1033 エラー | cloudflared の Pod とログ、7844 番への通信（手順 4） |
| 502 で、cloudflared のログに `x509` | Certificate `argocd-server` と、`cloudflared` Namespace の ConfigMap `internal-ca` |
| Access のログイン後に 403 | `terraform/cloudflare/dotto-mini.tf` の `aud_tag` と `team_name` |
| cloudflared の Pod が起動しない | ExternalSecret `tunnel-token` と ConfigMap `internal-ca` があるか |

経路が使えない間は、VM で次を実行し、Mac のブラウザで `https://localhost:8080` を開く。証明書は内部 CA のものなので、ブラウザには警告が出る。

```sh
sudo k3s kubectl -n argocd port-forward service/argocd-server 8080:443
```

## 監視

既存の `Job Error (Prd)` アラートは Cloud Run Job だけが対象で、このジョブには効かない。
また、Mac mini やネットワークごと止まるとエラーも送れないため、**「成功が一定時間ない」ことを Google Cloud 側で検知する**必要がある。

次の方針で、切り替えまでに別の Pull Request で実装する。

1. ジョブが成功したときに、Cloud Logging にログを 1 件書く。SA に `roles/logging.logWriter` を追加する。
2. そのログを数えるログベースの指標を Terraform で作る。
3. 10 時間以内に成功が 1 件もなければ `#noti-server-alert` に通知する。最も長い実行間隔は 0 時から 8 時までの 8 時間なので、1 回の失敗と夜間の間隔では鳴りにくく、停止には半日以内に気づける。データが届かない場合も異常とみなす設定にする。
4. CronJob を止めて、実際に通知が届くことを確認する。

## 運用

### ジョブを更新する

1. `fun-dotto/firebase-functions` の変更をマージし、イメージの push を待つ。
2. `newTag` を新しいコミット SHA に変える Pull Request をマージする。数分で Argo CD が反映する。

戻すときは `newTag` を前の SHA に戻す。イメージは少なくとも直近 10 世代が残る。

### マニフェストの変更

`main` へのマージがそのままクラスタへのデプロイになる。クラスタで直接編集しても、Argo CD が `main` の内容に戻す。
障害対応などで一時的に手で変えたいときは、`root` と対象の Application の自動同期を先に止める。

### バージョンを上げる

| 対象 | 方法 |
| --- | --- |
| Argo CD | `argocd/kustomization.yaml` の URL のバージョンを変える |
| External Secrets Operator、cert-manager、trust-manager | `applications/` の各ファイルの `targetRevision` を変える |
| cloudflared | `cloudflared/deployment.yaml` のイメージのタグを変える |
| k3s | VM で `INSTALL_K3S_VERSION` を変えて手順 5 のインストールコマンドを再実行する。マイナーバージョンは 1 つずつ上げる |
| Ubuntu | VM の自動更新に任せ、カーネル更新後は `limactl stop` と `limactl start` で再起動する |

### ジョブを追加する

1. Namespace ごとに `kubernetes/dotto-mini/<ジョブ名>/` を作り、`applications/` に Application を追加する。
2. ジョブ専用の SA を作り、必要な権限だけを付ける。
3. プロバイダの `attribute_condition` と、Artifact Registry の pull 権限に Namespace を加える。

学内からのアクセスが必要なものだけを置く。それ以外は Cloud Run Job を使う。

### クラスタを作り直す

クラスタには復元が必要なデータを置いていないため、バックアップは取らない。手順 4 から 8 をやり直す。
**新しいクラスタでは署名鍵が変わるので、手順 6 の JWKS を必ず更新する。** 更新するまで認証はすべて失敗する。

### 端末の紛失・侵害が疑われるとき

1. プロバイダを無効にする。新しいトークンは発行できなくなるが、発行済みのトークンは最長 1 時間ほど有効なので、SA も無効にする。

   ```sh
   gcloud iam workload-identity-pools providers update-oidc kubernetes \
     --workload-identity-pool=dotto-mini --location=global --project=swift2023groupc --disabled
   gcloud iam service-accounts disable get-dodai-campus-reservations@swift2023groupc.iam.gserviceaccount.com
   ```

2. 学内システムのログイン情報を変更し、Secret Manager に新しいバージョンを登録する。
3. Cloudflare の `dotto-mini` トンネルを作り直してトークンを変える（`terraform apply -replace=cloudflare_zero_trust_tunnel_cloudflared.dotto_mini`）。
4. クラスタを作り直し、JWKS を更新してから、プロバイダと SA を有効に戻す。
