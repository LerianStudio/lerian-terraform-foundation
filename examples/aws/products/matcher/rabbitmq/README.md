# products/matcher/rabbitmq

Message broker for the Matcher reconciliation service. Root stack over
[`_modules/rabbitmq-amazonmq`](../../../_modules/rabbitmq-amazonmq).

> **Composition inferred, and this is the least certain root in the repository.**
> Read the section below before applying it. `helm_values` is empty on purpose.

| | |
|---|---|
| Module | `../../../_modules/rabbitmq-amazonmq` |
| State key | `aws/products/matcher/rabbitmq/terraform.tfstate` |
| Creates | `matcher-{env}-rabbitmq-single` or `-cluster` (AmazonMQ broker) |
| Secret | `matcher-{env}-rabbitmq/password` |
| Chart target | **unknown** — no readable chart |

## Confirm before applying

The evidence for this datastore is one file:
`charts/matcher/charts/rabbitmq-2.1.11.tgz`, the groundhog2k RabbitMQ chart at
the same version midaz and plugin-br-bank-transfer pin.

That proves the Matcher chart **declares** a `rabbitmq` dependency. It does not
prove the broker is used:

> `plugin-br-bank-transfer` vendors the **identical** tarball and ships the
> subchart `enabled: false`, with the application's own `RABBITMQ_ENABLED`
> defaulting to `"false"` on top. A vendored tarball is evidence of a
> declaration, not of a runtime requirement.

And the cost is not marginal: roughly **USD 100/month** for the smallest AmazonMQ
RabbitMQ broker, about four times this product's PostgreSQL and Valkey combined.

> **CONFIRMAR com o time Matcher:** is the broker used at runtime, or is it a
> declared-but-disabled dependency? If disabled, do not apply this directory —
> "not applied" is what "off" means in this repository. If it is used but the
> cost is not acceptable in this environment, set `mode = "shared"` and consume
> `products/shared-resources/rabbitmq`.

## Run it

```bash
cd examples/aws/products/matcher/rabbitmq

terraform init \
  -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/matcher/rabbitmq/terraform.tfstate"

cp envs/dev.tfvars-example envs/dev.tfvars   # then edit
terraform plan  -var-file=envs/dev.tfvars -out=tfplan
terraform apply tfplan
```

## Wiring the release, for now

```bash
terraform output endpoint        # the raw broker host, no scheme, no port
terraform output port            # 5671 (AMQPS)
terraform output amqp_endpoint   # amqps://host:5671 — credential-free
terraform output console_url     # the management console
terraform output admin_username
terraform output secret_name     # -> External Secrets -> the password
```

**The scheme must be `amqps`.** AmazonMQ for RabbitMQ publishes no plaintext AMQP
listener at all, so whatever variable the Matcher chart uses, `amqp://` cannot
connect.

**`endpoint` is the raw broker host, always.** The broker certificate covers
`*.mq.{region}.on.aws` and nothing else, and the client always speaks AMQPS, so
any alias in front of it fails hostname verification. That is why this repository
publishes no CNAMEs.

For orientation only, not a recommendation to hardcode:

| Chart | Shape |
|---|---|
| midaz | `RABBITMQ_HOST` + `RABBITMQ_PORT_HOST` (AMQP) + `RABBITMQ_PORT_AMQP` (management) |
| notifications | `RABBITMQ_HOST` + `RABBITMQ_PORT_AMQP` (AMQP) + `RABBITMQ_PORT_HOST` (management) — **the same two names, swapped** |
| plugin-br-bank-transfer | a single `RABBITMQ_URL` with credentials inline |

Three charts, three contracts, and two of them reuse the same identifiers with
opposite meanings. This is exactly why nothing is guessed here.

## Two things called "mode"

| Variable | Values | Meaning |
|---|---|---|
| `mode` | `dedicated` / `shared` | the **Lerian sharing contract** |
| `broker_deployment_mode` | `SINGLE_INSTANCE` / `CLUSTER_MULTI_AZ` | the **AWS topology** |

The broker *name* carries the topology suffix (`-single` / `-cluster`); the
secret and the security group never do.

In shared mode, `shared_broker_name` is the one input that is not derivable —
`data "aws_mq_broker"` matches the name exactly and the AWS provider ships no
list/filter data source for MQ:

| | |
|---|---|
| Default (`""`) | derives `shared-{env}-rabbitmq-single` |
| stg / prd | the shared tier runs `CLUSTER_MULTI_AZ` — set `shared_broker_name = "shared-{env}-rabbitmq-cluster"` |

Getting it wrong is loud, not silent: the plan fails naming the broker it
searched for.

## Ingress

AMQPS (5671) plus, while `enable_console_ingress` is true, the management console
(443). It is left on because a broker health check against the management API is
a common Lerian pattern (midaz does it) and there is no chart here to rule it
out. The exposure is bounded by the ingress allow list, not by the port list.

## Instance types

RabbitMQ 4.x, the default `engine_version` here (`"4.3"`), runs only on the
`mq.m7g.*` family. `mq.m5.*` is accepted only for a broker still pinned to `3.13`;
the module catches a 4.x `engine_version` on any other type with a plan-time
precondition. `mq.t3.micro` is not an option for RabbitMQ (AWS no longer creates
RabbitMQ brokers on it; existing ones reached end of support on 2026-10-01) and
`mq.t2.*` is not offered for RabbitMQ.

`mq.m7g.medium` is the smallest RabbitMQ type AWS still creates. Dev's only saving
is the node count (`SINGLE_INSTANCE`, one broker instead of three), not a cheaper
type.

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

## Broker topology is not created by Terraform

The broker comes up empty: no exchanges, no queues, no bindings, and one user
(`mq_admin_user`). Whatever the Matcher application expects has to be created by
the application, a migration, or an operator — and note that AmazonMQ does not
accept a RabbitMQ definitions file, so the `load_definitions` pattern the
bundled-subchart path uses elsewhere in this repository does not transfer.

## Outputs

The seven uniform contract names, plus `amqp_endpoint`, `console_url`,
`endpoints`, `broker_name`, `broker_deployment_mode`, `is_cluster_mode`, `arn`,
`ingress_ports`, `admin_username`, the four cross-stack context outputs, and
`helm_values` — which is `{}` and explains itself in the file.
