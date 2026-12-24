# dotto-mini で動かす get-dodai-campus-reservations の専用 SA。
# Realtime Database は Workload Identity 連携のトークンを直接受け付けるか文書化されていないため、SA を借用する。
resource "google_service_account" "get_dodai_campus_reservations" {
  account_id   = "get-dodai-campus-reservations"
  display_name = "Get Dodai Campus Reservations Job"
  description  = "dotto-mini で動かす施設予約取得ジョブの専用 SA"
}

resource "google_project_iam_member" "get_dodai_campus_reservations" {
  for_each = toset([
    "roles/firebasedatabase.admin", # Realtime Database への書き込み
  ])

  project = var.google_cloud_project_id
  role    = each.value
  member  = "serviceAccount:${google_service_account.get_dodai_campus_reservations.email}"
}

resource "google_service_account_iam_member" "get_dodai_campus_reservations_workload_identity_user" {
  service_account_id = google_service_account.get_dodai_campus_reservations.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "${local.dotto_mini_subject_prefix}:reservations:get-dodai-campus-reservations"
}
