locals {
  suffix = var.name_suffix == "" ? "" : "-${var.name_suffix}"

  resource_group_name    = "${var.name_prefix}-rg${local.suffix}"
  identity_name          = "${var.name_prefix}-id${local.suffix}"
  subnet_name            = "${var.name_prefix}-snet${local.suffix}"
  nsg_name               = "${var.name_prefix}-nsg${local.suffix}"
  log_analytics_name     = "${var.name_prefix}-log${local.suffix}"
  app_insights_name      = "${var.name_prefix}-appi${local.suffix}"
  service_plan_name      = "${var.name_prefix}-plan${local.suffix}"
  function_app_name      = "${var.name_prefix}-func${local.suffix}"
  storage_account_name   = substr("${replace(var.name_prefix, "-", "")}sa${var.name_suffix}", 0, 24)
  deployment_container   = "app-package"
  app_insights_auth_mode = "Authorization=AAD"

  # The VNet comes from vnet_id (create mode) or from the existing subnet's ID;
  # its region is used for every resource (Flex requires app and VNet in one region).
  vnet_id    = var.subnet.create ? var.subnet.vnet_id : regex("(?i)^(.*)/subnets/[^/]+$", var.subnet.existing_subnet_id)[0]
  vnet_parts = regex("(?i)^/subscriptions/[^/]+/resourceGroups/([^/]+)/providers/Microsoft.Network/virtualNetworks/([^/]+)$", local.vnet_id)
  subnet_id  = var.subnet.create ? azurerm_subnet.this[0].id : var.subnet.existing_subnet_id

  # Route tables to sanity-check for a 0.0.0.0/0 route (only known in create mode).
  route_table_ids = toset(var.subnet.create && var.subnet.route_table_id != null ? [var.subnet.route_table_id] : [])

  # Package: code files plus extra CA certs (PEM block only) under certs/.
  code_files = sort([
    for f in fileset(var.source_dir, "**") : f
    if !strcontains(f, "__pycache__") && !endswith(f, ".pyc")
  ])
  ca_cert_files = {
    for name, pem in var.extra_ca_certs :
    "certs/${name}.pem" => "${regex("-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\\s]+-----END CERTIFICATE-----", pem)}\n"
  }

  # A hash of the package contents: names the zip and triggers a redeploy.
  package_hash = substr(sha256(jsonencode({
    code  = { for f in local.code_files : f => filesha256("${var.source_dir}/${f}") }
    certs = local.ca_cert_files
  })), 0, 12)
  deployment_zip_path = "${path.root}/.terraform/build/${var.name_prefix}-function-${local.package_hash}.zip"
}

data "azurerm_virtual_network" "this" {
  name                = local.vnet_parts[1]
  resource_group_name = local.vnet_parts[0]
}

resource "azurerm_resource_group" "this" {
  name     = local.resource_group_name
  location = data.azurerm_virtual_network.this.location
  tags     = var.tags
}

# ---------------------------------------------------------------------------
# VNet integration subnet (optional): delegated, NSG, existing route table.
# ---------------------------------------------------------------------------
resource "azurerm_subnet" "this" {
  count = var.subnet.create ? 1 : 0

  name                            = local.subnet_name
  resource_group_name             = local.vnet_parts[0]
  virtual_network_name            = local.vnet_parts[1]
  address_prefixes                = [var.subnet.cidr]
  default_outbound_access_enabled = false

  delegation {
    name = "flex-consumption"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_network_security_group" "this" {
  count = var.subnet.create ? 1 : 0

  name                = local.nsg_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags

  security_rule {
    name                       = "deny-all-inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "allow-https-outbound"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "allow-vnet-outbound"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "VirtualNetwork"
  }

  security_rule {
    name                       = "deny-all-outbound"
    priority                   = 4096
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "this" {
  count = var.subnet.create ? 1 : 0

  subnet_id                 = azurerm_subnet.this[0].id
  network_security_group_id = azurerm_network_security_group.this[0].id
}

resource "azurerm_subnet_route_table_association" "this" {
  count = var.subnet.create && var.subnet.route_table_id != null ? 1 : 0

  subnet_id      = azurerm_subnet.this[0].id
  route_table_id = var.subnet.route_table_id
}

# ---------------------------------------------------------------------------
# Identity, storage (identity-only, no shared keys) and monitoring
# ---------------------------------------------------------------------------
resource "azurerm_user_assigned_identity" "this" {
  name                = local.identity_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  tags                = var.tags
}

resource "azurerm_storage_account" "this" {
  name                            = local.storage_account_name
  location                        = azurerm_resource_group.this.location
  resource_group_name             = azurerm_resource_group.this.name
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  tags                            = var.tags
}

resource "azurerm_storage_container" "deployment" {
  name                  = local.deployment_container
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

resource "azurerm_log_analytics_workspace" "this" {
  name                = local.log_analytics_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days
  tags                = var.tags
}

resource "azurerm_application_insights" "this" {
  name                         = local.app_insights_name
  location                     = azurerm_resource_group.this.location
  resource_group_name          = azurerm_resource_group.this.name
  workspace_id                 = azurerm_log_analytics_workspace.this.id
  application_type             = "other"
  local_authentication_enabled = false # ingestion via Entra ID only
  tags                         = var.tags
}

# ---------------------------------------------------------------------------
# Role assignments for the function's identity. Terraform creates them when the
# identity running it may assign roles (create_role_assignments = true, or
# detected when null). Otherwise it reads the existing assignments and stops
# before creating the function app if any is missing, printing the az commands
# an Owner can run.
# ---------------------------------------------------------------------------
locals {
  # Built-in role definition IDs (the same in every tenant).
  role_ids = {
    "Owner"                                   = "8e3af657-a8ff-443c-a75c-2fe8c4bcb635"
    "User Access Administrator"               = "18d7d88d-d35e-4fb5-a5c3-7773c20a72d9"
    "Role Based Access Control Administrator" = "f58310d9-a9f6-439a-9e8d-f62e7b41a168"
    "Storage Blob Data Owner"                 = "b7e6dc6d-f1e8-4753-8033-0f276bb0955b"
    "Storage Table Data Contributor"          = "0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3"
    "Monitoring Metrics Publisher"            = "3913510d-42f4-4e42-8a64-420c390055eb"
  }
  role_assigner_ids = [for r in ["Owner", "User Access Administrator", "Role Based Access Control Administrator"] : local.role_ids[r]]

  # role name => target resource key
  identity_roles = {
    "Storage Blob Data Owner"        = "storage"
    "Storage Table Data Contributor" = "storage"
    "Monitoring Metrics Publisher"   = "app_insights"
  }
  identity_role_scopes = {
    storage      = azurerm_storage_account.this.id
    app_insights = azurerm_application_insights.this.id
  }

  # The module creates its resource group, so only an assignment at the
  # subscription or above (management group, root) can cover it.
  subscription_scope = lower("/subscriptions/${data.azurerm_client_config.current.subscription_id}")
  deployer_can_assign_roles = var.create_role_assignments != null ? var.create_role_assignments : anytrue([
    for ra in data.azurerm_role_assignments.deployer[0].role_assignments :
    contains(local.role_assigner_ids, lower(regex("[^/]+$", ra.role_definition_id))) && (
      lower(trimsuffix(ra.role_assignment_scope, "/")) == local.subscription_scope ||
      startswith(lower(ra.role_assignment_scope), "/providers/microsoft.management/") ||
      ra.role_assignment_scope == "/"
    )
  ])

  # Verify mode: roles the identity lacks at (or above) each target scope.
  missing_identity_roles = local.deployer_can_assign_roles ? [] : [
    for role, target in local.identity_roles : role
    if !anytrue([
      for ra in try(data.azurerm_role_assignments.identity[target].role_assignments, []) :
      lower(regex("[^/]+$", ra.role_definition_id)) == local.role_ids[role]
    ])
  ]
  missing_identity_role_commands = [
    for role in local.missing_identity_roles :
    "az role assignment create --assignee-object-id ${azurerm_user_assigned_identity.this.principal_id} --assignee-principal-type ServicePrincipal --role \"${role}\" --scope ${local.identity_role_scopes[local.identity_roles[role]]}"
  ]
}

data "azurerm_client_config" "current" {}

# The deployer's own role assignments (auto-detect mode only).
data "azurerm_role_assignments" "deployer" {
  count = var.create_role_assignments == null ? 1 : 0

  scope        = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
  principal_id = data.azurerm_client_config.current.object_id
}

resource "azurerm_role_assignment" "storage" {
  for_each = local.deployer_can_assign_roles ? toset(["Storage Blob Data Owner", "Storage Table Data Contributor"]) : toset([])

  scope                = azurerm_storage_account.this.id
  role_definition_name = each.value
  principal_id         = azurerm_user_assigned_identity.this.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "app_insights" {
  count = local.deployer_can_assign_roles ? 1 : 0

  scope                = azurerm_application_insights.this.id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_user_assigned_identity.this.principal_id
  principal_type       = "ServicePrincipal"
}

moved {
  from = azurerm_role_assignment.app_insights
  to   = azurerm_role_assignment.app_insights[0]
}

# Verify mode: the identity's assignments at each target scope, inherited ones included.
data "azurerm_role_assignments" "identity" {
  for_each = local.deployer_can_assign_roles ? {} : local.identity_role_scopes

  scope        = each.value
  principal_id = azurerm_user_assigned_identity.this.principal_id
}

# ---------------------------------------------------------------------------
# Function app (Flex Consumption): VNet-integrated egress, no public inbound
# ---------------------------------------------------------------------------
data "archive_file" "code" {
  type        = "zip"
  output_path = local.deployment_zip_path

  dynamic "source" {
    for_each = local.code_files
    content {
      filename = source.value
      content  = file("${var.source_dir}/${source.value}")
    }
  }

  dynamic "source" {
    for_each = local.ca_cert_files
    content {
      filename = source.key
      content  = source.value
    }
  }
}

resource "azurerm_service_plan" "this" {
  name                = local.service_plan_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  os_type             = "Linux"
  sku_name            = "FC1"
  tags                = var.tags
}

resource "azurerm_function_app_flex_consumption" "this" {
  name                = local.function_app_name
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.this.id

  runtime_name           = "python"
  runtime_version        = var.python_version
  instance_memory_in_mb  = var.instance_memory_mb
  maximum_instance_count = var.maximum_instance_count

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.this.primary_blob_endpoint}${azurerm_storage_container.deployment.name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.this.id

  # All outbound traffic leaves through the integration subnet (always on for Flex).
  virtual_network_subnet_id = local.subnet_id
  https_only                = true

  # Code is published with OneDeploy (terraform_data.deploy below) using an
  # Entra token, so basic-auth publishing credentials stay off.
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.this.id]
  }

  app_settings = merge(var.app_settings, {
    # azurerm always injects an AzureWebJobsStorage connection string built from
    # storage_access_key (empty here), which the host prefers over the identity
    # settings below. An explicit empty value overrides it. The provider hides
    # this key from state, so plans always show it as an in-place change.
    AzureWebJobsStorage = ""

    AzureWebJobsStorage__accountName          = azurerm_storage_account.this.name
    AzureWebJobsStorage__credential           = "managedidentity"
    AzureWebJobsStorage__clientId             = azurerm_user_assigned_identity.this.client_id
    APPLICATIONINSIGHTS_AUTHENTICATION_STRING = "ClientId=${azurerm_user_assigned_identity.this.client_id};${local.app_insights_auth_mode}"
    TIMER_SCHEDULE                            = var.timer_schedule
  })

  site_config {
    application_insights_connection_string = azurerm_application_insights.this.connection_string
    minimum_tls_version                    = "1.2"
    scm_minimum_tls_version                = "1.2"

    # App endpoint: no allow rules, default deny -> no public inbound.
    ip_restriction_default_action = "Deny"

    # Kudu (deployment) endpoint: only the deployer.
    scm_use_main_ip_restriction       = false
    scm_ip_restriction_default_action = "Deny"

    dynamic "scm_ip_restriction" {
      for_each = var.deployer_ip_cidrs
      content {
        name       = "deployer-${scm_ip_restriction.key}"
        action     = "Allow"
        priority   = 100 + scm_ip_restriction.key
        ip_address = scm_ip_restriction.value
      }
    }
  }

  tags = var.tags

  lifecycle {
    # Azure adds this tag to link the app to its App Insights resource.
    ignore_changes = [tags["hidden-link: /app-insights-resource-id"]]

    precondition {
      condition     = length(local.missing_identity_roles) == 0
      error_message = <<-EOT
        The function's identity is missing role assignments, and the identity running Terraform can't create them (create_role_assignments = ${var.create_role_assignments == null ? "null, auto-detected: no Owner, User Access Administrator or Role Based Access Control Administrator at subscription scope" : "false"}).
        Missing: ${join(", ", local.missing_identity_roles)}
        Ask an Owner to run the following, then apply again:
        ${join("\n", local.missing_identity_role_commands)}
      EOT
    }
  }

  depends_on = [
    azurerm_role_assignment.storage,
    azurerm_role_assignment.app_insights,
    azurerm_subnet_network_security_group_association.this,
    azurerm_subnet_route_table_association.this,
  ]
}

# ---------------------------------------------------------------------------
# Code deployment. Flex Consumption has no Kudu /api/zipdeploy (which the
# provider's zip_deploy_file uses), so the package is published with OneDeploy
# through the az CLI whenever its contents or the app change. Extra CA certs
# are appended to the CLI's trust bundle for TLS-inspecting proxies.
# ---------------------------------------------------------------------------
resource "terraform_data" "deploy" {
  count = var.deploy_package ? 1 : 0

  triggers_replace = {
    function_app_id = azurerm_function_app_flex_consumption.this.id
    package_hash    = local.package_hash
  }

  provisioner "local-exec" {
    interpreter = ["/bin/sh", "-c"]
    command     = <<-EOT
      set -eu
      if [ -n "$EXTRA_CA_PEM" ]; then
        BUNDLE="$(mktemp)"
        trap 'rm -f "$BUNDLE"' EXIT
        for f in "$${REQUESTS_CA_BUNDLE:-}" /etc/ssl/cert.pem /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt; do
          if [ -n "$f" ] && [ -f "$f" ]; then cat "$f" > "$BUNDLE"; break; fi
        done
        printf '%s\n' "$EXTRA_CA_PEM" >> "$BUNDLE"
        export REQUESTS_CA_BUNDLE="$BUNDLE"
      fi
      az functionapp deployment source config-zip \
        --subscription "$SUBSCRIPTION_ID" -g "$RESOURCE_GROUP" -n "$FUNCTION_APP" \
        --src "$PACKAGE" --only-show-errors --output none
    EOT
    environment = {
      SUBSCRIPTION_ID = split("/", azurerm_resource_group.this.id)[2]
      RESOURCE_GROUP  = azurerm_resource_group.this.name
      FUNCTION_APP    = azurerm_function_app_flex_consumption.this.name
      PACKAGE         = abspath(data.archive_file.code.output_path)
      EXTRA_CA_PEM    = join("", values(local.ca_cert_files))
    }
  }
}

# ---------------------------------------------------------------------------
# Warn (never fail) if the given route table has no default route to a
# firewall/NVA or gateway.
# ---------------------------------------------------------------------------
data "azurerm_route_table" "egress" {
  for_each = local.route_table_ids

  name                = regex("(?i)/routeTables/([^/]+)$", each.value)[0]
  resource_group_name = regex("(?i)/resourceGroups/([^/]+)/", each.value)[0]
}

check "egress_default_route" {
  assert {
    condition = alltrue([
      for rt in data.azurerm_route_table.egress : anytrue([
        for r in rt.route : r.address_prefix == "0.0.0.0/0" && contains(["VirtualAppliance", "VirtualNetworkGateway"], r.next_hop_type)
      ])
    ])
    error_message = "subnet.route_table_id has no 0.0.0.0/0 route to a VirtualAppliance or VirtualNetworkGateway; egress would not go through the firewall."
  }
}
