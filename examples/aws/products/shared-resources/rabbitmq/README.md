# products/shared-resources/rabbitmq

The **shared message broker tier**: one Amazon MQ for RabbitMQ broker per
environment, owned by `product = "shared"`, consumed by any number of products.

| | |
| --- | --- |
| Module | [`_modules/rabbitmq-amazonmq`](../../../_modules/rabbitmq-amazonmq) |
| Creates | `shared-{env}-rabbitmq-single` **or** `shared-{env}-rabbitmq-cluster` |
| Secret | `shared-{env}-rabbitmq/password` — **no topology suffix** |
| A consumer resolves it with | `data "aws_mq_broker"` on the broker name, **suffix included** |
| State key | `aws/products/shared-resources/rabbitmq/terraform.tfstate` |
| dev cost | `mq.m7g.medium`, SINGLE_INSTANCE — **~USD 100/month** |

**Optional, and there is no cheap broker.** RabbitMQ 4.x runs only on `mq.m7g.*`;
`mq.m5.*` is accepted only for a broker still pinned to 3.13. `mq.m7g.medium` is
the smallest RabbitMQ type AWS still creates: `mq.t3.micro` is closed to new
RabbitMQ brokers (existing ones reached end of support on 2026-10-01) and
`mq.t2.*` is not offered for RabbitMQ. The module asserts the type at plan time
rather than letting `CreateBroker` fail. dev's only lever is the node count.

New brokers start on RabbitMQ **4.3**. 4.x changes some client-visible behaviour
(quorum is the default queue type, non-durable non-exclusive queues and global
QoS are rejected, per-queue CloudWatch metrics are gone); the detail is in
[`_modules/rabbitmq-amazonmq`](../../../_modules/rabbitmq-amazonmq) and its
`docs/UPGRADE-GUIDE.md`. An environment whose broker still runs 3.13 keeps its
own `envs/<env>.tfvars`, which must pin `engine_version = "3.13"` and its
`host_instance_type` explicitly: AWS rejects a direct 3.13 to 4.3 upgrade (the
path is 3.13 to 4.2 to 4.3, after the move to `mq.m7g.*`). A broker already on
4.x must pin its current version (for example `"4.2"`) until you choose to move
it, and must never be pinned back to 3.13: AWS rejects downgrades.

**Resource limits.** RabbitMQ 4.x caps a message at 512 KiB by default (3.13
accepted 128 MiB, 134217728 bytes) and sets its other limits through a broker
configuration. The `resource_limits` variable, passed to the module, renders
that configuration; the default raises `max_message_size` to 134217728 (128 MiB,
the AWS maximum), which keeps the 3.13 behaviour. The map you set replaces the
default instead of merging with it: a map with only `connection_max` loses the
128 MiB message size, so keep `max_message_size = 134217728` in the map next to
`connection_max`, `vhost_max` or any other key the module documents. Consumer
roots in `mode = "shared"` ignore their own `resource_limits`; this root is
where the shared broker's limits are set. A change is applied by a broker
reboot, which the provider performs when `apply_immediately = true`; with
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

A shared dev broker (`SINGLE_INSTANCE` on `mq.m7g.medium`) reaches the 4.x
default limits soonest: 100 connections and 10 vhosts. See the default limits in
the module README, and "How a product consumes it" below.

Applying this directory is what enables the tier; there is no `rabbitmq_enabled`
toggle. Read [`../README.md`](../README.md) for the trade-offs.

---

## Two "mode" axes, and only one of them is a variable here

| Axis | Where | Values |
| --- | --- | --- |
| Lerian sharing contract | the module's `mode`, **pinned to `dedicated`** | `dedicated` \| `shared` |
| AWS topology | `var.broker_deployment_mode` | `SINGLE_INSTANCE` \| `CLUSTER_MULTI_AZ` |

They are unrelated. This stack **creates**, so the sharing axis is pinned and is
not exposed as a variable — see the header of [`main.tf`](main.tf).

---

## THE COUPLING: this stack decides the name consumers must declare

`append_deployment_suffix` (default `true`) makes the broker name carry the
topology. **The secret and the security group never do — only the broker.**

`data "aws_mq_broker"` matches `broker_name` **exactly**, and the AWS provider
ships no list/filter data source for MQ. A shared consumer therefore cannot
*discover* the suffix; it has to *declare* it:

| This stack's `broker_deployment_mode` | Broker name | The consumer's `shared_broker_name` |
| --- | --- | --- |
| `SINGLE_INSTANCE` (dev example) | `shared-{env}-rabbitmq-single` | `""` — the derived default already matches |
| `CLUSTER_MULTI_AZ` (stg, prd examples) | `shared-{env}-rabbitmq-cluster` | `"shared-{env}-rabbitmq-cluster"` |

The two sides must agree, and the tfvars examples on both sides are written to
match: `products/midaz/rabbitmq/envs/{stg,prd}.tfvars-example` carry the
`-cluster` value because this tier's stg and prd examples ship
`CLUSTER_MULTI_AZ`.

**Changing `broker_deployment_mode` here is a breaking change for every shared
consumer.** It fails loudly, not silently: their plan aborts naming the broker
it searched for. Confirm the exact string with:

```bash
terraform output -raw broker_name
```

The suffix is also what makes a topology migration safe on a shared broker: the
two brokers **coexist** while consumers are repointed one at a time. See
[`_modules/rabbitmq-amazonmq/docs/UPGRADE-GUIDE.md`](../../../_modules/rabbitmq-amazonmq/docs/UPGRADE-GUIDE.md).

`product` is pinned to `"shared"` by validation for the same discovery-contract
reason.

---

## How a product consumes it

```hcl
# examples/aws/products/<product>/rabbitmq/envs/prd.tfvars
mode               = "shared"
shared_broker_name = "shared-prd-rabbitmq-cluster"   # match this tier's topology
```

The product's root creates nothing and reads
`shared-{env}-rabbitmq/password` — which carries no suffix, so it resolves
either way. Its `security_group_id` comes back `null`; opening the broker is
this stack's job.

The module creates **one** broker user. Per-product users and vhosts are created
on the broker itself, outside Terraform — and on a shared broker, a vhost per
product is the sane isolation boundary. That boundary has a ceiling on 4.x: the
shared dev broker (`SINGLE_INSTANCE` on `mq.m7g.medium`) defaults to 10 vhosts
(the default `/` included) and 100 connections, so a vhost per product caps how
many products one shared dev broker can hold. On `mq.m7g.medium`, `resource_limits.vhost_max` cannot go above 10 (AWS sets
the maximum for vhosts at 10 on that size, and 300 connections at most). Move the
broker to a larger size to go beyond it: `mq.m7g.large` `SINGLE_INSTANCE`
defaults to 50 vhosts and 1,500 connections, and `resource_limits` can raise
vhosts further, up to 1,500 on that size: set
`resource_limits = { vhost_max = N, max_message_size = 134217728 }` on this root;
the module renders it into an `aws_mq_configuration` and AWS applies it on a
broker reboot.

---

## Ingress

Scoped to **AMQPS (5671)** plus the **management console (443)**, which
`enable_console_ingress` opens by default: the midaz ledger's
`RABBITMQ_HEALTH_CHECK_URL` targets the management HTTP API on that port. The
pre-v2 module used `ip_protocol = "-1"` — every protocol, every port — and this
is the explicit, switchable replacement.

| Source | Variable | Default | Depends on |
| --- | --- | --- | --- |
| `Type=private` subnet CIDRs | `allow_private_subnet_cidr_ingress` | `true` | `infra-base/vpc` |
| EKS node security group | `eks_node_security_group_lookup_enabled` | `true` | `infra-base/eks` |
| Anything else | `allowed_security_group_ids`, `allowed_cidr_blocks` | `[]` | — |

---

## Init and apply

```bash
cd examples/aws/products/shared-resources/rabbitmq

terraform init \
  -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/shared-resources/rabbitmq/terraform.tfstate"

cp envs/dev.tfvars-example envs/dev.tfvars
terraform plan  -var-file=envs/dev.tfvars -out=tfplan
terraform apply tfplan
```

An AmazonMQ broker replacement is the slowest apply in this tier. Its own state
file is why it never blocks an RDS parameter change.

---

## Outputs

The seven uniform contract names, plus **`broker_name`** (the string a shared
consumer must declare), `broker_deployment_mode`, `is_cluster_mode`,
`amqp_endpoint`, `console_url`, `endpoints`, `arn`, `ingress_ports`,
`admin_username`, `helm_values`, and the four context outputs.

`endpoint` is the raw AWS broker host, with no scheme and no port. AmazonMQ
exposes **no plaintext AMQP listener**, so every client speaks AMQPS and the
broker certificate covers `*.mq.{region}.on.aws` only — a CNAME in front of it
would break hostname verification for everyone.

`helm_values` carries the **midaz chart** variable names, and the two port
variables are **named backwards in the chart** (`RABBITMQ_PORT_HOST` is the
AMQPS port, `RABBITMQ_PORT_AMQP` is the management port). That is a midaz-chart
convention, not a Lerian-wide one; see the header of [`outputs.tf`](outputs.tf).

---

## Validation

```bash
terraform fmt -check -recursive .
terraform init -backend=false -input=false
terraform validate
```
