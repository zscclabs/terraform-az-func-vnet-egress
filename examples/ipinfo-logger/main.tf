resource "random_string" "suffix" {
  length  = 8
  numeric = true
  lower   = true
  upper   = false
  special = false
}

module "ipinfo_function" {
  source = "../../modules/flex-function-vnet"

  name_prefix = var.name_prefix
  name_suffix = random_string.suffix.result

  subnet = {
    create             = var.create_subnet
    vnet_id            = var.create_subnet ? var.vnet_id : null
    cidr               = var.create_subnet ? var.subnet_cidr : null
    route_table_id     = var.create_subnet ? var.route_table_id : null
    existing_subnet_id = var.create_subnet ? null : var.existing_subnet_id
  }

  deployer_ip_cidrs = var.deployer_ip_cidrs
  source_dir        = "${path.module}/src"
  timer_schedule    = var.timer_schedule
  deploy_package    = var.deploy_package

  create_role_assignments = var.create_role_assignments

  app_settings = {
    TARGET_URL = "https://ipinfo.io/json"
  }

  # Name each cert after its file, minus the extension: certs/zscaler-root-ca.crt -> zscaler-root-ca
  extra_ca_certs = {
    for f in var.extra_ca_cert_files :
    replace(basename(f), "/\\.(crt|pem|cer)$/", "") => file("${path.module}/${f}")
  }

  tags = var.tags
}
