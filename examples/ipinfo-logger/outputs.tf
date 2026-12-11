output "name_suffix" {
  description = "Random suffix shared by all resources."
  value       = random_string.suffix.result
}

output "resource_group_name" {
  value = module.ipinfo_function.resource_group_name
}

output "location" {
  value = module.ipinfo_function.location
}

output "function_app_name" {
  value = module.ipinfo_function.function_app_name
}

output "subnet_id" {
  value = module.ipinfo_function.subnet_id
}

output "storage_account_name" {
  value = module.ipinfo_function.storage_account_name
}

output "app_insights_name" {
  value = module.ipinfo_function.app_insights_name
}

output "deployment_zip_path" {
  value = module.ipinfo_function.deployment_zip_path
}

output "query_logs_command" {
  description = "Show the last ipinfo results from Application Insights."
  value       = "az monitor app-insights query --app ${module.ipinfo_function.app_insights_app_id} --analytics-query \"traces | where timestamp > ago(30m) and message has 'ipinfo' | project timestamp, message | order by timestamp desc\" -o table"
}

output "role_assignments_managed" {
  description = "true: Terraform creates the identity's role assignments. false: it only checks that they exist."
  value       = module.ipinfo_function.role_assignments_managed
}
