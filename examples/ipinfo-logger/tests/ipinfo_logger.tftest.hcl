# Offline tests: mocked azurerm, real random and archive providers.

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = {
      subscription_id = "00000000-0000-0000-0000-000000000000"
      object_id       = "33333333-3333-3333-3333-333333333333"
    }
  }

  # Default: the deployer is Owner at subscription scope, so roles are created.
  mock_data "azurerm_role_assignments" {
    defaults = {
      role_assignments = [{
        role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/8e3af657-a8ff-443c-a75c-2fe8c4bcb635"
        role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000"
      }]
    }
  }

  mock_data "azurerm_virtual_network" {
    defaults = {
      location = "eastus2"
    }
  }

  mock_data "azurerm_route_table" {
    defaults = {
      route = [{
        name                   = "default-to-firewall"
        address_prefix         = "0.0.0.0/0"
        next_hop_type          = "VirtualAppliance"
        next_hop_in_ip_address = "10.0.0.4"
      }]
    }
  }

  mock_resource "azurerm_storage_account" {
    defaults = {
      id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Storage/storageAccounts/mocksa"
      primary_blob_endpoint = "https://mocksa.blob.core.windows.net/"
    }
  }

  mock_resource "azurerm_resource_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock"
    }
  }

  mock_resource "azurerm_network_security_group" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Network/networkSecurityGroups/ipinfo-nsg-mock"
    }
  }

  mock_resource "azurerm_log_analytics_workspace" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.OperationalInsights/workspaces/ipinfo-log-mock"
    }
  }

  mock_resource "azurerm_application_insights" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Insights/components/ipinfo-appi-mock"
    }
  }

  mock_resource "azurerm_service_plan" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Web/serverFarms/ipinfo-plan-mock"
    }
  }

  mock_resource "azurerm_function_app_flex_consumption" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Web/sites/ipinfo-func-mock"
    }
  }

  mock_resource "azurerm_user_assigned_identity" {
    defaults = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.ManagedIdentity/userAssignedIdentities/ipinfo-id-mock"
      principal_id = "11111111-1111-1111-1111-111111111111"
      client_id    = "22222222-2222-2222-2222-222222222222"
    }
  }

  mock_resource "azurerm_subnet" {
    defaults = {
      id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke/subnets/ipinfo-snet-mock"
    }
  }
}

variables {
  vnet_id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke"
  subnet_cidr       = "10.10.5.0/27"
  route_table_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/routeTables/rt-to-firewall"
  deployer_ip_cidrs = ["203.0.113.10/32"]

  # Never shell out to the az CLI from tests; module_deploy_package covers it.
  deploy_package = false

  # Default for runs that target the module directly.
  subnet = {
    vnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke"
    cidr    = "10.10.5.0/27"
  }
}

run "example_naming" {
  command = apply

  assert {
    condition     = can(regex("^[a-z0-9]{8}$", random_string.suffix.result))
    error_message = "Suffix must be 8 lowercase alphanumeric characters."
  }

  assert {
    condition     = output.function_app_name == "ipinfo-func-${random_string.suffix.result}"
    error_message = "Unexpected function app name: ${output.function_app_name}"
  }

  assert {
    condition     = output.resource_group_name == "ipinfo-rg-${random_string.suffix.result}"
    error_message = "Unexpected resource group name: ${output.resource_group_name}"
  }

  assert {
    condition     = output.storage_account_name == "ipinfosa${random_string.suffix.result}" && can(regex("^[a-z0-9]{3,24}$", output.storage_account_name))
    error_message = "Storage account name must be <prefix>sa<suffix>, 3-24 lowercase alphanumerics: ${output.storage_account_name}"
  }

  assert {
    condition     = output.location == "eastus2"
    error_message = "Location must come from the VNet."
  }

  assert {
    condition     = endswith(output.deployment_zip_path, ".zip") && can(regex("ipinfo-function-[0-9a-f]{12}\\.zip$", output.deployment_zip_path))
    error_message = "Package path must carry the content hash."
  }
}

run "module_create_subnet" {
  command = apply

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix       = "ipinfo"
    name_suffix       = "k3x9m2qa"
    source_dir        = "./src"
    deployer_ip_cidrs = ["203.0.113.10/32", "198.51.100.0/28"]
    app_settings      = { TARGET_URL = "https://ipinfo.io/json" }
    extra_ca_certs    = { "zscaler-root-ca" = file("./certs/zscaler-root-ca.crt") }
    subnet = {
      vnet_id        = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke"
      cidr           = "10.10.5.0/27"
      route_table_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/routeTables/rt-to-firewall"
    }
  }

  # Naming
  assert {
    condition = (
      azurerm_resource_group.this.name == "ipinfo-rg-k3x9m2qa" &&
      azurerm_user_assigned_identity.this.name == "ipinfo-id-k3x9m2qa" &&
      azurerm_subnet.this[0].name == "ipinfo-snet-k3x9m2qa" &&
      azurerm_network_security_group.this[0].name == "ipinfo-nsg-k3x9m2qa" &&
      azurerm_log_analytics_workspace.this.name == "ipinfo-log-k3x9m2qa" &&
      azurerm_application_insights.this.name == "ipinfo-appi-k3x9m2qa" &&
      azurerm_service_plan.this.name == "ipinfo-plan-k3x9m2qa" &&
      azurerm_function_app_flex_consumption.this.name == "ipinfo-func-k3x9m2qa" &&
      azurerm_storage_account.this.name == "ipinfosak3x9m2qa"
    )
    error_message = "A resource does not follow <prefix>-<res>-<suffix>."
  }

  # Subnet created in the existing VNet, delegated, NSG and route table attached
  assert {
    condition = (
      length(azurerm_subnet.this) == 1 &&
      azurerm_subnet.this[0].virtual_network_name == "vnet-spoke" &&
      azurerm_subnet.this[0].resource_group_name == "rg-network" &&
      azurerm_subnet.this[0].address_prefixes[0] == "10.10.5.0/27" &&
      azurerm_subnet.this[0].delegation[0].service_delegation[0].name == "Microsoft.App/environments" &&
      azurerm_subnet.this[0].default_outbound_access_enabled == false
    )
    error_message = "Subnet must be created in the VNet, /27, delegated to Microsoft.App/environments, without default outbound access."
  }

  assert {
    condition     = length(azurerm_subnet_network_security_group_association.this) == 1 && length(azurerm_subnet_route_table_association.this) == 1
    error_message = "Create mode must associate the NSG and the route table."
  }

  assert {
    condition     = azurerm_subnet_route_table_association.this[0].route_table_id == var.subnet.route_table_id
    error_message = "The given route table must be associated."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this.virtual_network_subnet_id == azurerm_subnet.this[0].id
    error_message = "The function must be integrated with the created subnet."
  }

  # NSG: deny all inbound, 443 + intra-VNet outbound only
  assert {
    condition = (
      length([for r in azurerm_network_security_group.this[0].security_rule : r if r.direction == "Inbound" && r.access == "Allow"]) == 0 &&
      length([for r in azurerm_network_security_group.this[0].security_rule : r if r.direction == "Outbound" && r.access == "Allow" && r.destination_address_prefix == "*" && r.destination_port_range != "443"]) == 0
    )
    error_message = "NSG must allow no inbound and only TCP 443 outbound beyond the VNet."
  }

  # No public inbound; Kudu only from the deployer
  assert {
    condition = (
      azurerm_function_app_flex_consumption.this.site_config[0].ip_restriction_default_action == "Deny" &&
      length(azurerm_function_app_flex_consumption.this.site_config[0].ip_restriction) == 0 &&
      azurerm_function_app_flex_consumption.this.site_config[0].scm_ip_restriction_default_action == "Deny" &&
      azurerm_function_app_flex_consumption.this.site_config[0].scm_use_main_ip_restriction == false
    )
    error_message = "App endpoint must deny all inbound; Kudu must deny by default."
  }

  assert {
    condition     = toset([for r in azurerm_function_app_flex_consumption.this.site_config[0].scm_ip_restriction : r.ip_address if r.action == "Allow"]) == toset(["203.0.113.10/32", "198.51.100.0/28"])
    error_message = "Kudu must allow exactly deployer_ip_cidrs."
  }

  # Identity-only storage and monitoring
  assert {
    condition = (
      azurerm_storage_account.this.shared_access_key_enabled == false &&
      azurerm_storage_account.this.allow_nested_items_to_be_public == false &&
      azurerm_application_insights.this.local_authentication_enabled == false
    )
    error_message = "Storage shared keys and App Insights local auth must be disabled."
  }

  assert {
    condition = (
      azurerm_function_app_flex_consumption.this.storage_authentication_type == "UserAssignedIdentity" &&
      azurerm_function_app_flex_consumption.this.storage_user_assigned_identity_id == azurerm_user_assigned_identity.this.id &&
      azurerm_function_app_flex_consumption.this.storage_container_endpoint == "https://mocksa.blob.core.windows.net/app-package"
    )
    error_message = "Deployment storage must use the user-assigned identity and the app-package container."
  }

  assert {
    condition     = toset([for r in azurerm_role_assignment.storage : r.role_definition_name]) == toset(["Storage Blob Data Owner", "Storage Table Data Contributor"]) && azurerm_role_assignment.app_insights[0].role_definition_name == "Monitoring Metrics Publisher" && output.role_assignments_managed == true
    error_message = "Identity must get blob owner, table contributor and metrics publisher."
  }

  assert {
    condition = (
      azurerm_function_app_flex_consumption.this.app_settings["AzureWebJobsStorage"] == "" &&
      azurerm_function_app_flex_consumption.this.app_settings["AzureWebJobsStorage__accountName"] == "ipinfosak3x9m2qa" &&
      azurerm_function_app_flex_consumption.this.app_settings["AzureWebJobsStorage__credential"] == "managedidentity" &&
      azurerm_function_app_flex_consumption.this.app_settings["AzureWebJobsStorage__clientId"] == "22222222-2222-2222-2222-222222222222" &&
      azurerm_function_app_flex_consumption.this.app_settings["TIMER_SCHEDULE"] == "0 */5 * * * *" &&
      azurerm_function_app_flex_consumption.this.app_settings["TARGET_URL"] == "https://ipinfo.io/json" &&
      azurerm_function_app_flex_consumption.this.app_settings["APPLICATIONINSIGHTS_AUTHENTICATION_STRING"] == "ClientId=22222222-2222-2222-2222-222222222222;Authorization=AAD"
    )
    error_message = "App settings for identity storage, App Insights, timer and target are wrong."
  }

  assert {
    condition = (
      azurerm_function_app_flex_consumption.this.runtime_name == "python" &&
      azurerm_function_app_flex_consumption.this.runtime_version == "3.12" &&
      azurerm_function_app_flex_consumption.this.instance_memory_in_mb == 512 &&
      azurerm_function_app_flex_consumption.this.maximum_instance_count == 1 &&
      azurerm_function_app_flex_consumption.this.https_only == true &&
      azurerm_service_plan.this.sku_name == "FC1"
    )
    error_message = "Runtime, sizing or plan SKU is wrong."
  }

  # Package: code + bare PEM cert
  assert {
    condition     = toset([for s in data.archive_file.code.source : s.filename]) == toset(["function_app.py", "host.json", "tls_inspection.py", "trust_store.py", "certs/zscaler-root-ca.pem"])
    error_message = "The zip must hold the code plus certs/zscaler-root-ca.pem."
  }

  assert {
    condition = alltrue([
      for s in data.archive_file.code.source :
      startswith(s.content, "-----BEGIN CERTIFICATE-----") && endswith(s.content, "-----END CERTIFICATE-----\n")
      if s.filename == "certs/zscaler-root-ca.pem"
    ])
    error_message = "Packaged cert must be the bare PEM block."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this.webdeploy_publish_basic_authentication_enabled == false
    error_message = "Basic-auth publishing must be off: OneDeploy uses Entra auth."
  }

  assert {
    condition     = length(terraform_data.deploy) == 0
    error_message = "deploy_package = false must skip the OneDeploy step."
  }

  assert {
    condition     = azurerm_resource_group.this.location == "eastus2" && azurerm_function_app_flex_consumption.this.location == "eastus2"
    error_message = "Resources must be in the VNet's region."
  }
}

run "module_deploy_package" {
  command = plan

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix    = "ipinfo"
    name_suffix    = "abcd1234"
    source_dir     = "./src"
    deploy_package = true
  }

  assert {
    condition     = length(terraform_data.deploy) == 1
    error_message = "deploy_package = true must create the OneDeploy step."
  }
}

run "auto_detect_without_assigner_role" {
  command = plan

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix = "ipinfo"
    name_suffix = "abcd1234"
    source_dir  = "./src"
  }

  # Contributor at subscription scope and Owner on some other resource group:
  # neither lets the deployer assign roles on the module's new resource group.
  override_data {
    target = data.azurerm_role_assignments.deployer
    values = {
      role_assignments = [
        {
          role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/b24988ac-6180-42a0-ab88-20f7382dd24c"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000"
        },
        {
          role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/8e3af657-a8ff-443c-a75c-2fe8c4bcb635"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-other"
        },
      ]
    }
  }

  assert {
    condition     = output.role_assignments_managed == false && length(azurerm_role_assignment.storage) == 0 && length(azurerm_role_assignment.app_insights) == 0
    error_message = "Without an assigner role at subscription scope, no role assignments may be created."
  }
}

run "auto_detect_management_group_assigner" {
  command = plan

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix = "ipinfo"
    name_suffix = "abcd1234"
    source_dir  = "./src"
  }

  override_data {
    target = data.azurerm_role_assignments.deployer
    values = {
      role_assignments = [{
        role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/f58310d9-a9f6-439a-9e8d-f62e7b41a168"
        role_assignment_scope = "/providers/Microsoft.Management/managementGroups/mg-root"
      }]
    }
  }

  assert {
    condition     = output.role_assignments_managed == true && length(azurerm_role_assignment.storage) == 2 && length(azurerm_role_assignment.app_insights) == 1
    error_message = "RBAC Administrator at a management group must let Terraform create the role assignments."
  }
}

run "verify_mode_roles_present" {
  command = apply

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix             = "ipinfo"
    name_suffix             = "abcd1234"
    source_dir              = "./src"
    create_role_assignments = false
  }

  # All three roles found; Monitoring Metrics Publisher inherited from the resource group.
  override_data {
    target = data.azurerm_role_assignments.identity
    values = {
      role_assignments = [
        {
          role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/b7e6dc6d-f1e8-4753-8033-0f276bb0955b"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Storage/storageAccounts/mocksa"
        },
        {
          role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/0a9a7e1f-b9d0-4cc4-a60d-0319b160aaa3"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Storage/storageAccounts/mocksa"
        },
        {
          role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/3913510d-42f4-4e42-8a64-420c390055eb"
          role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock"
        },
      ]
    }
  }

  assert {
    condition     = output.role_assignments_managed == false && length(azurerm_role_assignment.storage) == 0 && length(azurerm_role_assignment.app_insights) == 0 && length(data.azurerm_role_assignments.deployer) == 0
    error_message = "create_role_assignments = false must skip detection and creation."
  }

  assert {
    condition     = length(local.missing_identity_roles) == 0 && azurerm_function_app_flex_consumption.this.id != null
    error_message = "With all roles present the function app must be created."
  }
}

run "verify_mode_roles_missing" {
  command = plan

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix             = "ipinfo"
    name_suffix             = "abcd1234"
    source_dir              = "./src"
    create_role_assignments = false
  }

  # Known identity IDs make the check run at plan time.
  override_resource {
    target = azurerm_user_assigned_identity.this
    values = {
      id           = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.ManagedIdentity/userAssignedIdentities/ipinfo-id-mock"
      principal_id = "11111111-1111-1111-1111-111111111111"
      client_id    = "22222222-2222-2222-2222-222222222222"
    }
  }

  override_data {
    target = data.azurerm_role_assignments.identity
    values = {
      role_assignments = [{
        role_definition_id    = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/b7e6dc6d-f1e8-4753-8033-0f276bb0955b"
        role_assignment_scope = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/ipinfo-rg-mock/providers/Microsoft.Storage/storageAccounts/mocksa"
      }]
    }
  }

  expect_failures = [azurerm_function_app_flex_consumption.this]
}

run "module_existing_subnet" {
  command = apply

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet = {
      create             = false
      existing_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke/subnets/snet-func"
    }
  }

  assert {
    condition = (
      length(azurerm_subnet.this) == 0 &&
      length(azurerm_network_security_group.this) == 0 &&
      length(azurerm_subnet_network_security_group_association.this) == 0 &&
      length(azurerm_subnet_route_table_association.this) == 0
    )
    error_message = "Existing-subnet mode must not create subnet, NSG or associations."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this.virtual_network_subnet_id == var.subnet.existing_subnet_id
    error_message = "The function must use the existing subnet."
  }

  assert {
    condition     = output.vnet_id == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke"
    error_message = "VNet must be derived from the existing subnet ID."
  }

  assert {
    condition     = azurerm_function_app_flex_consumption.this.name == "ipinfo-func" && azurerm_storage_account.this.name == "ipinfosa"
    error_message = "Empty suffix must not leave trailing hyphens."
  }

  assert {
    condition     = toset([for s in data.archive_file.code.source : s.filename]) == toset(["function_app.py", "host.json", "tls_inspection.py", "trust_store.py"])
    error_message = "Without extra CAs the zip must hold only the code."
  }
}

run "module_create_without_route_table" {
  command = plan

  module {
    source = "../../modules/flex-function-vnet"
  }

  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet = {
      vnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke"
      cidr    = "10.10.6.0/26"
    }
  }

  assert {
    condition     = length(azurerm_subnet.this) == 1 && length(azurerm_subnet_route_table_association.this) == 0
    error_message = "Without route_table_id no route table association is created."
  }
}

run "example_existing_subnet_toggle" {
  command = plan

  variables {
    create_subnet      = false
    existing_subnet_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-network/providers/Microsoft.Network/virtualNetworks/vnet-spoke/subnets/snet-func"
  }

  assert {
    condition     = output.subnet_id == var.existing_subnet_id
    error_message = "create_subnet = false must pass the existing subnet through (and ignore vnet_id/subnet_cidr)."
  }
}

# --- Validation failures -----------------------------------------------------

run "rejects_create_without_cidr" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet      = { vnet_id = "/subscriptions/0/resourceGroups/rg/providers/Microsoft.Network/virtualNetworks/v" }
  }
  expect_failures = [var.subnet]
}

run "rejects_existing_with_cidr" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet = {
      create             = false
      existing_subnet_id = "/subscriptions/0/resourceGroups/rg/providers/Microsoft.Network/virtualNetworks/v/subnets/s"
      cidr               = "10.0.0.0/27"
    }
  }
  expect_failures = [var.subnet]
}

run "rejects_small_subnet" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet = {
      vnet_id = "/subscriptions/0/resourceGroups/rg/providers/Microsoft.Network/virtualNetworks/v"
      cidr    = "10.0.0.0/28"
    }
  }
  expect_failures = [var.subnet]
}

run "rejects_bad_vnet_id" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix = "ipinfo"
    source_dir  = "./src"
    subnet      = { vnet_id = "vnet-spoke", cidr = "10.0.0.0/27" }
  }
  expect_failures = [var.subnet]
}

run "rejects_no_deployer_ip" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix       = "ipinfo"
    source_dir        = "./src"
    deployer_ip_cidrs = []
  }
  expect_failures = [var.deployer_ip_cidrs]
}

run "rejects_bad_timer" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix    = "ipinfo"
    source_dir     = "./src"
    timer_schedule = "*/5 * * * *"
  }
  expect_failures = [var.timer_schedule]
}

run "rejects_non_pem_cert" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix    = "ipinfo"
    source_dir     = "./src"
    extra_ca_certs = { bad = "not a certificate" }
  }
  expect_failures = [var.extra_ca_certs]
}

run "rejects_bad_memory" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix        = "ipinfo"
    source_dir         = "./src"
    instance_memory_mb = 1024
  }
  expect_failures = [var.instance_memory_mb]
}

run "rejects_long_prefix" {
  command = plan
  module {
    source = "../../modules/flex-function-vnet"
  }
  variables {
    name_prefix = "a-very-long-prefix-name"
    source_dir  = "./src"
  }
  expect_failures = [var.name_prefix]
}
