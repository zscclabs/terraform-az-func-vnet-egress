variable "subscription_id" {
  description = "Azure subscription ID; null uses ARM_SUBSCRIPTION_ID or the Azure CLI's current subscription."
  type        = string
  default     = null
}

variable "name_prefix" {
  description = "Prefix for resource names."
  type        = string
  default     = "ipinfo"
}

variable "create_subnet" {
  description = "true: create a delegated /27+ integration subnet in vnet_id. false: use existing_subnet_id."
  type        = bool
  default     = true
}

variable "vnet_id" {
  description = "Existing VNet ID (create_subnet = true). The function is deployed in this VNet's region."
  type        = string
  default     = null
}

variable "subnet_cidr" {
  description = "Free CIDR in the VNet for the new integration subnet, /27 or larger (create_subnet = true)."
  type        = string
  default     = null
}

variable "route_table_id" {
  description = "Existing route table (0.0.0.0/0 -> firewall/Zscaler) to associate with the new subnet (create_subnet = true)."
  type        = string
  default     = null
}

variable "existing_subnet_id" {
  description = "Existing subnet delegated to Microsoft.App/environments (create_subnet = false)."
  type        = string
  default     = null
}

variable "deployer_ip_cidrs" {
  description = "Public IP(s) of the machine running terraform apply, allowed to reach the Kudu deployment endpoint (behind Zscaler: your Zscaler egress IP)."
  type        = list(string)
}

variable "timer_schedule" {
  description = "How often to call ipinfo.io (NCRONTAB, UTC)."
  type        = string
  default     = "0 */5 * * * *"
}

variable "create_role_assignments" {
  description = "null: create the function identity's role assignments if the identity running Terraform may assign roles, else check they exist. true: always create. false: only check, and fail with the az commands for an Owner."
  type        = bool
  default     = null
}

variable "deploy_package" {
  description = "Publish the function code with the az CLI during apply. Requires az logged in to the target subscription."
  type        = bool
  default     = true
}

variable "extra_ca_cert_files" {
  description = "CA certificate files (relative to this example) for the function code's trust store, e.g. the TLS inspection root CA. Empty list disables."
  type        = list(string)
  default     = ["certs/zscaler-root-ca.crt"]
}

variable "tags" {
  description = "Tags applied to every resource."
  type        = map(string)
  default = {
    Project   = "ipinfo-logger"
    ManagedBy = "terraform"
  }
}
