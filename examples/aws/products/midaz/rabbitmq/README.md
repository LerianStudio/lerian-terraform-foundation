# products/midaz/rabbitmq

Message broker for the midaz ledger. Root stack over
[`_modules/rabbitmq-amazonmq`](../../../_modules/rabbitmq-amazonmq).

One root, one datastore, one state file. See [`../README.md`](../README.md) for
the product-level picture: deploy order, the shared-vs-dedicated model, and the
full Helm mapping.

| | |
|---|---|
| Module | `../../../_modules/rabbitmq-amazonmq` |
| State key | `aws/products/midaz/rabbitmq/terraform.tfstate` |
| Creates | `midaz-{env}-rabbitmq-single` or `-cluster` (AmazonMQ broker) |
| Secret | `midaz-{env}-rabbitmq/password` |
| Chart target | `ledger.configmap` (`RABBITMQ_*`) |

The CRM deployment has no RabbitMQ variables.

## Run it

```bash
cd examples/aws/products/midaz/rabbitmq

terraform init \
  -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/midaz/rabbitmq/terraform.tfstate"

cp envs/dev.tfvars-example envs/dev.tfvars   # then edit
terraform plan  -var-file=envs/dev.tfvars -out=tfplan
terraform apply tfplan
```

`../../../` is **three** levels up and lands on `examples/aws`, where both
`backend/` and `_modules/` live. Verified with `terraform init`.

Prerequisites: `infra-base/vpc`. `infra-base/eks` is optional at apply time —
see *Ingress* below.

An AmazonMQ broker replacement is the slowest apply of the four midaz datastores.
Per-service state means it never blocks an RDS parameter change — which is the
clearest single argument for the one-root-per-service layout.

## Two things called "mode"

They are unrelated and the confusion is worth pre-empting:

| Variable | Values | Meaning |
|---|---|---|
| `mode` | `dedicated` / `shared` | The **Lerian sharing contract**: does this stack create the broker, or resolve one that already exists? |
| `broker_deployment_mode` | `SINGLE_INSTANCE` / `CLUSTER_MULTI_AZ` | The **AWS topology** of the broker. |

The broker *name* carries the topology suffix (`-single` / `-cluster`); the
secret and the security group never do. That is what lets a consumer resolve the
**secret** without knowing the topology, and what makes a
`SINGLE_INSTANCE -> CLUSTER_MULTI_AZ` migration a side-by-side procedure — see
the module's `docs/UPGRADE-GUIDE.md`. Keep `append_deployment_suffix = true`.
The **broker** lookup is the one that does need the suffix declared — see
*Shared mode* below.

## What this root decides

The module already resolves the VPC and the subnets by itself. This root exists
for three things the module cannot do:

1. **Derive the cross-stack names.** `lerian-{env}-vpc` and `lerian-{env}-eks`.
   Note the `lerian` prefix on both: they belong to `infra-base`, not to midaz.
   That is also why this root does **not** call the `naming` module.
2. **Compute the ingress allow list.**
3. **Translate to the chart**, which for RabbitMQ means splitting the broker URI
   AmazonMQ reports into the scheme/host/port triple the chart wants — see below.

It creates no AWS resource of its own.

## Ingress

Identical to the sibling roots, because it is literally the same code: resolved
by [`_modules/product-network`](../../../_modules/product-network), called here
as `module.network` with `enabled = var.mode == "dedicated"` — `var.mode`, the
Lerian sharing axis, **not** `var.broker_deployment_mode`. `Type=private` subnet
CIDRs plus the EKS node security group, matched by
`tag:Name = "lerian-{env}-eks-node"`; `check "eks_node_security_group_resolved"`
lives in that module and warns while the lookup is empty. See its README for the
plural-data-source rule and the deploy-order window it covers.

> `var.subnet_tag_type` (`"database"`) selects the subnets the **broker is
> placed in** and goes to `rabbitmq-amazonmq` only. `product-network` keeps its
> own default (`"private"`), the subnets whose CIDRs become **ingress**.

The "nothing can reach this broker at all" case is **not** re-asserted here: the
module already carries `check "ingress_is_reachable"` for it.

Ingress is scoped to two ports: AMQPS (5671) and, while
`enable_console_ingress` is true, the management console (443). Turning the
console off does not just hide the web UI — the ledger's
`RABBITMQ_HEALTH_CHECK_URL` targets the management HTTP API on that port, so it
breaks the chart's broker health check too. The exposure is bounded by the
ingress allow list, not by the port list; leave it on.

## `RABBITMQ_HOST` is the raw broker host

Always, in both modes, with no switch to flip.

AmazonMQ for RabbitMQ publishes **no plaintext AMQP listener**. The client always
speaks AMQPS, and the broker's TLS certificate covers `*.mq.{region}.on.aws` and
nothing else, so any alias in front of the broker fails hostname verification.
That leaves exactly one host that works, which is why `helm_values` emits
`endpoint` and this root offers no alternative.

The cost is real and worth stating: replacing the broker changes
`RABBITMQ_HOST`, so a replacement is a Helm values change. `terraform output`
regenerates the value on every deploy, so nothing is hardcoded — but the release
does have to be re-rendered.

`endpoint` is the host alone, with no scheme and no port; `amqp_endpoint` is the
full `amqps://host:5671` URI for clients that want a single connection string.

## The two port variables are named backwards

Not a typo in `outputs.tf`. This is the chart's own convention, and the ledger's
init container reads them this way:

| Chart variable | What it actually holds | Value here |
|---|---|---|
| `RABBITMQ_PORT_HOST` | the AMQP(S) port | `5671` |
| `RABBITMQ_PORT_AMQP` | the management HTTP port | `443` |

(Upstream RabbitMQ defaults are 5672 and 15672; AmazonMQ serves AMQPS on 5671 and
the management API over HTTPS on 443.)

## `RABBITMQ_URI` and `RABBITMQ_PROTOCOL` are schemes

Neither is a URI.

- `RABBITMQ_URI = "amqps"` is **mandatory**. The chart default is `"amqp"`, which
  cannot connect to AmazonMQ at all.
- `RABBITMQ_PROTOCOL = "https"` drives `RABBITMQ_HEALTH_CHECK_URL`. The chart's
  `https` branch deliberately omits the port (`printf "%s://%s"`), which is
  correct for 443.

## Instance types

RabbitMQ 4.x, which is the default `engine_version` in this root (`"4.3"`), runs
only on the `mq.m7g.*` family, in every size and in both deployment modes:

```
mq.m7g.medium mq.m7g.large   mq.m7g.xlarge   mq.m7g.2xlarge
mq.m7g.4xlarge mq.m7g.8xlarge mq.m7g.12xlarge mq.m7g.16xlarge
```

`mq.m5.*` is accepted only for a broker still pinned to `3.13`. AWS stops creating
3.13 and `mq.m5` RabbitMQ brokers on 2027-02-08 and retires `mq.m5` for RabbitMQ on
2027-03-22. The module catches a 4.x `engine_version` on any other type with a
plan-time precondition.

`mq.t3.micro` is not an option for RabbitMQ: AWS no longer creates RabbitMQ
brokers on it, and existing ones reached end of support on 2026-10-01. `mq.t2.*`
is not offered for RabbitMQ. (Earlier revisions of this repo defaulted dev to
`mq.t3.micro`.)

Every size supports **both** deployment modes, so the topology never narrows the
choice. `mq.m7g.medium` is the smallest RabbitMQ type AWS still creates, which is
why dev uses it.

That is why dev is `SINGLE_INSTANCE` and stg/prd are `CLUSTER_MULTI_AZ`: the
saving in dev is the **node count** — one broker instead of three — not a cheaper
instance type, because AmazonMQ has no cheap RabbitMQ type to offer.

An environment whose broker still runs 3.13 keeps its own `envs/<env>.tfvars`,
which must pin `engine_version = "3.13"` and its `host_instance_type`
explicitly: AWS rejects a direct 3.13 to 4.3 upgrade (the path is 3.13 to 4.2 to
4.3, after the move to `mq.m7g.*`). A broker already on 4.x must pin its current
version (for example `"4.2"`) until you choose to move it, and must never be
pinned back to 3.13: AWS rejects downgrades. For the 4.x behaviour changes and
the upgrade steps see the module README and `docs/UPGRADE-GUIDE.md` of
`examples/aws/_modules/rabbitmq-amazonmq`.

**Resource limits.** RabbitMQ 4.x caps a message at 512 KiB by default (3.13
accepted 128 MiB, 134217728 bytes) and sets its other limits through a broker
configuration. The `resource_limits` variable, passed to the module, renders
that configuration; the default raises `max_message_size` to 134217728 (128 MiB,
the AWS maximum), which keeps the 3.13 behaviour. The map you set replaces the
default instead of merging with it: a map with only `connection_max` loses the
128 MiB message size, so keep `max_message_size = 134217728` in the map next to
`connection_max`, `vhost_max` or any other key the module documents. Ignored in
`mode = "shared"`: the shared broker's limits are set by
`products/shared-resources/rabbitmq` `resource_limits`. A change is applied by a
broker reboot, which the provider performs when `apply_immediately = true`; with
`apply_immediately = false` (the stg and prd examples) it waits for the
maintenance window and `terraform plan` shows a diff until then. A 3.13 broker
never gets a configuration, so the default is harmless while the broker is on
3.13 and nothing needs changing. Use `resource_limits = {}` in three temporary
cases. None is a documented AWS rule and none has been run against AWS, so treat
them as precautions: the apply that moves `engine_version` from 3.13 to 4.2, the
apply that moves it from 4.2 to 4.3, and a first apply on a broker already on
4.x that you want to run apart from attaching the configuration. On a
module-managed broker, restore the map in the next apply, once the broker
reports the new version (see the module `docs/UPGRADE-GUIDE.md`, steps 3 to 5).
A fourth case is permanent: an externally configured broker (3.13 or 4.x, its
current configuration attached outside Terraform and holding keys the module
cannot render, such as `consumer_timeout` at another value, `heartbeat`, OAuth
2.0, LDAP or mTLS settings) keeps `{}` for good, and the restore rule does not
apply to it. A configuration holding only AWS's generated defaults
(`secure.management.http.headers.enabled = true`, `consumer_timeout = 1800000`)
is not external. Read the broker's current configuration content
(`describe-broker` `Configurations.Current`, then
`describe-configuration-revision`) before the first apply and before step 1 of
the in-place upgrade. Set `max_message_size` in the broker's own configuration
once it runs 4.x (limit keys exist on 4.x only; guide section "Externally
configured brokers: the path outside Terraform"). On a broker already on 4.x
that is not externally configured (its configuration holds only limit keys and
AWS's generated defaults), the first
apply attaches the module configuration and reboots the broker when
`apply_immediately` is true, replacing that configuration: copy its limits into
`resource_limits` first. On a 4.2 to 4.3 bump the old configuration stays in AWS
(`skip_destroy`); delete it by hand when no broker uses it.

## Users and passwords

The module creates **one** broker user (`mq_admin_user`). The chart wants two —
`RABBITMQ_DEFAULT_USER` (producer) and `RABBITMQ_CONSUMER_USER` (consumer). A
separate consumer user is created on the broker itself, outside Terraform; until
then the admin user serves both roles, and only `RABBITMQ_DEFAULT_USER` is
emitted.

`RABBITMQ_DEFAULT_PASS` and `RABBITMQ_CONSUMER_PASS` are marked `required` by the
chart and **fail the install when empty**. Wire them from `secret_name` through
External Secrets before the first release.

`RABBITMQ_VHOST` is not emitted. AmazonMQ creates the default `/` vhost, but
which vhost the ledger should use is a chart decision, and the chart default is
`""`.

## Outputs

Seven uniform contract names shared with every other Lerian datastore root —
`mode`, `endpoint`, `port`, `security_group_id`, `secret_arn`, `secret_name`,
`identifier` — plus `amqp_endpoint`, `console_url`, `endpoints`, `broker_name`,
`broker_deployment_mode`, `is_cluster_mode`, `arn`, `ingress_ports`,
`admin_username`, the cross-stack context, and `helm_values`.

`amqp_endpoint` is the full `amqps://host:5671` URI as AmazonMQ reports it — use
it when a client wants one connection string instead of the split
scheme/host/port the chart uses.

`admin_username` is read from the stack variable rather than from the module
output. The module marks its copy `sensitive`, and referencing it would redact
the entire `helm_values` map and defeat the handoff.

`endpoints` is a list: a RabbitMQ cluster has no stable primary, so ordering is
not guaranteed.

## Shared mode

`mode = "shared"` creates nothing and plans to zero resources. Every lookup is
gated on `mode == "dedicated"`. The module resolves the broker with
`data "aws_mq_broker"` and the secret `shared-{env}-rabbitmq/password` with
`data "aws_secretsmanager_secret"`, so `endpoint`, `port`, `endpoints` and
`broker_deployment_mode` come from the resolved broker. `security_group_id`
comes back `null`.

### `shared_broker_name` — the one input that is not derivable

This is the only shared-mode variable of the four midaz datastores, and the
reason is the topology suffix. `data "aws_mq_broker"` matches the name
**exactly** and the AWS provider ships no list/filter data source for MQ, so the
`-single` / `-cluster` half of the shared broker's name has to be **declared,
not discovered**.

| | |
|---|---|
| Default (`""`) | derives `shared-{env}-rabbitmq-single` |
| Matches | `products/shared-resources/rabbitmq/envs/dev.tfvars-example` (`SINGLE_INSTANCE`) |
| stg / prd | `products/shared-resources/rabbitmq/envs/{stg,prd}.tfvars-example` ship `CLUSTER_MULTI_AZ` — set `shared_broker_name = "shared-{env}-rabbitmq-cluster"` |

Getting it wrong is loud, not silent: the plan fails naming the broker it
searched for. The secret is unaffected either way — it never carries the suffix,
so it resolves whichever topology the shared tier runs.
