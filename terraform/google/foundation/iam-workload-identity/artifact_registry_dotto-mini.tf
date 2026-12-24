# Artifact Registry の dotto-mini リポジトリへの権限。
# リポジトリは terraform/google/foundation/artifact-registry で管理しており、先に apply しておく必要がある。
locals {
  dotto_mini_artifact_registry_members = {
    # fun-dotto/firebase-functions の GitHub Actions がイメージを push する
    push = {
      role   = "roles/artifactregistry.writer"
      member = "principal://iam.googleapis.com/${google_iam_workload_identity_pool.dotto.name}/subject/${var.owner}/firebase-functions"
    }
    # クラスタがイメージを pull するためのトークンを発行する
    pull = {
      role   = "roles/artifactregistry.reader"
      member = "${local.dotto_mini_subject_prefix}:reservations:artifact-registry-reader"
    }
  }
}

resource "google_artifact_registry_repository_iam_member" "dotto_mini" {
  for_each = local.dotto_mini_artifact_registry_members

  project    = var.google_cloud_project_id
  location   = var.google_cloud_region
  repository = "dotto-mini"
  role       = each.value.role
  member     = each.value.member
}
