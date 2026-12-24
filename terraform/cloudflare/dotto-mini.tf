# 学内の Mac mini (dotto-mini) の Kubernetes クラスタで動く Argo CD のダッシュボードを、Access をかけて公開する。
# クラスタ側の cloudflared は kubernetes/dotto-mini/cloudflared で管理する。

locals {
  dotto_mini_hostname = "dotto-mini.${var.cloudflare_zone_name}"
}

resource "cloudflare_zero_trust_access_application" "dotto_mini" {
  account_id = data.cloudflare_zone.default.account.id
  name       = "dotto-mini Argo CD"
  type       = "self_hosted"

  destinations = [
    {
      type = "public"
      uri  = local.dotto_mini_hostname
    },
  ]

  app_launcher_visible = true
  session_duration     = "24h"

  policies = [
    {
      id         = cloudflare_zero_trust_access_policy.github_members.id
      precedence = 1
    },
  ]
}

# Cloud Run 用の dotto トンネルのトークンを学内の端末に置かないよう、トンネルを分ける
resource "cloudflare_zero_trust_tunnel_cloudflared" "dotto_mini" {
  account_id = data.cloudflare_zone.default.account.id
  name       = "dotto-mini"
  config_src = "cloudflare"
}

resource "cloudflare_zero_trust_tunnel_cloudflared_config" "dotto_mini" {
  account_id = data.cloudflare_zone.default.account.id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.dotto_mini.id

  config = {
    ingress = [
      {
        hostname = local.dotto_mini_hostname
        service  = "https://argocd-server.argocd.svc.cluster.local:443"
        origin_request = {
          # クラスタ内の CA で発行した証明書を検証する
          origin_server_name = "argocd-server.argocd.svc.cluster.local"
          ca_pool            = "/etc/internal-ca/ca.crt"
          # Access を通った通信だけを受け付ける
          access = {
            required  = true
            team_name = trimsuffix(cloudflare_zero_trust_organization.default.auth_domain, ".cloudflareaccess.com")
            aud_tag   = [cloudflare_zero_trust_access_application.dotto_mini.aud]
          }
        }
      },
      {
        service = "http_status:404"
      },
    ]
  }
}

resource "cloudflare_dns_record" "dotto_mini" {
  zone_id = data.cloudflare_zone.default.id
  name    = local.dotto_mini_hostname
  type    = "CNAME"
  content = "${cloudflare_zero_trust_tunnel_cloudflared.dotto_mini.id}.cfargotunnel.com"
  proxied = true
  ttl     = 1

  # 経路を先に作ると Access なしで公開されるため、Access アプリケーションの作成を待つ
  depends_on = [cloudflare_zero_trust_access_application.dotto_mini]
}

data "cloudflare_zero_trust_tunnel_cloudflared_token" "dotto_mini" {
  account_id = data.cloudflare_zone.default.account.id
  tunnel_id  = cloudflare_zero_trust_tunnel_cloudflared.dotto_mini.id
}

# クラスタの External Secrets Operator が読み取る
resource "google_secret_manager_secret" "dotto_mini_tunnel_token" {
  secret_id = "cloudflared-tunnel-token-dotto-mini"

  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "dotto_mini_tunnel_token" {
  secret      = google_secret_manager_secret.dotto_mini_tunnel_token.id
  secret_data = data.cloudflare_zero_trust_tunnel_cloudflared_token.dotto_mini.token
}

# 連携プールは terraform/google/foundation/iam-workload-identity で管理しており、先に apply しておく必要がある
resource "google_secret_manager_secret_iam_member" "dotto_mini_tunnel_token" {
  secret_id = google_secret_manager_secret.dotto_mini_tunnel_token.id
  role      = "roles/secretmanager.secretAccessor"
  member    = "principal://iam.googleapis.com/projects/${data.google_project.default.number}/locations/global/workloadIdentityPools/dotto-mini/subject/system:serviceaccount:cloudflared:tunnel-token-reader"
}
