################################################################################
# Outputs
#
# The seven uniform contract names (mode, endpoint, port, security_group_id,
# secret_arn, secret_name, identifier) are passed straight through from the
# module, unchanged, so every products/*/* root answers `terraform output` the
# same way regardless of which datastore it wraps.
#
# There is no dns_name output and no private zone: every AWS datastore presents
# a certificate for its own service domain, so a CNAME in front of it breaks TLS
# hostname verification. `endpoint` is the raw AWS host in both modes.
#
# The module is NOT under count here — this root stack wraps exactly one
# datastore — so a plain module.documentdb.x reference is safe. The one(...)
# gymnastics live inside the module, where the count actually is.
################################################################################

locals {
  ################################################################################
  # Connection-string parameters that are properties of DocumentDB itself, not
  # client preferences:
  #
  #   retryWrites=false  DocumentDB does not implement retryable writes. Drivers
  #                      default them ON, so omitting this makes every write fail.
  #   tls=true           reflects local var.documentdb_tls, not cluster discovery or client trust.
  #                      See ../README.md#documentdb-tls before enabling TLS or
  #                      installing/upgrading against a TLS-enabled cluster:
  #                      independent declared provisioning, stock MongoDB Jobs
  #                      off, and verified CA/hostname for each client.
  #
  # CONFIRMAR no chart: whether the ledger joins MONGO_*_PARAMETERS onto the
  # connection string with a leading "?" or expects one already present. The value
  # below carries no separator.
  ################################################################################
  mongo_parameters = join("&", compact([
    "retryWrites=false",
    var.documentdb_tls == "enabled" ? "tls=true" : "",
  ]))
}

################################################################################
# Cross-stack context (assert the derived strings without opening the tfvars)
#
# Re-exported from module.network, which owns the derivation. Note the "lerian"
# prefix on the VPC and the cluster: those are FOUNDATION names and keep it,
# while the shared datastore tier carries "shared".
################################################################################

output "vpc_name" {
  description = "tag:Name of the VPC the cluster was placed in, as derived or overridden. Should equal the vpc_name output of infra-base/vpc."
  value       = module.network.vpc_name
}

output "eks_cluster_name" {
  description = "EKS cluster whose node security group was looked up. Note the \"lerian\" prefix: the cluster belongs to infra-base, not to midaz."
  value       = module.network.eks_cluster_name
}

output "ingress_security_group_ids" {
  description = "Security groups authorised on the cluster. Empty before infra-base/eks exists unless allowed_security_group_ids was passed explicitly."
  value       = module.network.ingress_security_group_ids
}

output "ingress_cidr_blocks" {
  description = "CIDR blocks authorised on the cluster. Holds the Type=private subnet CIDRs while allow_private_subnet_cidr_ingress is true."
  value       = module.network.ingress_cidr_blocks
}

################################################################################
# Uniform datastore contract
################################################################################

output "mode" {
  description = "Provisioning mode this stack ran in: dedicated or shared."
  value       = module.documentdb.mode
}

output "endpoint" {
  description = "Raw AWS writer endpoint of the cluster — the MONGO_*_HOST the Helm release connects to, with TLS on or off. In shared mode this is the writer endpoint of shared-{env}-docdb, resolved by identifier."
  value       = module.documentdb.endpoint
}

output "port" {
  description = "Port the cluster listens on."
  value       = module.documentdb.port
}

output "security_group_id" {
  description = "Security group protecting the cluster. Null in shared mode — ingress on the shared cluster is owned by products/shared-resources/documentdb."
  value       = module.documentdb.security_group_id
}

output "secret_arn" {
  description = "ARN of the Secrets Manager secret holding the master password: midaz-{env}-docdb/password in dedicated mode, shared-{env}-docdb/password in shared mode."
  value       = module.documentdb.secret_arn
}

output "secret_name" {
  description = "Name of the Secrets Manager secret holding the administrator password for declared provisioning. Where permitted, the stock bootstrap Job uses it as MONGO_ROOT_PASSWORD; on TLS-enabled DocumentDB keep that Job off and use independent CA/hostname-verified provisioning (../README.md#documentdb-tls). Ledger MONGO_*_PASSWORD keys must match each effective application login. A release retaining its existing administrator login keeps this password for that connection, without the Job."
  value       = module.documentdb.secret_name
}

output "identifier" {
  description = "DocumentDB cluster identifier: midaz-{environment}-docdb in dedicated mode, the resolved shared-{env}-docdb in shared mode."
  value       = module.documentdb.identifier
}

################################################################################
# DocumentDB specifics
################################################################################

output "reader_endpoint" {
  description = "Raw AWS reader endpoint of the cluster, for read-only consumers. Resolved from the shared cluster in shared mode. The midaz chart has no read-only Mongo variable today, so this is published for operators rather than consumed by the release."
  value       = module.documentdb.reader_endpoint
}

output "arn" {
  description = "ARN of the DocumentDB cluster. Resolved from the shared cluster in shared mode."
  value       = module.documentdb.arn
}

output "kms_key_arn" {
  description = "ARN of the CMK encrypting the cluster storage. Null in shared mode."
  value       = module.documentdb.kms_key_arn
}

output "master_username" {
  description = "Administrator username for declared provisioning; the stock Job uses it as MONGO_ROOT_USER only where ../README.md#documentdb-tls permits. TLS provisioning is independent, with the stock Job off. Application logins come from effective runtime settings, not this output; retain existing administrator-backed ledger connections only under the guide's upgrade cautions. Console needs a distinct non-admin Console-only login. Read from the stack variable because the module output is marked sensitive."
  value       = var.master_username
}

output "tls_enabled" {
  description = "Whether local var.documentdb_tls is enabled; not shared-cluster TLS discovery. Within helm_values, this input only controls tls=true in MONGO_*_PARAMETERS; the host always uses the raw endpoint. In shared mode, verify actual cluster TLS and match this input and every client's CA/hostname prerequisites before connecting."
  value       = var.documentdb_tls == "enabled"
}

################################################################################
# Helm handoff
#
# The exact env var names the midaz chart reads, so wiring the release is a copy,
# not a translation. See the chart's templates/ledger/configmap.yaml.
#
# KEYED BY CHART COMPONENT, and this is the output where that matters most: the
# suffixed and unsuffixed Mongo keys differ only by prefix and go to two DIFFERENT
# ConfigMaps. Flattened into one map, that routing existed only in prose, and every
# consumer had to re-derive it from a comment.
#
# The ledger keys land on the LEDGER deployment. There is no separate onboarding and
# transaction deployment — the ledger container is unified and carries both sets of
# variables, pointed at the same cluster.
#
# MONGO_ONBOARDING_URI / MONGO_TRANSACTION_URI are NOT connection strings. The
# chart uses them for the SCHEME alone and the application assembles the URI from
# the HOST/PORT/USER/NAME variables around it. "mongodb" is the only correct
# value for DocumentDB: it publishes no SRV records, so "mongodb+srv" cannot
# resolve.
#
# NOT emitted here, on purpose:
#   MONGO_*_NAME     — the chart defaults are "onboarding" and "transaction";
#     DocumentDB creates a database lazily on first write, so Terraform never
#     creates them and must not claim to know them.
#
# No *_USER key is emitted: the master is for declared provisioning. Keep each
# effective runtime login and matching password under ../README.md#users-created-by-the-chart;
# on TLS-enabled clusters, ../README.md#documentdb-tls requires independent provisioning with the stock Job off.
#
# NOT emitted here either, on purpose:
#   MONGO_*_PASSWORD: each application's effective password is maintained through
#     declared provisioning, separately from the master secret except where the upgrade guide retains it.
#   MONGO_*_TLS_CA_CERT — client-specific CA trust, not produced by Terraform;
#     see ../README.md#documentdb-tls for CRM's regional bundle and ledger trust.
#
# CRM (crm.enabled, false by default) reads the UNSUFFIXED MONGO_HOST / MONGO_PORT
# / MONGO_USER / MONGO_URI instead — see templates/crm/configmap.yaml. They are
# emitted under the "crm" component below so turning CRM on does not need a second
# lookup; they are harmless when it is off.
################################################################################

output "helm_values" {
  description = "midaz chart env vars this datastore fills in, keyed by CHART COMPONENT. Merge each entry into the matching <component>.configmap block: the suffixed keys are read by templates/ledger/configmap.yaml and the unsuffixed ones by templates/crm/configmap.yaml. Pair it with mongodb.enabled = false and mongodb.external = true so the bundled Bitnami subchart is not deployed alongside DocumentDB."
  value = {
    ledger = {
      MONGO_ONBOARDING_URI        = "mongodb"
      MONGO_ONBOARDING_HOST       = module.documentdb.endpoint
      MONGO_ONBOARDING_PORT       = tostring(module.documentdb.port)
      MONGO_ONBOARDING_PARAMETERS = local.mongo_parameters

      MONGO_TRANSACTION_URI        = "mongodb"
      MONGO_TRANSACTION_HOST       = module.documentdb.endpoint
      MONGO_TRANSACTION_PORT       = tostring(module.documentdb.port)
      MONGO_TRANSACTION_PARAMETERS = local.mongo_parameters
    }

    # Only rendered when crm.enabled is true, and inert until then.
    crm = {
      MONGO_URI        = "mongodb"
      MONGO_HOST       = module.documentdb.endpoint
      MONGO_PORT       = tostring(module.documentdb.port)
      MONGO_PARAMETERS = local.mongo_parameters
    }
  }
}
