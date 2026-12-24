# dotto-mini（学内の Mac mini）の Kubernetes で動かすジョブのイメージ。
# タグをコミット SHA で固定してデプロイするため、github-actions リポジトリと違いロールバック用に複数世代を残す。
resource "google_artifact_registry_repository" "dotto_mini" {
  cleanup_policies {
    action = "DELETE"

    condition {
      older_than = "2592000s"
      tag_state  = "ANY"
    }

    id = "delete-old"
  }

  cleanup_policies {
    action = "KEEP"
    id     = "keep-recent"

    most_recent_versions {
      keep_count = 10
    }
  }

  description = "Images for jobs running on dotto-mini"
  format      = "DOCKER"

  location      = "asia-northeast1"
  mode          = "STANDARD_REPOSITORY"
  project       = "swift2023groupc"
  repository_id = "dotto-mini"
}
