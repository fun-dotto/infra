# dotto-mini の Kubernetes クラスタ用。クラスタの管理者はプール内の任意の subject を名乗れるため、
# GitHub Actions 用の dotto プールとは分ける。
# プロバイダはクラスタの公開鍵 (JWKS) が必要なため、クラスタの構築後に追加する（docs/dotto-mini.md を参照）。
resource "google_iam_workload_identity_pool" "dotto_mini" {
  workload_identity_pool_id = "dotto-mini"
  display_name              = "dotto-mini"
  description               = "学内の Mac mini 上の Kubernetes クラスタ"
}

locals {
  dotto_mini_subject_prefix = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.dotto_mini.name}/subject/system:serviceaccount"
}
