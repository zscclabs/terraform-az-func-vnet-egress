variable "name_prefix" {
  description = "Prefix for every resource name, e.g. \"ipinfo\"."
  type        = string

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,14}$", var.name_prefix))
    error_message = "name_prefix must start with a letter and be 1-15 lowercase letters, digits or hyphens (the storage account name is derived from it)."
  }
}

variable "name_suffix" {
  description = "Random suffix shared by all resources of one deployment."
  type        = string
  default     = ""
}

variable "subnet" {
  description = <<-EOT
    VNet integration subnet. All function egress follows this subnet's routes.
    create = true  (default): create a subnet in vnet_id with cidr (/27 or larger), delegated to
                    Microsoft.App/environments, with an NSG and, if route_table_id is set, that route table.
    create = false: use existing_subnet_id as-is (must already be delegated to Microsoft.App/environments).
  EOT
  type = object({
    create             = optional(bool, true)
    vnet_id            = optional(string)
    cidr               = optional(string)
    route_table_id     = optional(string)
    existing_subnet_id = optional(string)
  })

  validation {
    condition = (
      var.subnet.create
      ? var.subnet.vnet_id != null && var.subnet.cidr != null && var.subnet.existing_subnet_id == null
      : var.subnet.existing_subnet_id != null && var.subnet.cidr == null && var.subnet.route_table_id == null
    )
    error_message = "With subnet.create = true set vnet_id and cidr (not existing_subnet_id); with create = false set only existing_subnet_id."
  }

  validation {
    condition     = var.subnet.vnet_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.Network/virtualNetworks/[^/]+$", var.subnet.vnet_id))
    error_message = "subnet.vnet_id must be a virtual network resource ID."
  }

  validation {
    condition     = var.subnet.existing_subnet_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.Network/virtualNetworks/[^/]+/subnets/[^/]+$", var.subnet.existing_subnet_id))
    error_message = "subnet.existing_subnet_id must be a subnet resource ID."
  }

  validation {
    condition     = var.subnet.route_table_id == null || can(regex("(?i)^/subscriptions/[^/]+/resourceGroups/[^/]+/providers/Microsoft.Network/routeTables/[^/]+$", var.subnet.route_table_id))
    error_message = "subnet.route_table_id must be a route table resource ID."
  }

  validation {
    condition     = var.subnet.cidr == null || (can(cidrhost(var.subnet.cidr, 0)) && can(tonumber(split("/", var.subnet.cidr)[1])) && try(tonumber(split("/", var.subnet.cidr)[1]) <= 27, false))
    error_message = "subnet.cidr must be a valid IPv4 CIDR of /27 or larger (Flex Consumption minimum)."
  }
}

variable "deployer_ip_cidrs" {
  description = "Public IPs/CIDRs allowed to reach the Kudu (SCM) deployment endpoint, i.e. where terraform apply runs (behind Zscaler: your Zscaler egress IP). The app endpoint itself denies all inbound."
  type        = list(string)

  validation {
    condition     = length(var.deployer_ip_cidrs) >= 1 && alltrue([for c in var.deployer_ip_cidrs : can(cidrhost(c, 0)) && strcontains(c, "/")])
    error_message = "deployer_ip_cidrs needs at least one IPv4 CIDR, e.g. 203.0.113.10/32."
  }
}

variable "source_dir" {
  description = "Directory holding the function app code (function_app.py, host.json, ...); packaged file by file."
  type        = string
}

variable "app_settings" {
  description = "Extra app settings for the function (e.g. TARGET_URL)."
  type        = map(string)
  default     = {}
}

variable "create_role_assignments" {
  description = "Create the function identity's role assignments (Storage Blob Data Owner, Storage Table Data Contributor, Monitoring Metrics Publisher). null: create them only if the identity running Terraform holds Owner, User Access Administrator or Role Based Access Control Administrator at subscription scope or above. false: never create them; check they exist and fail with the az commands to create them."
  type        = bool
  default     = null
}

variable "deploy_package" {
  description = "Publish the code package with OneDeploy (az CLI on the machine running terraform) when it changes. Set false to deploy the package another way."
  type        = bool
  default     = true
}

variable "extra_ca_certs" {
  description = "Extra CA certificates (name => PEM text) packaged as certs/<name>.pem for the code's trust store, e.g. a TLS inspection root CA, and also trusted by the az CLI during deployment. Text around the PEM block is ignored."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k in keys(var.extra_ca_certs) : can(regex("^[A-Za-z0-9._-]+$", k))])
    error_message = "extra_ca_certs keys must contain only letters, digits, '.', '_' and '-'."
  }

  validation {
    condition = alltrue([
      for pem in values(var.extra_ca_certs) :
      length(regexall("-----BEGIN CERTIFICATE-----", pem)) == 1 &&
      can(regex("-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\\s]+-----END CERTIFICATE-----", pem))
    ])
    error_message = "Each extra_ca_certs value must contain exactly one PEM certificate block."
  }
}

variable "timer_schedule" {
  description = "NCRONTAB schedule (6 fields, UTC on Flex Consumption) exposed to the code as TIMER_SCHEDULE."
  type        = string
  default     = "0 */5 * * * *"

  validation {
    condition     = length(split(" ", trimspace(var.timer_schedule))) == 6
    error_message = "timer_schedule must be a 6-field NCRONTAB expression, e.g. \"0 */5 * * * *\"."
  }
}

variable "python_version" {
  description = "Python runtime version."
  type        = string
  default     = "3.12"

  validation {
    condition     = contains(["3.10", "3.11", "3.12", "3.13"], var.python_version)
    error_message = "python_version must be 3.10, 3.11, 3.12 or 3.13."
  }
}

variable "instance_memory_mb" {
  description = "Flex Consumption instance memory."
  type        = number
  default     = 512

  validation {
    condition     = contains([512, 2048, 4096], var.instance_memory_mb)
    error_message = "instance_memory_mb must be 512, 2048 or 4096."
  }
}

variable "maximum_instance_count" {
  description = "Maximum scale-out; a timer function needs 1."
  type        = number
  default     = 1

  validation {
    condition     = var.maximum_instance_count >= 1 && var.maximum_instance_count <= 1000
    error_message = "maximum_instance_count must be between 1 and 1000."
  }
}

variable "log_retention_days" {
  description = "Log Analytics workspace retention."
  type        = number
  default     = 30

  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "log_retention_days must be between 30 and 730."
  }
}

variable "tags" {
  description = "Tags applied to every resource (azurerm has no provider default_tags)."
  type        = map(string)
  default     = {}
}
