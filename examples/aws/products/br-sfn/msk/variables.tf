################################################################################
# Stack identity
################################################################################

variable "region" {
  description = "AWS region the cluster is created in. Must be the region the infra-base VPC lives in."
  type        = string
  default     = "us-east-1"

  validation {
    condition     = can(regex("^[a-z]{2}(-gov)?-[a-z]+-[0-9]$", var.region))
    error_message = "The region must be a valid AWS region identifier, e.g. us-east-1 or sa-east-1."
  }
}

variable "product" {
  description = "Product this cluster belongs to. Pinned to \"br-sfn\" by validation: the derived name (br-sfn-{env}-msk) and the derived secret name (AmazonMSK_br-sfn-{env}-msk) ARE the cross-stack discovery contract. A different value here silently produces resources the br-sfn Helm release cannot find. A second product gets its own directory under examples/aws/products, not a different value here."
  type        = string
  default     = "br-sfn"

  validation {
    condition     = var.product == "br-sfn"
    error_message = "The product must be \"br-sfn\". This root stack is the br-sfn MSK cluster; every name and secret path it produces is derived from it. To provision Kafka for another product, copy this directory to examples/aws/products/<product>/msk instead."
  }
}

variable "mode" {
  description = "\"dedicated\" creates an MSK cluster owned by br-sfn (br-sfn-{env}-msk). \"shared\" creates nothing and resolves the cluster owned by products/shared-resources/msk, looked up by name: shared-{env}-msk plus the secret AmazonMSK_shared-{env}-msk. In shared mode this stack resolves no VPC, no subnets and no EKS security group, and plans to zero resources. SHARED IS THE NORMAL CHOICE: three brokers is the real floor for a dedicated cluster (~USD 105/month), and the only argument for paying it here is regulatory isolation of the RSFN rails — a shared Kafka cluster is one topic namespace, one set of ACLs and one retention budget. Note that br-sfn names NO streaming variable in its chart at all, so even the need for a broker is an application fact rather than a chart fact: confirm it with the service owners."
  type        = string
  default     = "dedicated"

  validation {
    condition     = contains(["dedicated", "shared"], var.mode)
    error_message = "The mode must be one of: dedicated, shared."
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

variable "extra_tags" {
  description = "Additional tags merged on top of the standard Lerian tag set (Product, Environment, ManagedBy, Repository)."
  type        = map(string)
  default     = {}
}

################################################################################
# Network context
#
# Both names are OWNED BY the infra-base FOUNDATION and therefore carry the
# "lerian" product label — not "br-sfn", and not "shared" either (that one
# labels the shared DATASTORE tier in products/shared-resources).
################################################################################

variable "vpc_name" {
  description = "tag:Name of the VPC the brokers are placed in. Leave empty (the default) to DERIVE \"lerian-{environment}-vpc\", which is what infra-base/vpc creates and exports as its vpc_name output. Both cross-stack names carry the \"lerian\" FOUNDATION label, not \"br-sfn\" and not \"shared\"."
  type        = string
  default     = ""
}

variable "subnet_tag_type" {
  description = "Value of the tag:Type used to select the CLIENT SUBNETS the brokers are placed in. infra-base/vpc tags its three database subnets with Type=database, which is the lookup contract. MSK accepts exactly 2 or 3 client subnets in distinct availability zones — see subnet_ids to narrow the set."
  type        = string
  default     = "database"
}

variable "subnet_ids" {
  description = "Escape hatch overriding the MSK subnet lookup. MSK accepts EXACTLY 2 or 3 client subnets in distinct availability zones, and number_of_broker_nodes must be a MULTIPLE of however many are used. Set this when the VPC tags a different number with subnet_tag_type, or to force a 2-broker cluster in dev — which cannot be written into a tfvars-example because the subnet ids are generated."
  type        = list(string)
  default     = []
}

################################################################################
# Ingress
#
# These variables only do anything in mode = "dedicated". In shared mode this
# stack creates no security group at all and security_group_id comes back null:
# opening the SHARED cluster is exclusively the job of
# products/shared-resources/msk, and a product cannot authorise itself onto it.
#
# This mattered most on MSK: the module used to ship NO VPC-CIDR fallback, so
# empty allow lists produced zero ingress and a silently unreachable cluster. It
# now carries check "ingress_is_reachable".
################################################################################

variable "allowed_security_group_ids" {
  description = "Extra security group IDs allowed to reach the brokers on their client ports. Merged with the EKS node security group when eks_node_security_group_lookup_enabled is true. Ignored in shared mode."
  type        = list(string)
  default     = []
}

variable "allowed_cidr_blocks" {
  description = "Extra CIDR blocks allowed to reach the brokers on their client ports. Merged with the private subnet CIDRs when allow_private_subnet_cidr_ingress is true. Ignored in shared mode."
  type        = list(string)
  default     = []
}

variable "allow_private_subnet_cidr_ingress" {
  description = "Allow the CIDR blocks of the Type=private subnets to reach the brokers. This is the DEFAULT ingress path and the reason this stack can be applied before infra-base/eks exists. It is strictly tighter than the VPC-CIDR fallback, which additionally covers the public subnets. Set it to false once the EKS node security group is being resolved, to move to security-group-only ingress."
  type        = bool
  default     = true
}

variable "eks_node_security_group_lookup_enabled" {
  description = "Resolve the EKS node security group by tag and allow it on the brokers. Safe to leave true before infra-base/eks exists: the lookup uses data \"aws_security_groups\" (PLURAL), which returns an empty list rather than failing the plan."
  type        = bool
  default     = true
}

variable "eks_cluster_name" {
  description = "Name of the EKS cluster whose node security group is resolved. Leave empty (the default) to DERIVE \"lerian-{environment}-eks\" — the cluster belongs to infra-base and carries the \"lerian\" product label, NOT \"br-sfn\". The lookup matches by tag:Name = \"{cluster}-node\"."
  type        = string
  default     = ""
}

variable "allow_vpc_cidr_ingress" {
  description = "Passed straight to the module as its allow_vpc_cidr_ingress input. FALLBACK ONLY: applied exclusively when both allowed_cidr_blocks and allowed_security_group_ids resolve empty; any entry in either list wins outright and the VPC CIDR is never added on top. Kept false here so an empty allow list trips the module's check \"ingress_is_reachable\" instead of quietly widening to a CIDR that includes the public subnets."
  type        = bool
  default     = false
}

################################################################################
# Cluster sizing
#
# MSK HAS NO CHEAP CORNER, and the broker count is the reason. AWS requires
# number_of_broker_nodes to be a MULTIPLE of the number of client subnets, and
# the module asserts it at plan time. With the three Type=database subnets
# infra-base/vpc creates, the valid values are 3, 6, 9 — three brokers is the
# floor, roughly USD 105/month on kafka.t3.small. Narrowing subnet_ids to two
# subnets is the only way to a 2-broker cluster.
#
# Everything in this section is IGNORED in mode = "shared", where the sizing
# belongs to products/shared-resources/msk.
################################################################################

variable "kafka_version" {
  description = "Apache Kafka version of the cluster."
  type        = string
  default     = "3.6.0"
}

variable "number_of_broker_nodes" {
  description = "Total broker nodes. MUST be a multiple of the number of client subnets, which the module asserts at plan time: with the three Type=database subnets infra-base/vpc creates, the valid values are 3, 6, 9. Use subnet_ids to narrow the subnet set if you need 2."
  type        = number
  default     = 3
}

variable "broker_instance_type" {
  description = "Broker instance type. kafka.t3.small is the smallest MSK offers and is the intended dev value."
  type        = string
  default     = "kafka.t3.small"
}

variable "broker_ebs_volume_size" {
  description = "EBS volume size in GiB per broker."
  type        = number
  default     = 100
}

variable "storage_mode" {
  description = "Broker storage tier. Empty leaves the AWS default. TIERED moves cold segments off the broker EBS volume and is the lever to pull when retention grows — but it is REJECTED by the kafka.t3.* family, so it cannot be used on the dev sizing."
  type        = string
  default     = ""

  validation {
    condition     = contains(["", "LOCAL", "TIERED"], var.storage_mode)
    error_message = "The storage_mode must be one of: \"\" (AWS default), LOCAL, TIERED."
  }
}

variable "enable_storage_autoscaling" {
  description = "Let Application Auto Scaling grow broker storage."
  type        = bool
  default     = false
}

variable "storage_autoscaling_max_capacity" {
  description = "Upper bound in GiB for broker storage autoscaling."
  type        = number
  default     = 250
}

variable "storage_autoscaling_target_percent" {
  description = "Storage utilisation percentage Application Auto Scaling targets."
  type        = number
  default     = 70
}

################################################################################
# Security
################################################################################

variable "encryption_in_transit_client_broker" {
  description = "Client-to-broker encryption. TLS is mandatory when SASL/SCRAM is enabled."
  type        = string
  default     = "TLS"

  validation {
    condition     = contains(["TLS", "TLS_PLAINTEXT", "PLAINTEXT"], var.encryption_in_transit_client_broker)
    error_message = "The encryption_in_transit_client_broker must be one of: TLS, TLS_PLAINTEXT, PLAINTEXT."
  }
}

variable "enable_sasl_scram" {
  description = "Enable SASL/SCRAM authentication. In dedicated mode the credentials land in Secrets Manager as AmazonMSK_br-sfn-{environment}-msk under a customer managed CMK; the AmazonMSK_ prefix and the CMK are both AWS requirements for a secret associated with a cluster, which is why this is the ONE Lerian datastore whose secret is not named {name}/password. In shared mode this decides whether the shared cluster's secret is resolved at all. Keep it true. MSK SASL/SCRAM is SCRAM-SHA-512 only; whatever configuration key the br-sfn rails use for the mechanism (the chart names none) must carry that value, not the SCRAM-SHA-256 that most examples show."
  type        = bool
  default     = true
}

variable "scram_username" {
  description = "SASL/SCRAM username stored in Secrets Manager, default lerian. In dedicated mode with SCRAM enabled this root creates one user and owns the complete SCRAM secret association; an apply disassociates every other user secret, including Tenant Manager's. In shared mode it creates no user or association: products/shared-resources/msk owns them when SCRAM is enabled. Kafka ACLs are managed outside Terraform."
  type        = string
  default     = "lerian"
}

variable "enable_unauthenticated" {
  description = "Allow unauthenticated Kafka access. Throwaway environments only. On a cluster carrying RSFN rail traffic this removes the only application-level boundary there is, leaving the security group as the sole control."
  type        = bool
  default     = false
}

################################################################################
# Kafka configuration
################################################################################

variable "auto_create_topics_enable" {
  description = "Kafka auto.create.topics.enable. The br-sfn chart provisions NO topics — it states that RedPanda topics for spb/spi are an environment concern and that the compose redpanda-topics one-shot is dev-only (README.md:78-79). Kept FALSE anyway, matching every other Lerian cluster: with auto-create on, a typo in a topic name silently produces a live topic with broker defaults and the wrong partition and replication settings. Create the topics deliberately — an rpk job, a Terraform kafka provider or an operator runbook — rather than letting the first publish do it."
  type        = bool
  default     = false
}

variable "default_replication_factor" {
  description = "Kafka default.replication.factor. Null derives min(number_of_broker_nodes, 3). This is the BROKER default and applies to topics created without an explicit factor. It matters more on br-sfn than elsewhere: nothing in this chart creates topics with an explicit factor, so whatever creates them will very likely inherit this value."
  type        = number
  default     = null
}

variable "extra_server_properties" {
  description = "Additional server.properties entries merged on top of the ones the module manages."
  type        = map(string)
  default     = {}
}

################################################################################
# Observability
################################################################################

variable "enhanced_monitoring" {
  description = "CloudWatch monitoring level: DEFAULT, PER_BROKER, PER_TOPIC_PER_BROKER or PER_TOPIC_PER_PARTITION. On a dedicated cluster PER_BROKER is usually enough — per-topic levels earn their cost mainly when several products share one cluster."
  type        = string
  default     = "DEFAULT"
}

variable "cloudwatch_logs_enabled" {
  description = "Stream broker logs to CloudWatch Logs."
  type        = bool
  default     = false
}

variable "cloudwatch_log_group_retention_in_days" {
  description = "Retention of the broker log group. 0 keeps logs forever."
  type        = number
  default     = 7
}

variable "prometheus_jmx_exporter_enabled" {
  description = "Expose the broker JMX metrics for Prometheus scraping."
  type        = bool
  default     = false
}

variable "prometheus_node_exporter_enabled" {
  description = "Expose the broker node metrics for Prometheus scraping."
  type        = bool
  default     = false
}
