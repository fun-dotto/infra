# Organization 全体の GitHub Actions Variable
locals {
  organization_variables = {
    DOTTO_APPLE_CERTIFICATES_USER_APP_CLIENT_ID       = "Iv23liBHAfAKmd9zQtsZ"
    DOTTO_APPLE_CERTIFICATES_USER_APP_INSTALLATION_ID = "141099981"
    DOTTO_APP_DEPENDENCIES_RESOLVER_APP_CLIENT_ID     = "Iv23likwbXQtTq3u9zBV"
    DOTTO_GITHUB_MANAGER_APP_CLIENT_ID                = "Iv23liu5zZnSrzUDdtld"
    DOTTO_GITHUB_MANAGER_APP_INSTALLATION_ID          = "178102578"
    DOTTO_PROTO_UPDATER_APP_CLIENT_ID                 = "Iv23liV8BUa9y1WfLCg1"
    DOTTO_PROTO_UPDATER_APP_INSTALLATION_ID           = "111014064"
    DOTTO_RELEASE_MANAGER_APP_CLIENT_ID               = "Iv23liON7hPnuP4B2bkX"
  }
}

resource "github_actions_organization_variable" "this" {
  for_each = local.organization_variables

  variable_name = each.key
  value         = each.value
  visibility    = "all"
}
