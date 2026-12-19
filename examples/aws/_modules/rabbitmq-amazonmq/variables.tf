################################################################################
# Contract variables (identical across every Lerian datastore module)
################################################################################

variable "product" {
  description = "Lerian product this broker belongs to (e.g. midaz, reporter). Use \"shared\" for the tier owned by products/shared-resources/rabbitmq — NOT \"lerian\", which labels the foundation (lerian-{env}-vpc, lerian-{env}-eks)."
  type        = string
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
  description = "\"dedicated\" creates an AmazonMQ broker for this product. \"shared\" creates nothing and only resolves the endpoints/secret of the shared broker owned by products/shared-resources/rabbitmq. This has nothing to do with broker_deployment_mode."
  type        = string
  default     = "dedicated"

  validation {
    condition     = contains(["dedicated", "shared"], var.mode)
    error_message = "The mode must be either 'dedicated' or 'shared'."
  }
}

variable "extra_tags" {
  description = "Additional tags merged on top of the standard Lerian tag set."
  type        = map(string)
  default     = {}
}

variable "vpc_name" {
  description = "tag:Name of the VPC that hosts the broker. When empty, defaults to \"lerian-{environment}-vpc\"."
  type        = string
  default     = ""
}

variable "subnet_tag_type" {
  description = "Value of the tag:Type used to select the subnets the broker is placed in. The pre-v2 examples/aws/amazonmq stack used \"private\"."
  type        = string
  default     = "database"
}

################################################################################
# Ingress
#
# The three variables below implement ONE rule, worded identically in all five
# Lerian datastore modules. Do not diverge them.
################################################################################

variable "allowed_security_group_ids" {
  description = "Security group IDs allowed to reach the datastore port. Any entry here or in allowed_cidr_blocks disables the VPC CIDR fallback: only what is listed is allowed, and nothing is added on top. When both lists are empty the fallback in allow_vpc_cidr_ingress decides."
  type        = list(string)
  default     = []
}

variable "allowed_cidr_blocks" {
  description = "CIDR blocks allowed to reach the datastore port. Any entry here or in allowed_security_group_ids disables the VPC CIDR fallback: only what is listed is allowed, and nothing is added on top. When both lists are empty the fallback in allow_vpc_cidr_ingress decides."
  type        = list(string)
  default     = []
}

variable "allow_vpc_cidr_ingress" {
  description = "FALLBACK ONLY. Allow the whole VPC CIDR to reach the datastore port when allowed_cidr_blocks and allowed_security_group_ids are BOTH empty - the pre-refactor behaviour, kept so a migrated stack does not silently lose connectivity. It is never applied on top of a non-empty allow list. Set false to make empty allow lists mean no ingress at all; a check block then warns that the datastore is unreachable."
  type        = bool
  default     = true
}

variable "port" {
  description = "AMQPS port the broker listens on. AmazonMQ for RabbitMQ exposes no plaintext AMQP listener, so this is 5671 and there is no reason to change it. Ingress rules are scoped to this port instead of the every-protocol ip_protocol = \"-1\" the module used before."
  type        = number
  default     = 5671
}

variable "console_port" {
  description = "Port of the RabbitMQ management console and management HTTP API. AmazonMQ serves both over HTTPS on 443. Only used when enable_console_ingress is true."
  type        = number
  default     = 443
}

variable "enable_console_ingress" {
  description = "Also open console_port (443) to the resolved ingress sources, so the RabbitMQ management console and management HTTP API stay reachable from inside the VPC. Was implicitly open before, because ingress was written with ip_protocol = \"-1\". Set false to allow AMQPS only."
  type        = bool
  default     = true
}

variable "shared_broker_name" {
  description = <<-EOT
    Name of the AmazonMQ broker resolved when mode = "shared". Empty (the
    default) derives "shared-{environment}-rabbitmq-single".

    THE SUFFIX IS NOT OPTIONAL AND CANNOT BE DISCOVERED. append_deployment_suffix
    is true on both sides, so the shared broker is named
    shared-{env}-rabbitmq-SINGLE or shared-{env}-rabbitmq-CLUSTER depending on
    the topology products/shared-resources/rabbitmq deployed. data "aws_mq_broker"
    matches the name EXACTLY and the AWS provider ships no list/filter data
    source for MQ, so the topology has to be declared here.

    The derived default matches the shared-resources/rabbitmq dev tfvars
    (rabbitmq_broker_deployment_mode = "SINGLE_INSTANCE"). The stg and prd
    tfvars ship CLUSTER_MULTI_AZ, so a shared consumer there sets
    shared_broker_name = "shared-{env}-rabbitmq-cluster".

    Getting it wrong is loud, not silent: the plan fails naming the broker it
    searched for. The secret is unaffected either way — it never carries the
    suffix.
  EOT
  type        = string
  default     = ""
}

variable "shared_secret_name" {
  description = "Override for the Secrets Manager secret name resolved in shared mode. Defaults to \"shared-{environment}-rabbitmq/password\"."
  type        = string
  default     = ""
}

################################################################################
# Broker engine and sizing (migrated from the pre-v2 examples/aws/amazonmq stack)
################################################################################

# Renamed from `deployment_mode` so it can never be confused with `var.mode`
# above. This is the AWS AmazonMQ topology knob.
variable "broker_deployment_mode" {
  description = "AmazonMQ topology. Valid values: SINGLE_INSTANCE, CLUSTER_MULTI_AZ. ACTIVE_STANDBY_MULTI_AZ is not supported (ActiveMQ only). Unrelated to var.mode."
  type        = string
  default     = "CLUSTER_MULTI_AZ"

  validation {
    condition     = contains(["SINGLE_INSTANCE", "CLUSTER_MULTI_AZ"], var.broker_deployment_mode)
    error_message = "The broker_deployment_mode must be either 'SINGLE_INSTANCE' or 'CLUSTER_MULTI_AZ'. Note: 'ACTIVE_STANDBY_MULTI_AZ' is not supported (ActiveMQ only)."
  }
}

variable "append_deployment_suffix" {
  description = "Append -single / -cluster to the broker name. Keeps the side-by-side upgrade procedure in docs/UPGRADE-GUIDE.md possible: the old and the new broker can coexist. Does not affect the secret or the security group, which is why the shared SECRET resolves without knowing the topology while the shared BROKER lookup has to declare it — see shared_broker_name."
  type        = bool
  default     = true
}

variable "engine_type" {
  description = "Broker engine. This module targets RabbitMQ; the preconditions assume it."
  type        = string
  default     = "RabbitMQ"
}

variable "engine_version" {
  description = "RabbitMQ engine version as major.minor (for example \"4.3\"; AmazonMQ manages the patch level). RabbitMQ 4.x runs only on mq.m7g.* instance types, and a plan-time precondition enforces that. 3.13 is the last 3.x release; AWS ends support for it on 2027-06-15. An existing 3.13 broker must pin \"3.13\" explicitly and follow docs/UPGRADE-GUIDE.md: AWS rejects a direct 3.13 -> 4.3 change (the path is 3.13 -> 4.2 -> 4.3)."
  type        = string
  default     = "4.3"
}

variable "host_instance_type" {
  description = "Broker instance type. RabbitMQ 4.x runs only on mq.m7g.*; mq.m5.* is accepted only for a broker still pinned to 3.13. Both families work in SINGLE_INSTANCE and CLUSTER_MULTI_AZ. mq.t3.micro is no longer offered for RabbitMQ, and mq.m7g.medium is the smallest type AWS still creates. Plan-time preconditions enforce the family and the 4.x rule."
  type        = string
  default     = "mq.m7g.large"
}

variable "publicly_accessible" {
  description = "Enable public access to the broker."
  type        = bool
  default     = false
}

variable "auto_minor_version_upgrade" {
  description = "Automatic patch upgrades, applied by AmazonMQ in the maintenance window. Must stay true: AWS requires it for RabbitMQ 3.13 and later (the provider default is false)."
  type        = bool
  default     = true
}

variable "apply_immediately" {
  description = "Apply broker modifications immediately instead of waiting for the maintenance window."
  type        = bool
  default     = true
}

variable "resource_limits" {
  description = <<-EOT
    RabbitMQ resource limits, as { cuttlefish key = number }. From RabbitMQ 4 AWS
    sets them only through a broker configuration, so the module renders this map
    into an aws_mq_configuration ("key = value", one line per key, sorted) and
    attaches it to the broker. It is applied ONLY when the engine major is >= 4:
    a 3.x broker gets no configuration and keeps the 3.13 limits.

    Allowed keys: connection_max, channel_max_per_node, cluster_queue_limit,
    vhost_max, runtime_parameters.limits.shovel, cluster_exchange_limit,
    consumer_max_per_channel, max_message_size. Values must be non-negative
    integers.

    The default raises max_message_size to 134217728 bytes (128 MiB, the AWS
    maximum on every mq.m7g size). RabbitMQ 4.x defaults to 524288 (512 KiB) and
    answers larger messages with "406 PRECONDITION_FAILED"; 3.13 accepted 128 MiB
    (AWS lists it as 128 MB), so this keeps the 3.13 behaviour. Setting this
    variable REPLACES the whole default map, it does not merge: keep
    max_message_size = 134217728 in it when you add other keys. An empty map
    creates no configuration and leaves every limit at the AWS default. Going
    from a non-empty map back to {} drops the configuration from Terraform state
    but does not detach it from a broker that already uses it: set the keys to
    the values you want instead.

    Ignored in mode = "shared" (the module creates nothing there): the shared
    broker's limits come from products/shared-resources/rabbitmq resource_limits.

    Changing the map creates a new configuration revision. AWS applies it only on
    a broker reboot. With apply_immediately = true (the default) the hashicorp/aws
    provider reboots the broker as part of the same apply (UpdateBroker followed
    by RebootBroker, a brief outage); with false the revision waits for the next
    maintenance window reboot. On a broker already on 4.x that is not
    externally configured (see below), the first apply attaches the module
    configuration and so reboots it; it REPLACES the configuration the broker
    has, so read that configuration first and copy its limits into this map.
    Changing engine_version also replaces the configuration (its engine_version
    is immutable): the new one is created and the broker is switched to it, and
    the old one is kept in AWS (skip_destroy, so terraform destroy leaves the
    configurations behind too), because with apply_immediately = false the
    broker still uses it until the maintenance window and AWS refuses to delete
    a configuration in use.

    A 3.13 broker never gets a configuration, so the default is harmless while
    the broker is on 3.13. Use {} in three temporary cases (precautions: none is
    a documented AWS rule, none has been run against AWS): the apply that moves
    engine_version from 3.13 to 4.2, the apply that moves it from 4.2 to 4.3, and
    a first apply on a broker already on 4.x that you want to run apart from
    attaching the configuration. Without {}, the engine change and the
    configuration change would go in the same UpdateBroker call. On a
    module-managed broker, restore the map in the next apply, once the broker
    reports the new version (see docs/UPGRADE-GUIDE.md, steps 3 to 5).

    A fourth case is permanent: an externally configured broker (3.13 or 4.x,
    its current configuration attached outside Terraform and holding keys this
    map cannot render, such as consumer_timeout at another value, heartbeat,
    OAuth 2.0, LDAP or mTLS settings). Keep {} on it for good, never restore the
    map, and set max_message_size in the broker's own configuration with the
    AWS CLI. A configuration holding only AWS's generated defaults
    (secure.management.http.headers.enabled = true, consumer_timeout = 1800000)
    is not external. Read the broker's current configuration content
    (describe-broker Configurations.Current, then describe-configuration-revision)
    before the first apply and before step 1 of the in-place upgrade. See
    docs/UPGRADE-GUIDE.md, "Externally configured brokers: the path outside
    Terraform".
  EOT
  type        = map(number)
  default     = { max_message_size = 134217728 }

  validation {
    condition = alltrue([
      for k in keys(var.resource_limits) : contains([
        "connection_max",
        "channel_max_per_node",
        "cluster_queue_limit",
        "vhost_max",
        "runtime_parameters.limits.shovel",
        "cluster_exchange_limit",
        "consumer_max_per_channel",
        "max_message_size",
      ], k)
    ])
    error_message = "resource_limits accepts only these keys: connection_max, channel_max_per_node, cluster_queue_limit, vhost_max, runtime_parameters.limits.shovel, cluster_exchange_limit, consumer_max_per_channel, max_message_size."
  }

  validation {
    # lookup, not an index: Terraform before 1.12 evaluates both sides of ||, so
    # an index on a map without the key failed the plan.
    condition     = lookup(var.resource_limits, "max_message_size", 1) >= 1 && lookup(var.resource_limits, "max_message_size", 1) <= 134217728
    error_message = "resource_limits.max_message_size must be between 1 and 134217728 bytes (128 MiB, the AmazonMQ maximum on every mq.m7g size)."
  }

  validation {
    condition     = alltrue([for v in values(var.resource_limits) : v >= 0 && floor(v) == v])
    error_message = "resource_limits values must be non-negative integers."
  }
}

variable "enable_general_logs" {
  description = "Export the RabbitMQ general log to CloudWatch Logs."
  type        = bool
  default     = true
}

variable "mq_admin_user" {
  description = "Administrator username for the broker."
  type        = string
  default     = "rabbitmqadmin"
  sensitive   = true
}
