output "resource_group_name" {
  description = "Resource group holding the function resources."
  value       = azurerm_resource_group.this.name
}

output "location" {
  description = "Region (taken from the VNet)."
  value       = azurerm_resource_group.this.location
}

output "function_app_name" {
  description = "Function app name."
  value       = azurerm_function_app_flex_consumption.this.name
}

output "function_app_id" {
  description = "Function app resource ID."
  value       = azurerm_function_app_flex_consumption.this.id
}

output "subnet_id" {
  description = "VNet integration subnet (created or existing)."
  value       = local.subnet_id
}

output "vnet_id" {
  description = "VNet the function is integrated with."
  value       = local.vnet_id
}

output "storage_account_name" {
  description = "Host and deployment storage account (identity access only)."
  value       = azurerm_storage_account.this.name
}

output "app_insights_name" {
  description = "Application Insights resource receiving the function logs."
  value       = azurerm_application_insights.this.name
}

output "app_insights_app_id" {
  description = "Application Insights app ID, for az monitor app-insights query."
  value       = azurerm_application_insights.this.app_id
}

output "identity_client_id" {
  description = "Client ID of the function's user-assigned identity."
  value       = azurerm_user_assigned_identity.this.client_id
}

output "deployment_zip_path" {
  description = "Local path of the deployed package (also usable for a manual az functionapp deploy)."
  value       = data.archive_file.code.output_path
}

output "role_assignments_managed" {
  description = "Whether Terraform creates the identity's role assignments (true) or only checks that they exist (false)."
  value       = local.deployer_can_assign_roles
}
