# rabbitmq-amazonmq

Amazon MQ for RabbitMQ broker for a Lerian product. Migrated from the pre-v2
`examples/aws/amazonmq` stack, removed in v2.

## The two "modes" - read this first

This module carries two independent settings that both read like "mode". They are
unrelated, and conflating them is how you accidentally destroy a broker.

| Variable | Values | Meaning |
|---|---|---|
| `mode` | `dedicated`, `shared` | **Lerian sharing contract.** Whether this product gets its own broker or reuses the shared one from `products/shared-resources/rabbitmq`. Identical across every Lerian datastore module. |
| `broker_deployment_mode` | `SINGLE_INSTANCE`, `CLUSTER_MULTI_AZ` | **AmazonMQ topology.** How many nodes AWS runs and across how many AZs. |

The pre-v2 stack called the second one `deployment_mode` and derived
`local.name = "${var.name}-${local.mode_suffix}"` from it, where `mode_suffix` was
`single` / `cluster`. Reading that code, `mode` looked like it meant the sharing
contract. It never did. The variable was therefore renamed to
`broker_deployment_mode`, and the internal locals to `is_cluster_deployment` /
`broker_deployment_suffix`.

The `-single` / `-cluster` suffix is **kept on the broker name only**, because
`docs/UPGRADE-GUIDE.md` depends on it: a single-to-cluster migration runs both
brokers side by side, which requires two distinct broker names. It is controlled by
`append_deployment_suffix` (default `true`).

The suffix is **not** applied to the secret or the security group. Those stay on
the plain `{product}-{env}-rabbitmq`, which is what makes the shared **secret**
resolvable without knowing the shared broker's topology. The shared **broker**
is the one thing that does have to know it — see `shared_broker_name` under
**Modes**.

## What it creates (`mode = "dedicated"`)

| Resource | Name |
|---|---|
| `aws_mq_broker` | `{product}-{env}-rabbitmq-{single\|cluster}` |
| `aws_security_group` + ingress rules | `{product}-{env}-rabbitmq-sg` |
| `aws_secretsmanager_secret` | `{product}-{env}-rabbitmq/password` |
| `aws_mq_configuration` | `{product}-{env}-rabbitmq-{single\|cluster}-{engine_version}` (only when the engine major is 4 or higher and `resource_limits` is not empty) |

Preserved from the pre-v2 stack: both topologies, the one-subnet-per-AZ spreading
(`subnets_by_az` grouping, capped at the RabbitMQ maximum of 3), and the
four pre-v2 `lifecycle precondition` blocks, which catch AWS constraints at plan
time instead of ten minutes into an apply. A fifth, the engine-major rule, was
added for RabbitMQ 4.x (see below):

1. `ACTIVE_STANDBY_MULTI_AZ` rejected (ActiveMQ only).
2. `host_instance_type` outside the `mq.m5.*` / `mq.m7g.*` families rejected —
   in **both** topologies, since those are the only families AmazonMQ still
   creates RabbitMQ brokers on. This supersedes the pre-v2 check, which only
   rejected `mq.t3.*` under `CLUSTER_MULTI_AZ` and therefore let a
   `SINGLE_INSTANCE` `mq.t3.micro` plan cleanly and fail `CreateBroker` on apply.
   `mq.t3.micro` is not an option for RabbitMQ: AWS no longer creates RabbitMQ
   brokers on it, and existing ones reached end of support on 2026-10-01.
   `mq.t2.*` is not offered for RabbitMQ.
3. `CLUSTER_MULTI_AZ` requires subnets in >= 2 distinct AZs.
4. At least one subnet must be found.
5. An `engine_version` whose major is 4 or higher requires a `mq.m7g.*`
   `host_instance_type`. AmazonMQ runs RabbitMQ 4.x only on `mq.m7g.*`, and
   without this check the plan is clean and AWS rejects the apply. The reverse is
   not enforced: 3.13 on `mq.m7g.*` is valid.

## RabbitMQ 4 on AmazonMQ

New brokers default to RabbitMQ 4.3 on `mq.m7g.*` (Graviton). What that changes:

- **Instance family.** RabbitMQ 4.x runs only on `mq.m7g.*`, every size
  (`mq.m7g.medium` is the smallest). `mq.m5.*` runs only 3.13 and is accepted
  here only for a broker still pinned to `"3.13"`. AWS stops creating 3.13 and
  `mq.m5` RabbitMQ brokers on 2027-02-08. `mq.m7g`, and so RabbitMQ 4.x, is not
  offered in `eu-south-1` (Milan) or `ca-west-1` (Calgary); check the region
  before you apply the defaults there.
- **Default queue type is quorum.** A queue declared without an `x-queue-type`
  argument becomes a quorum queue. Quorum queues have a default redelivery limit
  of 20, after which a message is dead-lettered or dropped. Plain (non-mirrored)
  classic queues are still supported as a non-replicated type; classic mirrored
  queues are not. Before the 3.13 to 4.2 upgrade, migrate classic queues to
  quorum queues (mandatory for mirrored, recommended for plain classic because
  the AWS pages disagree on whether they block it): see step 2 of
  `docs/UPGRADE-GUIDE.md`.
- **Removed or changed in 4.3.** Transient non-exclusive queues (non-durable and
  non-exclusive) are rejected; global QoS (`basic.qos` with `global=true`) is
  rejected, so use per-consumer prefetch; classic queue v1 storage
  (`x-queue-version=1`) is removed, though AmazonMQ has enforced v2 since 3.12;
  and `consumer_timeout` no longer applies to classic queues (it still applies to
  quorum queues). Quorum queue priority becomes strict (levels 0-31), so
  lower-priority messages can starve.
- **From 4.2 on.** Clients using `amqplib` older than 0.10.7, or a `frame_max`
  below 8192, cannot connect, and the default resource limits below apply.
- **No per-queue CloudWatch metrics.** Broker-level and per-node metrics remain;
  for per-queue data use the Prometheus endpoint (RabbitMQ 4.2+), served over
  HTTPS on ports 16001-16003 with the broker's credentials. The `endpoints`
  output also lists that extra `https` endpoint on 4.x; the module picks the
  `amqps://` entry for `amqp_endpoint`, `port` and the Helm values, so the
  ordering of the list does not matter. Scraping it from inside the VPC needs a
  matching security-group ingress rule, which this module does not add.
- **Lower default resource limits.** For `CLUSTER_MULTI_AZ` on `mq.m7g.large`:
  500 connections and 1,500 channels per node, 10 consumers per channel, 1,000
  queues, 50 vhosts, 512 KiB (524288-byte) maximum message size. For
  `SINGLE_INSTANCE` on `mq.m7g.large`: 1,500 connections, 4,500 channels, 1,000
  queues. `mq.m7g.medium` is lower still (cluster: 100 connections, 300 channels,
  100 queues). `SINGLE_INSTANCE` on `mq.m7g.medium` (every dev example): 100
  connections, 500 channels, 10 consumers per channel, 500 queues, 10 vhosts.
  Limits are changed through a broker configuration, which this module manages
  from the `resource_limits` input (see "Resource limits" below). On
  `mq.m7g.medium`, 10 vhosts is also the hard maximum: no configuration can
  raise `vhost_max` above 10 there (AWS page `rabbitmq-resource-hard-limit.html`).
  Anything that creates a vhost per product or per tenant counts against it;
  Tenant Manager, for one, creates vhosts for the tenants it onboards. The full
  tables are on the AWS page "Amazon MQ for RabbitMQ default resource limits".
- **512 KiB maximum message size.** 3.13 accepted messages up to 128 MiB
  (134217728 bytes; AWS writes it as 128 MB); 4.x
  defaults to 524288 bytes and answers a larger publish with `406
  PRECONDITION_FAILED - message size ... is larger than configured max size
  524288`. Pix DICT reconciliation buckets, Reporter filters and Midaz
  transaction events can exceed that, so the module's `resource_limits` default
  raises `max_message_size` to 134217728 (128 MiB, the AWS maximum on every
  `mq.m7g` size).
- **Disk per node.** `SINGLE_INSTANCE` on every `mq.m7g.*` size gets a fixed
  200 GB volume. `CLUSTER_MULTI_AZ` defaults per node are 5 GB (medium), 15 GB
  (large) and 25 GB (xlarge), with a maximum of 25, 75 and 125 GB. AWS lets
  you set the size on 4.x cluster brokers (`storageSize`, multiples of 5 GB), but the
  `aws_mq_broker` resource has no argument for it in any released provider
  version (an open provider pull request, #49010, proposes `storage_size`). The
  module therefore does not wire it: brokers get the default disk, and changing
  it means the console, CLI or API, outside Terraform.
- **`auto_minor_version_upgrade` must stay `true`.** AWS requires it for RabbitMQ
  3.13 and above. The module default is `true`; the provider's own default is
  `false`.

Existing 3.13 brokers stay as they are only if their tfvars pin
`engine_version = "3.13"` and their current `host_instance_type`. See
`docs/UPGRADE-GUIDE.md` for the upgrade path.

### Resource limits

From RabbitMQ 4, AWS sets resource limits only through a broker configuration
(cuttlefish lines, `key = value`), which must be associated with the broker and
applied by a reboot. The module does that from `resource_limits`
(`map(number)`):

```hcl
resource_limits = {
  max_message_size = 134217728 # module default: 128 MiB, the 3.13 behaviour
  connection_max   = 2000      # mq.m7g.large or larger: mq.m7g.medium caps
  vhost_max        = 20        # connection_max at 300 and vhost_max at 10
}
```

- Keys: `connection_max`, `channel_max_per_node`, `cluster_queue_limit`,
  `vhost_max`, `runtime_parameters.limits.shovel`, `cluster_exchange_limit`,
  `consumer_max_per_channel`, `max_message_size`. Anything else fails
  validation; values must be non-negative integers and `max_message_size` must
  be between 1 and 134217728. Values above the hard maximum of the instance size
  are rejected by AWS, not by the module.
- **Setting it replaces the default.** `resource_limits` is a map variable, so a
  value you set replaces the whole default map instead of merging with it. Keep
  `max_message_size = 134217728` in it when you add other keys, or the broker
  falls back to the 4.x default of 512 KiB.
- **Shared mode.** In `mode = "shared"` the module creates nothing, so
  `resource_limits` is ignored; the shared broker's limits come from
  `products/shared-resources/rabbitmq` `resource_limits`.
- It renders one `aws_mq_configuration` (engine `RabbitMQ`, the module's
  `engine_version`) and attaches its latest revision to the broker. This happens
  only when the engine major is 4 or higher: a 3.x broker gets no configuration
  (4.x content does not belong on a 3.x broker). `{}` creates no configuration and
  leaves AWS defaults. Output `configuration_id` is `null` when none exists.
- **Reboot.** A new revision takes effect only on a broker reboot. The
  `hashicorp/aws` provider calls `RebootBroker` after `UpdateBroker` when
  `apply_immediately = true` (a brief outage, one node at a time in a cluster);
  with `false` the revision waits for the next maintenance window reboot, and
  `terraform plan` shows the diff until then.
- **Engine bump.** `engine_version` is immutable on `aws_mq_configuration`, so a
  4.2 to 4.3 bump replaces it (`create_before_destroy`): the new configuration
  is created and the broker is switched to it in the same call as the engine
  change. This sequence is **untested against AWS** and AWS does not document
  it. The engine version is part of its name so both can coexist. The old
  configuration is **kept in AWS** (`skip_destroy = true`): Terraform drops it
  from state and never deletes it. With `apply_immediately = false` (every stg
  and prd example, and the shared-resources default) the provider does not
  reboot the broker, so the old configuration is still the broker's current one
  until the maintenance window, and AWS answers `DeleteConfiguration` with 409
  "Configuration ID is already in use". Deleting it would fail the apply and
  leave a deposed object in state (the provider retries the 409 from provider
  6.56.0 on; earlier versions fail at once, and the module allows >= 6.42.0).
  Remove retired configurations by hand once no broker uses them. For the same
  reason `terraform destroy` leaves the `<broker>-<version>` configurations in
  AWS: delete them by hand after the broker is gone.
- **Emptying the map later.** Going to `{}` drops the configuration from state
  and leaves it in AWS; it does not detach it from a broker that already uses
  it. Set the keys to the values you want (for instance the AWS defaults)
  rather than removing them.
- **A broker already on 4.x.** The first apply after adopting this module
  creates the configuration and attaches it: `UpdateBroker`, then `RebootBroker`
  when `apply_immediately = true` (the dev default, an unannounced outage), or
  at the maintenance window reboot when `false`. It **replaces** any
  configuration attached outside Terraform, so keys set there (for example a
  `connection_max` raised in the console) are lost. Read that configuration
  first: `describe-broker` gives its id and revision under
  `Configurations.Current`, and `aws mq describe-configuration-revision` returns
  the content (`Data` is base64). If it holds only the limit keys above, copy
  them into `resource_limits` and run the apply in a window. If it holds
  anything else, it is an **externally configured broker** (3.13 or 4.x,
  configuration attached outside Terraform): any key other than the limit keys,
  such as `consumer_timeout` at another value, `heartbeat` or OAuth 2.0, LDAP or
  mTLS settings. Keys at their AWS default values do not count: a configuration
  whose only keys are `secure.management.http.headers.enabled = true` and
  `consumer_timeout = 1800000` (the AWS defaults, and what the revision AWS
  generates for a broker created without one is expected to hold) is not
  external. The module configuration leaves both keys out, so the same defaults
  apply after it is attached (inferred, untested against AWS).
  Check this before the first apply, and before step 1 of an in-place upgrade on
  3.13. Keep `resource_limits = {}` on an external broker permanently and set
  `max_message_size` in its own configuration with the AWS CLI: the module
  cannot render those keys and attaching its configuration would drop them.
  Never restore the map on such a broker. The procedure, including the publisher
  gate (its own configuration id and revision as `Configurations.Current`, no
  `Pending`), is in `docs/UPGRADE-GUIDE.md` under "Externally configured
  brokers: the path outside Terraform".
- **When to use `{}`.** A 3.13 broker never gets a configuration (the module
  skips it below 4.x), so while the broker is on 3.13 the default is harmless and
  nothing needs changing. Use `resource_limits = {}` in three temporary cases.
  None is a documented AWS rule and none has been run against AWS, so treat them
  as precautions: the apply that moves `engine_version` from 3.13 to 4.2, the apply
  that moves it from 4.2 to 4.3, and a first apply on a broker already on 4.x that
  you want to run apart from attaching the configuration. Without `{}` the engine
  change and the configuration change go in the same `UpdateBroker` call. With
  `{}` the broker block keeps the configuration it already has (it is optional
  and computed), so the engine change carries the broker's current configuration
  unchanged. On a module-managed broker, restore the map in the next apply, once
  the broker reports the new version. See `docs/UPGRADE-GUIDE.md`. The fourth
  case is permanent: an externally configured broker keeps `{}` for good, and
  the restore rule does not apply to it.

## Fixes applied during the migration

| Legacy | Now | Why |
|---|---|---|
| `var.deployment_mode` | `var.broker_deployment_mode` | Collided semantically with the contract's `mode`. See above. |
| secret `"${local.name}/amazonmq-password"` (carried the `-single`/`-cluster` suffix) | `"${module.naming.name}/password"` | Uniform path across datastore modules, and suffix-free so shared mode can resolve it. |
| No DNS record at all | still no DNS record | An intermediate revision of this module added a `rabbitmq.{product}` CNAME in a private zone, on the argument that the broker id is part of the AWS hostname. It was reverted: the broker certificate covers `*.mq.{region}.on.aws`, AmazonMQ exposes no plaintext listener, so an alias in front of the broker fails hostname verification on the AMQPS handshake — and Helm values are generated from `terraform output` on every deploy, so there was no hardcoded host being protected. The pre-v2 stack was right to have none. |
| `var.name` free-form | `product` + `environment` | Naming contract. |
| `environment` with `default = "<environment>"` | required, validated `dev\|stg\|prd` | The placeholder default applied literally when unset. |
| SG name from the suffixed `local.name` | `{product}-{env}-rabbitmq-sg` | Stable across a topology change. |
| Ingress with `ip_protocol = "-1"` | `tcp` on `5671` (AMQPS), plus `443` when `enable_console_ingress` | `-1` is **every protocol on every port**. The other four datastore modules scope by port; this one now does too. AMQPS and the management console listen on exactly those two ports; on RabbitMQ 4.2+ the Prometheus endpoint also listens on 16001-16003, which this module does not open. |
| `allow_vpc_cidr_ingress` widened unconditionally | fallback only, see **Ingress** below | A caller who passed a restricted allow list still got the whole VPC CIDR, public subnets included, and believed they had restricted the broker. |

Behaviour deliberately preserved: no egress rule is declared (the pre-v2 stack
did not declare one either), the management console stays reachable from the same
ingress sources (`enable_console_ingress` defaults to `true`, which is what the
`-1` rules allowed implicitly), and `apply_immediately` plus the general log
export default to `true`.

## AmazonMQ endpoints carry a scheme

AmazonMQ does not return a bare host. It returns
`amqps://b-1234abcd-....mq.us-east-2.on.aws:5671`. The module parses that string
— in both modes, through the same code path — and exposes each piece:

| Output | Value | Use it when |
|---|---|---|
| `endpoint` | `b-1234....mq.us-east-2.on.aws` | Helm `RABBITMQ_HOST`. Raw AWS host, no scheme, no port. |
| `port` | `5671` | Helm `RABBITMQ_PORT`. |
| `amqp_endpoint` | `amqps://b-1234....mq.us-east-2.on.aws:5671` | You want the URI exactly as AWS reports it. |

**Every component talking to AmazonMQ must set `RABBITMQ_URI: "amqps"` in its Helm
values** (see the repository README) - AmazonMQ exposes no plaintext AMQP
listener, only AMQPS on 5671.

**TLS is why there is no alias.** The broker certificate covers
`*.mq.<region>.on.aws` and the client always speaks AMQPS, so any name outside
that wildcard fails hostname verification. That is why `endpoint` is the raw AWS
host in both modes, why there is no `dns_name` output, and why no private zone
exists anywhere in this repository.

## Modes

- **`dedicated`** (default) - creates everything above.
- **`shared`** - creates nothing. Resolves the broker owned by
  `products/shared-resources/rabbitmq` (same module, `product = "shared"`), **by name**:
  - `endpoint`, `port`, `amqp_endpoint`, `endpoints`, `console_url`,
    `identifier`, `arn`, `broker_deployment_mode` and `is_cluster_mode` via
    `data "aws_mq_broker"` on `shared_broker_name`;
  - secret via `data "aws_secretsmanager_secret"` on
    `shared-{env}-rabbitmq/password` (override with `shared_secret_name`);
  - `security_group_id` is `null` — opening the shared broker is the
    shared-resources/rabbitmq ingress' job.

`console_url` is not null in shared mode; whether it is *reachable* still
depends on the ingress shared-resources/rabbitmq declared.

Note the two prefixes in `infra-base`: the foundation keeps `lerian-`
(`lerian-{env}-vpc`, `lerian-{env}-eks`), while the shared datastore tier uses
`shared-`. The `shared-` prefix only exists where a `dedicated` counterpart also
exists; the VPC and the cluster have none.

### `shared_broker_name`: the topology suffix has to be declared

RabbitMQ is the one datastore where the shared name is not simply
`shared-{env}-rabbitmq`. `append_deployment_suffix` is `true` on both sides, so
the shared broker is `shared-{env}-rabbitmq-single` **or**
`shared-{env}-rabbitmq-cluster` depending on the topology shared-resources/rabbitmq
deployed.

`data "aws_mq_broker"` matches the name **exactly**, and the AWS provider ships
no list/filter data source for MQ — so the suffix cannot be discovered, it has
to be declared:

| Variable | Default | Notes |
|---|---|---|
| `shared_broker_name` | `""` → derives `shared-{env}-rabbitmq-single` | Matches the shared-resources/rabbitmq **dev** tfvars (`SINGLE_INSTANCE`). |

`stg` and `prd` ship `CLUSTER_MULTI_AZ`, so a shared consumer there must pass
`shared_broker_name = "shared-{env}-rabbitmq-cluster"`. Getting it wrong is
loud, not silent: the plan fails naming the broker it searched for. The secret
is unaffected either way — it never carries the suffix.

## Inputs

### Contract

| Name | Type | Default | Description |
|---|---|---|---|
| `product` | string | - | Product owning the broker. `shared` for shared-resources/rabbitmq. |
| `environment` | string | - | `dev`, `stg` or `prd`. Validated. |
| `mode` | string | `"dedicated"` | `dedicated` or `shared`. Validated. Not the broker topology. |
| `extra_tags` | map(string) | `{}` | Merged on top of the standard Lerian tags. |
| `vpc_name` | string | `""` | `tag:Name` of the VPC. Empty derives `lerian-{env}-vpc`. |
| `subnet_tag_type` | string | `"database"` | `tag:Type` used to pick subnets. The pre-v2 stack used `private`. |

### Shared mode

| Name | Type | Default | Description |
|---|---|---|---|
| `shared_broker_name` | string | `""` | Broker name resolved in shared mode. Empty derives `shared-{env}-rabbitmq-single`. The topology suffix cannot be discovered — see above. |
| `shared_secret_name` | string | `""` | Secret name resolved in shared mode. Empty derives `shared-{env}-rabbitmq/password`. |

### Ingress

**One rule, worded identically in all five Lerian datastore modules.**

- **Any** entry in `allowed_cidr_blocks` **or** `allowed_security_group_ids` →
  exactly those sources are allowed and **nothing else**. The VPC CIDR is never
  added on top. A caller who restricts, restricts.
- **Both** lists empty → fall back to the VPC CIDR when
  `allow_vpc_cidr_ingress` is `true` (the behaviour the pre-v2
  `examples/aws/amazonmq` stack had, kept so a migrated stack does not silently
  lose connectivity), or to
  **no ingress rule at all** when it is `false`.
- Rules are always scoped to a port, never to a whole protocol.
- `check "ingress_is_reachable"` warns at plan time whenever the resolved set
  comes out empty, so an unreachable broker is never silent.

| Name | Type | Default | Description |
|---|---|---|---|
| `allowed_security_group_ids` | `list(string)` | `[]` | Security group IDs allowed on the broker ports. Non-empty disables the VPC CIDR fallback. |
| `allowed_cidr_blocks` | `list(string)` | `[]` | CIDR blocks allowed on the broker ports. Non-empty disables the VPC CIDR fallback. |
| `allow_vpc_cidr_ingress` | `bool` | `true` | **Fallback only.** VPC CIDR, applied only when both lists above are empty. |
| `port` | `number` | `5671` | AMQPS. The only AMQP listener AmazonMQ exposes for RabbitMQ - there is no plaintext `5672`, which is why `RABBITMQ_URI` must be `amqps`. |
| `console_port` | `number` | `443` | RabbitMQ management console and management HTTP API, served over HTTPS. |
| `enable_console_ingress` | `bool` | `true` | Also open `console_port` to the resolved sources. `false` narrows the broker to AMQPS only. |

Every resolved source gets one rule per port in the `ingress_ports` output —
`[5671]` or `[5671, 443]`.

> Both of these are behaviour changes. Ingress used to be written with
> `ip_protocol = "-1"`, which allowed **every protocol on every port** from each
> source, and `allow_vpc_cidr_ingress` used to widen to the whole VPC CIDR even on
> top of a restricted allow list.

### Broker engine and sizing

| Name | Type | Default | Description |
|---|---|---|---|
| `broker_deployment_mode` | string | `"CLUSTER_MULTI_AZ"` | `SINGLE_INSTANCE` or `CLUSTER_MULTI_AZ`. Validated. AmazonMQ topology. |
| `append_deployment_suffix` | bool | `true` | Append `-single` / `-cluster` to the broker name. |
| `engine_type` | string | `"RabbitMQ"` | The preconditions assume RabbitMQ. |
| `engine_version` | string | `"4.3"` | RabbitMQ version as major.minor. 4.x requires an `mq.m7g.*` instance type (precondition-enforced). Existing 3.13 brokers must pin `"3.13"`. |
| `host_instance_type` | string | `"mq.m7g.large"` | RabbitMQ 4.x runs only on `mq.m7g.*`; `mq.m5.*` is accepted only for a broker pinned to 3.13. Both work in both modes. Smallest is `mq.m7g.medium`. Precondition-enforced. |
| `resource_limits` | map(number) | `{ max_message_size = 134217728 }` | RabbitMQ 4.x resource limits, applied through an `aws_mq_configuration` (engine major >= 4 only). Default keeps the 3.13 128 MiB message size over the 4.x default of 512 KiB. A map you set replaces the default. `{}` creates no configuration; use it in the three temporary cases under "Resource limits" (the 3.13 to 4.2 apply, step 5a of the 4.2 to 4.3 upgrade, and a first apply on a broker already on 4.x that you want to run apart from attaching the configuration; restore the map afterwards) and permanently for an externally configured broker, whose configuration holds keys the module cannot render (the map is never restored there). A change needs a broker reboot (done by the provider when `apply_immediately = true`). See "Resource limits". |
| `publicly_accessible` | bool | `false` | Public access to the broker. |
| `auto_minor_version_upgrade` | bool | `true` | Automatic patch upgrades in the maintenance window. Must stay `true`: AWS requires it for RabbitMQ 3.13 and later. |
| `apply_immediately` | bool | `true` | Skip the maintenance window. |
| `enable_general_logs` | bool | `true` | Export the general log to CloudWatch. |
| `mq_admin_user` | string (sensitive) | `"rabbitmqadmin"` | Administrator username. |

## Outputs

| Name | Description |
|---|---|
| `mode` | `var.mode`, echoed. |
| `endpoint` | Raw AWS broker host, no scheme, no port — `RABBITMQ_HOST`. Populated in **both** modes. |
| `port` | AMQPS port, `5671`, parsed from the endpoint AWS reports in both modes. |
| `security_group_id` | Broker SG. `null` in shared mode. |
| `secret_arn` | ARN of the password secret. |
| `secret_name` | Name of the password secret. |
| `configuration_id` | ID of the `aws_mq_configuration` carrying `resource_limits`; `null` when none is created. |
| `identifier` | Broker id (`b-xxxxxxxx`). In shared mode, the id of the resolved shared broker. |
| `amqp_endpoint` | Full `amqps://host:5671` URI, in both modes. |
| `console_url` | RabbitMQ management console URL, in both modes. Reachability depends on the `enable_console_ingress` rules of whoever owns the broker. |
| `endpoints` | Every endpoint AWS reports, in both modes. No stable primary in cluster topology. On RabbitMQ 4.2+ this also includes the Prometheus https endpoint; use `amqp_endpoint` for AMQPS. |
| `ingress_ports` | Ports the security group actually opens: `[5671]`, or `[5671, 443]` with `enable_console_ingress`. |
| `broker_name` | Broker name as it exists in AWS, suffix included. In shared mode, the exact string the lookup used. |
| `broker_deployment_mode` | Topology. Read from the resolved broker in shared mode. |
| `is_cluster_mode` | `true` when `CLUSTER_MULTI_AZ`. Derived from the resolved broker in shared mode. |
| `arn` | Broker ARN. Resolved from the shared broker in shared mode. |
| `admin_username` | Administrator username (sensitive). Echoed from `mq_admin_user` — the MQ data source reports users as an unordered set, so in shared mode this is what the caller declared, not a read of the shared broker. |

The first seven are the uniform datastore contract and are identical across
`postgres-rds`, `mongodb-documentdb`, `valkey-elasticache`, `rabbitmq-amazonmq`
and `streaming-msk`.

## The generated password is URL-safe by construction

`random_password.master` draws from **alphanumerics plus `-` `_` `.` `~`** at
**32 characters**. That symbol set is the RFC 3986 §2.3 *unreserved* production
— the characters that carry no syntactic meaning anywhere in a URI and so never
need percent-encoding.

**This is deliberate and it is not a style choice. Do not widen it.**

There is no non-URL consumer of this password. The AMQP contract across this
fleet is a connection **string**, never a host/user/password triple:

| Consumer | How the password reaches it |
|---|---|
| `br-sfn` (`correios` rail) | `correios.secrets.RABBITMQ_URL` — `amqps://<user>:<password>@<endpoint>:5671/`, a URL by construction. The chart states the rule for its Postgres sibling in the same words: *"passwords must be URL-safe (no `@ : / ? # %`)"* |
| `plugin-br-pix-switch` | `RABBITMQ_URI` |
| `plugin-br-bank-transfer` | `amqp://bank_transfer:$(RABBITMQ_PASSWORD)@…` (`templates/configmap.yaml:168`), assembled through Kubernetes `$(VAR)` expansion — escaping is structurally impossible on that path |

The previous set was `!#$%^&*()-_+{}<>?`. Three of its members break a URL, each
differently: `#` truncates at the fragment so the vhost is silently dropped, `%`
opens an invalid percent-escape, `?` starts the query string. At 16 characters
over ~17 symbols, drawing at least one was the **likely** outcome — an
intermittent connection failure that reproduces on roughly every other rebuild
and points at nothing.

Entropy went **up**, not down: 32 characters over the 66-symbol alphabet is
~193 bits against the ~101 bits the old 16-character password carried.

### Engine limits this was checked against

AmazonMQ carries the **strictest** rule of the four datastore modules — the only
one with an enforced complexity requirement.

| Constraint | AmazonMQ RabbitMQ `User.password` | This module |
|---|---|---|
| Length | ≥ 12, no documented maximum | 32 |
| Forbidden | `,` `:` `=` | none emitted |
| Complexity | **"must contain at least 4 unique characters"** — a hard API rule | satisfied *deterministically*: `min_lower`/`min_upper`/`min_numeric`/`min_special` = 2 each guarantees one distinct character from each of four classes, whatever the draw |

That last row is why the `min_*` floors in this module are load-bearing rather
than decorative. Removing them makes the constraint merely probable.

> Adjacent, so it does not get rediscovered: the AmazonMQ RabbitMQ **username**
> must not contain a tilde. Only the password is generated here, so nothing in
> this module trips that — but do not paste this character set into a username
> generator.

> **Sibling modules differ on purpose.** `postgres-rds` and `mongodb-documentdb`
> use the same `-_.~`. `valkey-elasticache` uses **`-` alone**, because the
> ElastiCache AUTH token is governed by an *allowlist* (`! & # $ ^ < > -`)
> rather than a blocklist, and `-` is its only member that is also RFC 3986
> unreserved. See that module's README.

### Changing this rotates the password

`length`, `override_special` and the `min_*` floors are all inputs to
`random_password`, so editing any of them **regenerates the value**. It flows
into the broker user (the `user` block of `aws_mq_broker.main`), so the next
`apply` rotates the admin credential.

Plan for it rather than discovering it: the new value lands in
`{product}-{env}-rabbitmq/password`, and any workload holding the old one keeps
failing authentication until External Secrets resyncs the Kubernetes Secret and
the pods restart. Roll it in a maintenance window, dev first.

## Usage - dedicated

Dev, cheapest viable shape (single instance, `mq.m7g.medium` — the smallest type
AWS still creates for RabbitMQ):

```hcl
module "rabbitmq" {
  source = "../_modules/rabbitmq-amazonmq"

  product     = "midaz"
  environment = var.environment

  broker_deployment_mode = "SINGLE_INSTANCE"
  host_instance_type     = "mq.m7g.medium"
}
```

Production shape (3-node cluster):

```hcl
module "rabbitmq" {
  source = "../_modules/rabbitmq-amazonmq"

  product     = "midaz"
  environment = var.environment

  broker_deployment_mode = "CLUSTER_MULTI_AZ"
  host_instance_type     = "mq.m7g.large"
}
```

Helm values wiring:

```yaml
RABBITMQ_HOST: <module.rabbitmq.endpoint>   # b-1234abcd-....mq.us-east-2.on.aws
RABBITMQ_PORT: "5671"
RABBITMQ_URI: "amqps"                       # mandatory for AmazonMQ
```

## Usage - shared

```hcl
module "rabbitmq" {
  source = "../_modules/rabbitmq-amazonmq"

  product     = "midaz"
  environment = var.environment
  mode        = "shared"

  # dev: the default already derives shared-dev-rabbitmq-single.
  # stg/prd run CLUSTER_MULTI_AZ, so declare the suffix there:
  # shared_broker_name = "shared-${var.environment}-rabbitmq-cluster"
}
```

Resolves the `shared-{env}-rabbitmq-{single|cluster}` broker and the
`shared-{env}-rabbitmq/password` secret. Requires `products/shared-resources/rabbitmq`
to have been applied with RabbitMQ enabled. `broker_deployment_mode` is ignored
in this mode - the shared broker's topology is whatever shared-resources/rabbitmq chose,
and it is reported back through the `broker_deployment_mode` output.

## Further reading

- `docs/UPGRADE-GUIDE.md` - upgrading an existing 3.13 broker to RabbitMQ 4.x,
  and single-instance to cluster migration (destructive; read the warnings).
- `docs/CLUSTER-MODE-SUPPORT-TEST.md` - the real-AWS test report that validated
  the topology logic this module preserves.
