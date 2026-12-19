# products/plugin-br-bank-transfer/rabbitmq

**OPTIONAL.** Event bus for the TED lifecycle. Root stack over
[`_modules/rabbitmq-amazonmq`](../../../_modules/rabbitmq-amazonmq).

| | |
|---|---|
| Module | `../../../_modules/rabbitmq-amazonmq` |
| State key | `aws/products/plugin-br-bank-transfer/rabbitmq/terraform.tfstate` |
| Creates | `plugin-br-bank-transfer-{env}-rabbitmq-single` or `-cluster` (AmazonMQ broker) |
| Secret | `plugin-br-bank-transfer-{env}-rabbitmq/password` |
| Chart target | `bankTransfer.configmap` (`RABBITMQ_ENABLED`) — the URL is assembled elsewhere |

## Read this before applying

This is the only datastore of the four that the product ships **off**, and it is
off on two independent switches:

```yaml
rabbitmq:
  enabled: false                  # Chart.yaml dependency — no bundled broker
bankTransfer:
  configmap:
    RABBITMQ_ENABLED: "false"     # the application's own client switch
```

`templates/configmap.yaml` renders `RABBITMQ_URL` and `RABBITMQ_EXCHANGE` only
inside `{{- if eq (toString ... RABBITMQ_ENABLED) "true" }}`. With the defaults,
the plugin never opens an AMQP connection.

It is also the most expensive datastore of the four — roughly **USD 100/month**
floor, more than this product's PostgreSQL and Valkey combined. **Applying this
directory is a decision.** If the event bus is not used in an environment, do not
apply it; "not applied" is what "off" means in this repository. If it is used but
the cost is not acceptable, set `mode = "shared"` and consume
`products/shared-resources/rabbitmq`.

`helm_values` emits `RABBITMQ_ENABLED = "true"` for exactly that reason: applying
this directory *is* the decision that flips it.

## Run it

```bash
cd examples/aws/products/plugin-br-bank-transfer/rabbitmq

terraform init \
  -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/plugin-br-bank-transfer/rabbitmq/terraform.tfstate"

cp envs/dev.tfvars-example envs/dev.tfvars   # then edit
terraform plan  -var-file=envs/dev.tfvars -out=tfplan
terraform apply tfplan
```

## `RABBITMQ_URL` is not emitted — and the usual workaround does not apply

`RABBITMQ_URL` is the only connection variable this chart has. There is no
`RABBITMQ_HOST`, no port key, no user key: scheme, credentials, host and port all
live in that one string. Terraform building it would write a cleartext password
into the state file and into `terraform output`.

The DocumentDB sibling of this product avoids exactly that problem with
`$(MONGO_PASSWORD)` expansion. It cannot be reused here:

| | delivery | `$(VAR)` expanded? |
|---|---|---|
| `MONGO_URI` | explicit `env:` entry with `value:`, from `_helpers.tpl` | **yes** |
| `RABBITMQ_URL` | ConfigMap key, delivered with `envFrom:` | **no** |

Kubernetes expands `$(VAR)` only in `env[].value`. Values sourced through
`envFrom` are passed through verbatim.

> **Chart finding.** The chart's own default is
> `amqp://bank_transfer:$(RABBITMQ_PASSWORD)@<release>-rabbitmq.<ns>...`, placed
> in the ConfigMap. That placeholder cannot be expanded from there, so the
> literal text `$(RABBITMQ_PASSWORD)` reaches the application — including on the
> bundled-subchart path. Reported in the product README; not something this stack
> can fix.

Assemble the URL in the secret store from `secret_name` plus the
`amqp_endpoint` output:

```
amqp_endpoint  ->  amqps://host:5671                       (credential-free)
RABBITMQ_URL   ->  amqps://USER:URLENCODED_PW@host:5671/
```

Two things to get right:

1. **The scheme must be `amqps`.** AmazonMQ for RabbitMQ publishes no plaintext
   AMQP listener at all, so the chart default's `amqp` cannot connect.
2. **Override the ConfigMap key, not just the Secret.**
   `templates/deployment.yaml` lists `secretRef` *before* `configMapRef` in
   `envFrom`, and later entries win — so a `RABBITMQ_URL` in the ConfigMap
   overrides one in the Secret. Set
   `bankTransfer.configmap.RABBITMQ_URL`, or use `bankTransfer.extraEnvVars`.

## `RABBITMQ_HOST` would be the raw broker host

If the chart ever grows a split host/port pair, the value is `endpoint` — the raw
AmazonMQ host. The broker certificate covers `*.mq.{region}.on.aws` and nothing
else, and the client always speaks AMQPS, so any alias in front of it fails
hostname verification. That is why this repository publishes no CNAMEs.

## Ingress

AMQPS (5671) plus, while `enable_console_ingress` is true, the management
console (443). Unlike the midaz and notifications charts, **nothing in this chart
calls the RabbitMQ management API** — there is no health-check URL pointed at it
— so turning the console off costs only the web UI. The exposure is bounded by
the ingress allow list either way.

## Topology on AmazonMQ is not seeded by the chart

The bundled-subchart path ships `files/rabbitmq/load_definition.json` and mounts
it with `management.load_definitions`, which creates the exchanges, queues and
bindings on first boot.

> **CONFIRMAR com o time:** AmazonMQ does not accept a definitions file. On the
> managed path the broker comes up empty, and whatever creates
> `bank_transfer.lifecycle` and its queues has to be an application bootstrap, a
> migration, or a manual step. Terraform creates no broker topology.

`RABBITMQ_EXCHANGE` is therefore not emitted either — it is application topology,
not infrastructure.

## Two things called "mode"

| Variable | Values | Meaning |
|---|---|---|
| `mode` | `dedicated` / `shared` | the **Lerian sharing contract** |
| `broker_deployment_mode` | `SINGLE_INSTANCE` / `CLUSTER_MULTI_AZ` | the **AWS topology** |

The broker *name* carries the topology suffix (`-single` / `-cluster`); the
secret and the security group never do. In shared mode, `shared_broker_name` is
the one input that is not derivable — `data "aws_mq_broker"` matches the name
exactly and the AWS provider ships no list/filter data source for MQ.

| | |
|---|---|
| Default (`""`) | derives `shared-{env}-rabbitmq-single` |
| stg / prd | the shared tier runs `CLUSTER_MULTI_AZ` — set `shared_broker_name = "shared-{env}-rabbitmq-cluster"` |

Getting it wrong is loud: the plan fails naming the broker it searched for.

## Instance types

RabbitMQ 4.x runs only on `mq.m7g.*`; `mq.m5.*` is accepted only for a broker
still pinned to 3.13 (AWS stops creating 3.13 and `mq.m5` RabbitMQ brokers on
2027-02-08 and retires `mq.m5` for RabbitMQ on 2027-03-22). `mq.t3.micro` is not
an option: AWS no longer creates RabbitMQ brokers on it. `mq.t2.*` is not offered
for RabbitMQ. The module catches an invalid type, and `mq.m5.*` with a 4.x
engine, with a plan-time precondition. `mq.m7g.medium` is the smallest AWS still
creates.

Dev's only saving is the node count (`SINGLE_INSTANCE`, one broker instead of
three), not a cheaper type.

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

## Outputs

The seven uniform contract names, plus `amqp_endpoint`, `console_url`,
`endpoints`, `broker_name`, `broker_deployment_mode`, `is_cluster_mode`, `arn`,
`ingress_ports`, `admin_username`, the four cross-stack context outputs, and
`helm_values`.

`amqp_endpoint` is the important one here: it is the credential-free half of the
`RABBITMQ_URL` the operator has to assemble.
