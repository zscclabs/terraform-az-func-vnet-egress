# terraform-az-func-vnet-egress

An Azure Function (Python, Flex Consumption) that runs on a timer, calls `https://ipinfo.io/json` and logs the response. It shows which public IP and network your VNet's egress path really uses. This is the Azure version of [terraform-aws-lambda-vpc-egress](https://github.com/zscclabs/terraform-aws-lambda-vpc-egress).

- **No public endpoint.** The function has only a timer trigger, no HTTP trigger. The app endpoint denies all inbound traffic. The Kudu deployment endpoint (the app's separate deploy site) accepts only `deployer_ip_cidrs`.
- **All egress through an existing VNet.** Flex Consumption sends all outbound traffic through the integration subnet. That subnet is either created in your VNet or one you already have (`create_subnet`). Its route table (`0.0.0.0/0` → firewall/Zscaler) decides the path.
- **TLS inspection aware.** Your code trusts the Zscaler root CA alongside the normal public roots, and every run logs whether the ipinfo.io connection was inspected (`ssl_inspection`).

## Architecture

```mermaid
flowchart LR
  subgraph rg[Resource group ipinfo-rg-&lt;suffix&gt;]
    plan[Flex Consumption plan FC1] --- fn
    fn[Function app ipinfo-func-&lt;suffix&gt;<br/>timer trigger only<br/>inbound: deny all]
    id[User-assigned identity] -.-> fn
    st[(Storage ipinfosa&lt;suffix&gt;<br/>identity only, no keys)]
    appi[App Insights + Log Analytics]
  end
  subgraph vnet[Existing VNet]
    snet[Integration subnet /27+<br/>delegated Microsoft.App/environments<br/>NSG: 443 out only]
    rt[Route table<br/>0.0.0.0/0 → firewall]
  end
  fn -- all outbound --> snet --> rt --> fw[Firewall / Zscaler<br/>TLS inspection] --> ipinfo[(ipinfo.io)]
  fw -- SSL bypass --> st
  fw -- SSL bypass --> appi
  dep[terraform apply host<br/>deployer_ip_cidrs] -- OneDeploy via az CLI<br/>Entra token --> kudu[SCM / deployment endpoint<br/>IP-restricted]
  kudu --> fn
```

### One run

```mermaid
sequenceDiagram
  participant T as Timer (UTC, every 5 min)
  participant F as Python function
  participant N as Subnet → route → firewall/Zscaler
  participant I as ipinfo.io
  participant A as App Insights
  Note over F: cold start: runtime CA bundle + certs/*.pem<br/>→ /tmp/ca-bundle.pem, SSL_CERT_FILE
  T->>F: trigger (blob lease in storage, via identity)
  F->>N: HTTPS :443 ipinfo.io
  N-->>F: cert re-signed by Zscaler Root CA (trusted)
  Note over F: verified chain ends at a certs/*.pem CA<br/>→ ssl_inspection = true
  N->>I: GET /json (source = central egress IP)
  I-->>F: {"ip": ..., "org": ...}
  F->>A: trace {"msg":"ipinfo","ip":...,"ssl_inspection":true,"tls":{...}}
```

## Layout

```
README.md
.gitignore
modules/flex-function-vnet/        # subnet (optional), NSG, identity, storage, monitoring, plan, function app
examples/ipinfo-logger/            # use case: provider config, random suffix, code, tests
  certs/zscaler-root-ca.crt        # TLS inspection root CA, trusted by the function code
  src/function_app.py              # timer trigger, stdlib-only ipinfo call
  src/tls_inspection.py            # detects TLS inspection from the verified certificate chain
  src/trust_store.py               # merges extra CAs into the process root store at cold start
  src/host.json
  tests/ipinfo_logger.tftest.hcl   # offline Terraform tests (mock azurerm)
  tests/test_tls_inspection.py     # Python unit tests for inspection detection (local TLS server)
  tests/test_trust_store.py        # Python unit tests for the trust-store merge
  terraform.tfvars.example
```

## Naming

Names have the form `<name_prefix>-<resource>-<suffix>`. The suffix is 8 random lowercase alphanumeric characters, and every resource in a deployment shares it. The storage account allows only letters and digits.

| Resource | Example |
|---|---|
| Resource group | `ipinfo-rg-k3x9m2qa` |
| Function app | `ipinfo-func-k3x9m2qa` |
| Flex Consumption plan | `ipinfo-plan-k3x9m2qa` |
| Integration subnet (create mode) | `ipinfo-snet-k3x9m2qa` |
| NSG (create mode) | `ipinfo-nsg-k3x9m2qa` |
| User-assigned identity | `ipinfo-id-k3x9m2qa` |
| Storage account | `ipinfosak3x9m2qa` |
| Log Analytics workspace | `ipinfo-log-k3x9m2qa` |
| Application Insights | `ipinfo-appi-k3x9m2qa` |

## Inputs (`examples/ipinfo-logger`)

| Name | Default | Description |
|---|---|---|
| `deployer_ip_cidrs` | **required** | Public IP(s) where `terraform apply` runs. These may reach the Kudu deployment endpoint. Behind Zscaler, this is your Zscaler egress IP (`curl -s https://ipinfo.io/ip`). Some destinations may leave through a different IP (for example a bypassed direct path: compare `curl -s https://api.ipify.org`), so list every egress IP you have. |
| `create_subnet` | `true` | `true` creates the integration subnet in `vnet_id`. `false` uses `existing_subnet_id`. |
| `vnet_id` | `null` | Existing VNet. Required when `create_subnet = true`. All resources go in this VNet's region. |
| `subnet_cidr` | `null` | Free CIDR in the VNet, `/27` or larger. Required when `create_subnet = true`. |
| `route_table_id` | `null` | Existing route table (`0.0.0.0/0` → firewall) to attach to the new subnet. |
| `existing_subnet_id` | `null` | A subnet already delegated to `Microsoft.App/environments`. Required when `create_subnet = false`. |
| `subscription_id` | `null` | Defaults to `ARM_SUBSCRIPTION_ID` or the Azure CLI's current subscription. |
| `name_prefix` | `ipinfo` | Prefix for resource names, up to 15 characters. |
| `timer_schedule` | `0 */5 * * * *` | NCRONTAB with 6 fields, always UTC on Flex Consumption. |
| `create_role_assignments` | `null` | `null` creates the function identity's role assignments if the identity running Terraform may assign roles. Otherwise it only checks that they exist. `true` always creates them, `false` only checks. See [Role assignments](#role-assignments). |
| `deploy_package` | `true` | Publish the code with the az CLI during apply, whenever the package changes. `false` leaves deployment to you. |
| `extra_ca_cert_files` | `["certs/zscaler-root-ca.crt"]` | CA certificates your code trusts on top of the runtime roots. The az CLI also trusts them during deployment. `[]` turns this off. |
| `tags` | `{Project, ManagedBy}` | Set on every resource, because azurerm has no `default_tags`. |

The module also accepts `python_version` (default `3.12`), `instance_memory_mb` (512), `maximum_instance_count` (1) and `log_retention_days` (30).

**Fixed by design:**
- **Storage:** identity access only, with shared keys disabled. Both the platform's storage and the deployment container use the user-assigned identity.
- **App Insights:** accepts data through Entra ID only; local auth is disabled.
- **Function app:** HTTPS only, minimum TLS 1.2, the app endpoint denies all inbound, and basic-auth publishing credentials are disabled.
- **`AzureWebJobsStorage = ""`:** azurerm (as of 5.16) always injects an `AzureWebJobsStorage` connection string for Flex apps. It's built from `storage_access_key`, which is empty here. The Functions host prefers it over the `AzureWebJobsStorage__*` identity settings and fails with `403 AuthenticationFailed`. The explicit empty value overrides it. The provider hides this key from state, so every `terraform plan` shows a harmless in-place change to `app_settings`.
- **NSG (create mode):** no inbound rules; outbound only TCP 443 and traffic within the VNet.
- **Subnet:** created without default outbound access.

**Derived values:**
- The region comes from the VNet.
- In existing-subnet mode, the VNet comes from the subnet ID.
- The package file name includes a content hash. A change in code or certificates, or a new function app, redeploys it.
- The new subnet's CIDR isn't derived: you supply it, because it has to be a free range in your VNet.

## Prerequisites

- Terraform >= 1.5 and azurerm >= 5.0 (the code uses argument names introduced in 5.x).
- The Azure CLI on `PATH` and logged in (`az login`) to the target subscription: Terraform authenticates with it, and the deploy step runs `az functionapp deployment source config-zip`. The identity running Terraform needs:
  - **Contributor** on the subscription, or on the target resource group and the VNet's resource group;
  - **Owner**, **User Access Administrator** or **Role Based Access Control Administrator** at subscription scope, to create the role assignments. Without one of these, an Owner creates the three assignments once (see [Role assignments](#role-assignments));
  - If plan or apply fails with a 403 from the storage data plane: **Storage Blob Data Contributor** on the storage account. The provider uses Entra auth (`storage_use_azuread = true`) because shared keys are disabled, and Owner doesn't include data access.
- Resource providers `Microsoft.Web` and `Microsoft.App` registered (`az provider register -n Microsoft.App`).
- A region that supports Flex Consumption: `az functionapp list-flexconsumption-locations -o table`.
- A free `/27` in the VNet for create mode, or a subnet already delegated to `Microsoft.App/environments`. The subnet can't also hold private endpoints or service endpoints.
- **Zscaler / firewall rules:**
  - Allow HTTPS to `ipinfo.io`. Inspecting it is fine, because your code trusts the root CA.
  - **SSL bypass** (no inspection) for the platform's own traffic. The Functions host itself can't trust the Zscaler CA, and on Flex this traffic goes through the VNet too:
    - `*.blob.core.windows.net`, `*.queue.core.windows.net`, `*.table.core.windows.net`
    - `*.applicationinsights.azure.com`, `*.in.applicationinsights.azure.com`, `*.livediagnostics.monitor.azure.com`, `*.monitor.azure.com`
    - `login.microsoftonline.com`

## Role assignments

The function's user-assigned identity needs three roles:

| Role | Scope | Used for |
|---|---|---|
| Storage Blob Data Owner | the storage account | the code package, host keys, timer locks |
| Storage Table Data Contributor | the storage account | Functions host bookkeeping |
| Monitoring Metrics Publisher | Application Insights | sending telemetry with Entra auth |

`create_role_assignments` decides who creates them:

- **`null` (default), auto-detect.** Terraform reads the role assignments of the identity running it (`azurerm_client_config` and `azurerm_role_assignments`). If it holds Owner, User Access Administrator or Role Based Access Control Administrator at the subscription, a management group or the root, Terraform creates the three assignments. An assignment on another resource group doesn't count, because the module creates its own resource group. Detection only sees roles assigned directly to that identity, not through groups or custom roles. In those cases, set `true` or `false` explicitly.
- **`true`:** always create them.
- **`false`, or auto-detect finding no such role:** create nothing, and check the identity's existing assignments at each scope, inherited ones included. If any role is missing, the apply stops before creating the function app, with an error that lists the missing roles and the exact `az role assignment create` commands an Owner should run. After they're run, apply again.

The output `role_assignments_managed` shows which mode is in effect.

Switching an existing deployment from created to check-only plans a **destroy** of the assignments in state. To keep them, run `terraform state rm` on `module.ipinfo_function.azurerm_role_assignment.storage` and `module.ipinfo_function.azurerm_role_assignment.app_insights` before applying.

## TLS inspection (Zscaler root CA)

Your code (`function_app.py`) calls `trust_store.install()` once at cold start. It writes `/tmp/ca-bundle.pem`, which holds the runtime's default bundle plus `certs/*.pem`, and sets `SSL_CERT_FILE` and `REQUESTS_CA_BUNDLE` to it. The log line `trust_store: extra CAs added` includes `default_context_trusts_extra_cas`, which shows whether it took effect.

Terraform packages each file in `extra_ca_cert_files` as `certs/<name>.pem`, keeping only the `BEGIN/END CERTIFICATE` block. To rotate the CA, replace the file and apply.

Current certificate: `CN=Zscaler Root CA`, valid until 2052-06-20, SHA-256 `B5:CA:18:B6:68:D1:D8:5B:51:E9:64:EE:06:40:7B:0D:88:E4:8D:F6:DA:AB:D5:9E:93:F5:B7:4C:29:22:99:97`.

### Detecting SSL inspection

Every run also records whether the call to ipinfo.io was inspected. `src/tls_inspection.py` does this with the standard library only:

1. At cold start it loads the SHA-256 fingerprint of every certificate in `certs/*.pem`, the same CAs the trust store adds.
2. After the TLS handshake, before sending the request, it reads the chain OpenSSL verified. The chain ends at the root CA that was trusted. Python 3.13+ exposes it as `SSLSocket.get_verified_chain()`; on the default Python 3.12 the module reads the same chain through the private `_sslobj.get_verified_chain()`, which CPython has had since 3.10.
3. If any certificate in that chain matches a packaged CA by fingerprint, `ssl_inspection` is `true` and `tls.inspected_by` names the CA file. Otherwise the connection reached a public root directly, which happens with no inspection or an SSL bypass rule.

The fields are added to the existing `ipinfo` trace:

```json
{"msg": "ipinfo", "ip": "136.226.x.x", "org": "AS22616 ZSCALER, INC.", "...": "...",
 "ssl_inspection": true,
 "tls": {"inspected_by": "zscaler-root-ca",
         "leaf_issuer": "Zscaler Intermediate Root CA (zscalerthree.net) (t)",
         "root": "Zscaler Root CA",
         "root_sha256": "b5ca18b668d1d85b51e964ee06407b0d88e48df6daabd59e93f5b74c29229997",
         "chain_length": 4, "version": "TLSv1.3"},
 "past_due": false, "raw": {"...": "..."}}
```

Without inspection you see `"ssl_inspection": false`, `inspected_by: null` and the public root, for example `ISRG Root X1`. The fingerprint match works for any inspection CA you add to `extra_ca_cert_files`, not only Zscaler. If the check itself fails, the function logs a warning, sets `ssl_inspection` to `null` and still calls ipinfo.io. If the inspection CA isn't trusted at all, the handshake fails first and the run logs `CERTIFICATE_VERIFY_FAILED` as before.

Python 3.13+ verifies with `VERIFY_X509_STRICT`, which rejects CA certificates without a key-usage extension. The packaged Zscaler root and the intermediates it issues pass. When testing the code on a workstation, though, the host's CA bundle may hold an older `Zscaler Root CA` (for example, exported from the macOS keychain) that has no key usage, and OpenSSL can anchor on it and fail with `CA cert does not include key usage extension`.

## Deploy

```bash
cd examples/ipinfo-logger
cp terraform.tfvars.example terraform.tfvars   # set vnet_id/subnet_cidr/route_table_id (or existing_subnet_id) and deployer_ip_cidrs
export ARM_SUBSCRIPTION_ID=$(az account show --query id -o tsv)
terraform init
terraform plan
terraform apply
```

Flex Consumption has no Kudu `/api/zipdeploy`, which the provider's `zip_deploy_file` uses, so the module doesn't use it. A `terraform_data` step runs OneDeploy through the az CLI with an Entra token instead. It runs on the first apply, and again whenever the package hash or the function app changes. When `extra_ca_cert_files` is set, the step builds a temporary bundle from the system CA bundle (or `REQUESTS_CA_BUNDLE`) plus those certs, so the CLI works behind TLS inspection.

A `403 Forbidden` page from `*.scm.azurewebsites.net` means the deployer's IP isn't in `deployer_ip_cidrs`. To redeploy by hand, for example with `deploy_package = false`:

```bash
az functionapp deployment source config-zip -g "$(terraform output -raw resource_group_name)" \
  -n "$(terraform output -raw function_app_name)" --src "$(terraform output -raw deployment_zip_path)"
```

## Verify after apply

```bash
RG=$(terraform output -raw resource_group_name); APP=$(terraform output -raw function_app_name)

# App state, VNet integration and inbound lockdown
az functionapp show -g "$RG" -n "$APP" --query "{state:state, subnet:virtualNetworkSubnetId}" -o json
az functionapp config access-restriction show -g "$RG" -n "$APP" -o json   # default action Deny
az functionapp function list -g "$RG" -n "$APP" --query "[].name" -o tsv  # ipinfo_logger

# The logged ipinfo results (wait one timer period)
eval "$(terraform output -raw query_logs_command)"

# Expect 403: the app endpoint rejects public traffic
curl -s -o /dev/null -w "%{http_code}\n" "https://$(az functionapp show -g "$RG" -n "$APP" --query defaultHostName -o tsv)/"
```

The logged `ip` should be the public IP of your firewall or Zscaler egress, not an Azure IP. `ssl_inspection` shows whether that path inspected the TLS connection. To list it per run:

```bash
az monitor app-insights query -g "$RG" --app "$(terraform output -raw app_insights_name)" \
  --analytics-query "traces | where timestamp > ago(1h) | where message has '\"msg\": \"ipinfo\"' | extend m = parse_json(message) | project timestamp, ip = tostring(m.ip), ssl_inspection = tostring(m.ssl_inspection), inspected_by = tostring(m.tls.inspected_by), leaf_issuer = tostring(m.tls.leaf_issuer) | order by timestamp desc" \
  -o table
```

**Troubleshooting:**
- **No traces at all:** check the SSL bypass for Storage and App Insights, and the NSG and route table on the subnet.
- **`CERTIFICATE_VERIFY_FAILED` in the trace:** the inspecting CA isn't the one in `certs/`.

## Tests

The tests run offline with a mocked azurerm provider and the real `random` and `archive` providers.

```bash
terraform fmt -recursive -check
(cd modules/flex-function-vnet && terraform init -backend=false && terraform validate)
cd examples/ipinfo-logger
terraform init -backend=false && terraform validate
terraform test
python3 -m unittest discover -s tests -v   # trust store and inspection detection
```

The Python tests need Python 3.10+ and the `openssl` CLI. The inspection tests start a local HTTPS server on 127.0.0.1 with a throwaway root, intermediate and leaf that `openssl` generates at test time, so no keys are kept in the repo. `azure.functions` is stubbed, so the Functions worker isn't needed.

They cover:

- Naming, including the storage-account pattern.
- The subnet toggle: create mode builds the subnet with its delegation, NSG and route table association; existing mode creates none of these. The function is wired to the right subnet in both modes.
- Inbound lockdown on the app and deployment (SCM) endpoints, identity-only storage and App Insights, role assignments, app settings and runtime.
- Role assignments: auto-detect creates them for a deployer with an assigner role at subscription or management-group scope, but not for Contributor or for an Owner on another resource group. Check-only mode passes when all three roles exist (inherited ones included) and fails before the function app when one is missing.
- Package contents, including the bare PEM certificate. Basic-auth publishing is off, and the OneDeploy step exists only when `deploy_package` is on. The tests set it off, so they never call the az CLI.
- Inspection detection (Python): a chain ending at a packaged CA is reported as inspected, with issuer, root and chain length; a chain to any other root is not; no packaged CAs means not inspected; the 3.12 fallback returns the same chain as the public API; the Zscaler certificate loads with its known fingerprint; `function_app.fetch()` returns the body and the inspection result end to end and rejects non-HTTPS URLs.
- Validation failures: a subnet mode with the wrong inputs, a subnet smaller than /27, a bad VNet ID, no deployer IP, a bad timer expression, a certificate that isn't PEM, a bad memory size and an overlong prefix.
