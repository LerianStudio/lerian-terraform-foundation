################################################################################
# Stack identity
################################################################################

variable "region" {
  description = "AWS region the broker is created in. Must be the region the infra-base VPC lives in."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = can(regex("^[a-z]{2}(-gov)?-[a-z]+-[0-9]$", var.region))
    error_message = "The region must be a valid AWS region identifier, e.g. us-east-1 or sa-east-1."
  }
}

variable "product" {
  description = "Product this broker belongs to. Pinned to \"plugin-br-bank-transfer\" by validation: the derived name (plugin-br-bank-transfer-{env}-rabbitmq[-single|-cluster]) and the derived secret path (plugin-br-bank-transfer-{env}-rabbitmq/password) ARE the cross-stack discovery contract. A different value here silently produces resources the plugin-br-bank-transfer Helm release cannot find, with no error. A second product gets its own directory under examples/aws/products, not a different value here."
  type        = string
  default     = "plugin-br-bank-transfer"

  validation {
    condition     = var.product == "plugin-br-bank-transfer"
    error_message = "The product must be \"plugin-br-bank-transfer\". This root stack is the plugin-br-bank-transfer rabbitmq datastore; every name and secret path it produces is derived from it. To provision rabbitmq for another product, copy this directory to examples/aws/products/<product>/rabbitmq instead."
  }
}

variable "environment" {
  description = "Deployment environment. One of dev, stg or prd."
  type        = string

  validation {
    condition     = contains(["dev", "stg", "prd"], var.environment)
    error_message = "The environment must be one of: dev, stg, prd."
  }
}

# WARNING: this is the Lerian sharing mode, NOT the AmazonMQ deployment mode.
# The AmazonMQ SINGLE_INSTANCE / CLUSTER_MULTI_AZ knob is broker_deployment_mode.
variable "mode" {
  description = "\"dedicated\" creates an AmazonMQ broker owned by plugin-br-bank-transfer (plugin-br-bank-transfer-{env}-rabbitmq). \"shared\" creates nothing and resolves the broker owned by products/shared-resources/rabbitmq, looked up by name — see shared_broker_name, which carries the -single / -cluster topology suffix — plus the secret shared-{env}-rabbitmq/password. This has NOTHING to do with broker_deployment_mode, which is the AWS topology."
  type        = string
  default     = "dedicated"

  validation {
    condition     = contains(["dedicated", "shared"], var.mode)
    error_message = "The mode must be one of: dedicated, shared."
  }
}

variable "extra_tags" {
  description = "Additional tags merged on top of the standard Lerian tag set (Product, Environment, ManagedBy, Repository)."
  type        = map(string)
  default     = {}
}

variable "shared_broker_name" {
  description = <<-EOT
    Only read when mode = "shared". Name of the AmazonMQ broker owned by
    products/shared-resources/rabbitmq. Empty (the default) derives
    "shared-{environment}-rabbitmq-single".

    THIS IS THE ONE SHARED-MODE INPUT THAT IS NOT FULLY DERIVABLE, and the reason
    RabbitMQ needs a variable the other datastores do not. The broker name
    carries a -single / -cluster topology suffix (append_deployment_suffix, true
    on both sides), data "aws_mq_broker" matches the name EXACTLY, and the AWS
    provider ships no list/filter data source for MQ — so the topology of the
    shared tier has to be declared, not discovered.

    The default matches the products/shared-resources/rabbitmq dev tfvars
    (SINGLE_INSTANCE). Its stg and prd tfvars ship CLUSTER_MULTI_AZ, so a
    plugin-br-bank-transfer release consuming the shared broker there sets:

      shared_broker_name = "shared-stg-rabbitmq-cluster"

    Getting it wrong is loud, not silent: the plan fails naming the broker it
    searched for. The secret is unaffected either way — it never carries the
    suffix.
  EOT
  type        = string
  default     = ""
}

################################################################################
# Network context
#
# Both names are OWNED BY the infra-base FOUNDATION and therefore carry the
# "lerian" product label — not "plugin-br-bank-transfer", and not "shared" either (that one
# labels the shared DATASTORE tier in products/shared-resources). Deriving them
# from module.naming here would produce plugin-br-bank-transfer-{env}-vpc /
# plugin-br-bank-transfer-{env}-eks, which do not exist — which is why this root stack does
# not call the naming module at all.
################################################################################

variable "vpc_name" {
  description = "tag:Name of the VPC the broker is placed in. Leave empty (the default) to DERIVE \"lerian-{environment}-vpc\", which is what infra-base/vpc creates and exports as its vpc_name output."
  type        = string
  default     = ""
}

variable "subnet_tag_type" {
  description = "Value of the tag:Type used to select the subnets the broker is placed in. \"database\" keeps it aligned with the sibling datastores of this product."
  type        = string
  default     = "database"
}

################################################################################
# Ingress
#
# Same two-source model as products/shared-resources/rabbitmq, for the same
# reason: the plugin-br-bank-transfer workloads run on the EKS nodes, and the broker has to be
# reachable from them on the first apply, before anyone has wired a security
# group by hand.
#
#   1. allow_private_subnet_cidr_ingress (default true) — the CIDRs of the
#      Type=private subnets, resolved from the VPC. Works from the first apply
#      and needs nothing but infra-base/vpc.
#
#   2. the EKS node security group, resolved by tag when the cluster exists.
#      Empty (and harmless) before that: the lookup uses the PLURAL data source.
#
# Plus allowed_security_group_ids / allowed_cidr_blocks for anything else.
################################################################################

variable "allowed_security_group_ids" {
  description = "Extra security group IDs allowed to reach the broker. Merged with the EKS node security group when eks_node_security_group_lookup_enabled is true."
  type        = list(string)
  default     = []
}

variable "allowed_cidr_blocks" {
  description = "Extra CIDR blocks allowed to reach the broker. Merged with the private subnet CIDRs when allow_private_subnet_cidr_ingress is true."
  type        = list(string)
  default     = []
}

variable "allow_private_subnet_cidr_ingress" {
  description = "Allow the CIDR blocks of the Type=private subnets to reach the broker. This is the DEFAULT ingress path and the reason this stack can be applied before infra-base/eks exists. It is strictly tighter than the VPC-CIDR fallback the module ships, which additionally covers the public subnets. Set it to false once the EKS node security group is being resolved, to move to security-group-only ingress."
  type        = bool
  default     = true
}

variable "eks_node_security_group_lookup_enabled" {
  description = "Resolve the EKS node security group by tag and allow it on the broker. Safe to leave true before infra-base/eks exists: the lookup uses data \"aws_security_groups\" (PLURAL), which returns an empty list rather than failing the plan, so this stack stays appliable and starts producing the rule on the first apply after the cluster exists."
  type        = bool
  default     = true
}

variable "eks_cluster_name" {
  description = "Name of the EKS cluster whose node security group is resolved. Leave empty (the default) to DERIVE \"lerian-{environment}-eks\" — the cluster belongs to infra-base and carries the \"lerian\" product label, NOT \"plugin-br-bank-transfer\". The lookup matches the node security group by tag:Name = \"{cluster}-node\", which is what terraform-aws-modules/eks sets."
  type        = string
  default     = ""
}

variable "allow_vpc_cidr_ingress" {
  description = "Passed straight to the module as its allow_vpc_cidr_ingress input. FALLBACK ONLY: the module applies it exclusively when both allowed_cidr_blocks and allowed_security_group_ids resolve empty; any entry in either list wins outright and the VPC CIDR is never added on top. Kept false here because this stack computes its allow lists explicitly and would rather trip the module's check \"ingress_is_reachable\" than quietly widen to a CIDR that includes the public subnets."
  type        = bool
  default     = false
}

################################################################################
# Ports
################################################################################

variable "port" {
  description = "AMQPS port the broker listens on. AmazonMQ for RabbitMQ exposes NO plaintext AMQP listener, so this is 5671 and there is no reason to change it. This chart has no port variable of its own — the port lives inside RABBITMQ_URL — so this value is published through the amqp_endpoint output rather than through helm_values."
  type        = number
  default     = 5671
}

variable "console_port" {
  description = "Port of the RabbitMQ management console and management HTTP API. AmazonMQ serves both over HTTPS on 443. This chart has no management-port variable and no health check against the broker, so the port is opened for operators rather than for the application."
  type        = number
  default     = 443
}

variable "enable_console_ingress" {
  description = "Also open console_port (443) to the resolved ingress sources, so the management console and the management HTTP API stay reachable from inside the VPC. Unlike the midaz and notifications charts, nothing in this chart calls the management API, so turning it off costs only the console. The exposure is bounded by the ingress allow list either way."
  type        = bool
  default     = true
}

################################################################################
# Broker engine and topology
################################################################################

# Renamed from `deployment_mode` in the module so it can never be confused with
# `var.mode` above. This is the AWS AmazonMQ topology knob.
variable "broker_deployment_mode" {
  description = "AmazonMQ topology: SINGLE_INSTANCE or CLUSTER_MULTI_AZ. Unrelated to var.mode. The topology does NOT constrain host_instance_type: every RabbitMQ instance type supports both. CLUSTER_MULTI_AZ costs three broker nodes instead of one."
  type        = string
  default     = "SINGLE_INSTANCE"

  validation {
    condition     = contains(["SINGLE_INSTANCE", "CLUSTER_MULTI_AZ"], var.broker_deployment_mode)
    error_message = "The broker_deployment_mode must be either 'SINGLE_INSTANCE' or 'CLUSTER_MULTI_AZ'. ACTIVE_STANDBY_MULTI_AZ is ActiveMQ only."
  }
}

variable "append_deployment_suffix" {
  description = "Append -single / -cluster to the broker name. Keep it true: it is what allows a side-by-side SINGLE_INSTANCE -> CLUSTER_MULTI_AZ migration (the two brokers coexist). The secret and the security group never carry the suffix; the broker does, which is why a shared consumer has to declare it — see shared_broker_name."
  type        = bool
  default     = true
}

variable "engine_version" {
  description = "RabbitMQ engine version as major.minor. 4.x requires an mq.m7g.* host_instance_type. An existing 3.13 broker must pin \"3.13\"; AWS rejects a direct 3.13 -> 4.3 change. A broker already on 4.x must pin its current version until you choose to move it, and never 3.13 (see the module docs/UPGRADE-GUIDE.md)."
  type        = string
  default     = "4.3"
}

variable "resource_limits" {
  description = "RabbitMQ 4.x resource limits as { cuttlefish key = number }, applied by the module through an aws_mq_configuration when engine_version is 4.x or later. The default raises max_message_size to 134217728 (128 MiB, the AWS maximum and the 3.13 behaviour) over the 4.x default of 524288 (512 KiB). Setting this variable replaces the whole default map, it does not merge: { connection_max = 2000 } alone loses the 128 MiB message size, so keep max_message_size = 134217728 in it when you add other keys. Ignored in mode = \"shared\": the shared broker's limits are set by products/shared-resources/rabbitmq resource_limits. A 3.13 broker never gets a configuration, so the default is harmless there. {} creates no configuration (AWS defaults). Use {} in three temporary cases (precautions: none is a documented AWS rule, none has been run against AWS): the apply that moves engine_version from 3.13 to 4.2, the apply that moves it from 4.2 to 4.3, and a first apply on a broker already on 4.x that you want to run apart from attaching the configuration. On a module-managed broker, restore the map in the next apply, once the broker reports the new version (module UPGRADE-GUIDE steps 3 to 5). A fourth case is permanent: an externally configured broker (3.13 or 4.x, configuration attached outside Terraform with keys the module cannot render, such as consumer_timeout at another value, heartbeat, OAuth 2.0, LDAP or mTLS settings) keeps {} for good, the restore rule does not apply to it, a configuration holding only AWS's generated defaults (secure.management.http.headers.enabled = true, consumer_timeout = 1800000) is not external, and its limits go in its own configuration (module UPGRADE-GUIDE, Externally configured brokers). A change needs a broker reboot (the provider does it when apply_immediately = true; with false it waits for the maintenance window). On a broker already on 4.x that is not externally configured, the first apply attaches the module configuration, replacing its configuration, and reboots it. Keys and validation: see the module README."
  type        = map(number)
  default     = { max_message_size = 134217728 }
}

variable "host_instance_type" {
  description = "Broker instance type. RabbitMQ 4.x runs only on mq.m7g.*; mq.m5.* is accepted only for a broker still pinned to engine_version 3.13 (AWS stops creating 3.13 and mq.m5 RabbitMQ brokers on 2027-02-08 and retires mq.m5 for RabbitMQ on 2027-03-22). Both modes accept every size. mq.t3.micro is not an option for RabbitMQ: AWS no longer creates RabbitMQ brokers on it, and existing ones reached end of support on 2026-10-01; mq.t2.* is not offered for RabbitMQ. mq.m7g.medium is the smallest RabbitMQ type AWS still creates, which is why it is the default. The module enforces this at plan time."
  type        = string
  default     = "mq.m7g.medium"
}

variable "mq_admin_user" {
  description = "Administrator username of the broker. It becomes the user half of RABBITMQ_URL, which the operator assembles — this chart has no RABBITMQ_USER variable. Deliberately NOT marked sensitive at this level: the module marks its own copy sensitive, and reading it back through that output would redact anything it is merged into. In mode = \"shared\" this is therefore the value the CALLER declares, not a read of the shared broker — keep it equal to the admin user of the shared tier (both default to \"rabbitmqadmin\")."
  type        = string
  default     = "rabbitmqadmin"
}

variable "auto_minor_version_upgrade" {
  description = "Let AmazonMQ apply patch upgrades automatically, in the maintenance window. Keep true: AWS requires it for RabbitMQ 3.13 and later (the provider default is false)."
  type        = bool
  default     = true
}

variable "apply_immediately" {
  description = "Apply broker modifications immediately instead of waiting for the maintenance window."
  type        = bool
  default     = true
}

variable "enable_general_logs" {
  description = "Export the RabbitMQ general log to CloudWatch Logs."
  type        = bool
  default     = true
}
