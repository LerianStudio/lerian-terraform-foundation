# products/reporter/rabbitmq

The AmazonMQ RabbitMQ broker of the **reporter** product. One root stack, one state file.

| | |
| --- | --- |
| Module | [`_modules/rabbitmq-amazonmq`](../../../_modules/rabbitmq-amazonmq) |
| Resource (dedicated) | `reporter-{env}-rabbitmq-single | -cluster` |
| Resource (shared) | `shared-{env}-rabbitmq-single | -cluster` |
| Secret | `reporter-{env}-rabbitmq/password` |
| State key | `aws/products/reporter/rabbitmq/terraform.tfstate` |
| Chart | `reporter-helm 3.2.0 (appVersion 2.3.0)` |

## Running it

```bash
cd examples/aws/products/reporter/rabbitmq

terraform init \
  -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/reporter/rabbitmq/terraform.tfstate"

cp envs/dev.tfvars-example envs/dev.tfvars   # then edit
terraform plan  -var-file=envs/dev.tfvars -out=tfplan
terraform apply tfplan
```

`../../../` is **three** levels up, not four: this directory is
`examples/aws/products/reporter/rabbitmq`, so it lands on `examples/aws`, where
both `backend/` and `_modules/` live. `*.tfvars` is gitignored; `*.tfvars-example`
is not.

## Dedicated or shared

| `mode` | What happens | Resources |
| --- | --- | --- |
| `dedicated` (default) | Creates `reporter-{env}-rabbitmq-single | -cluster`, its security group and its secret. | all |
| `shared` | Creates nothing. Resolves `shared-{env}-rabbitmq-single | -cluster` and its secret by name, through a data source. | none |

In `shared` mode `security_group_id` comes back `null`: opening the shared
rabbitmq is the job of `products/shared-resources/rabbitmq`, not of this stack.

## Outputs

The seven uniform contract names — `mode`, `endpoint`, `port`,
`security_group_id`, `secret_arn`, `secret_name`, `identifier` — plus the
service-specific ones and `helm_values`. `endpoint` is the **raw AWS host** in
both modes: there is no private DNS zone in this repository, because every AWS
datastore presents a certificate for its own service domain and a CNAME in front
of it breaks TLS hostname verification.

## Helm handoff

```bash
terraform output -json helm_values | jq
```

| Terraform | Chart env var | Destination |
| --- | --- | --- |
| literal `"amqps"` | `RABBITMQ_URI` | `common.configmap` |
| `endpoint` | `RABBITMQ_HOST` | `common.configmap` |
| `port` (5671) | **`RABBITMQ_PORT_AMQP`** | `common.configmap` |
| `console_port` (443) | **`RABBITMQ_PORT_HOST`** | `common.configmap` |
| `"https://${endpoint}"` | `RABBITMQ_HEALTH_CHECK_URL` | `common.configmap` |
| `admin_username` | `RABBITMQ_DEFAULT_USER` | `secrets` |
| `secret_name` → External Secrets | `RABBITMQ_DEFAULT_PASS` | `secrets` |

Not emitted: `RABBITMQ_EXCHANGE`, `RABBITMQ_GENERATE_REPORT_QUEUE`,
`RABBITMQ_GENERATE_REPORT_KEY`, `RABBITMQ_NUMBERS_OF_WORKERS` (application
topology and tuning — AmazonMQ creates no exchanges or queues; the chart's
bootstrap Job does), `RABBITMQ_ERLANG_COOKIE` (only meaningful for the bundled
broker).

## Gotchas

- **The port variables are the opposite way round from midaz.** This is the
  single most dangerous thing to copy in this repository.

  | | AMQP(S) port | management HTTP port |
  | --- | --- | --- |
  | midaz | `RABBITMQ_PORT_HOST` | `RABBITMQ_PORT_AMQP` |
  | **reporter** | `RABBITMQ_PORT_AMQP` | `RABBITMQ_PORT_HOST` |

  Proven three times in the chart: `templates/NOTES.txt` labels them
  ("AMQP Port: `RABBITMQ_PORT_AMQP`", "Management Port: `RABBITMQ_PORT_HOST`");
  `templates/worker/keda-scaled-job.yaml` builds
  `{{ RABBITMQ_URI }}://{{ RABBITMQ_HOST }}:{{ RABBITMQ_PORT_AMQP }}`, an AMQP
  dial; and the manager init container waits on `$RABBITMQ_PORT_HOST` while the
  worker waits on `$RABBITMQ_PORT_AMQP`.
- **`RABBITMQ_URI` must be `amqps`.** AmazonMQ publishes no plaintext AMQP
  listener, so the chart default `amqp` cannot connect — and the KEDA trigger
  above would build an `amqp://` URL that never opens.
- **`RABBITMQ_PROTOCOL` does not exist in the application ConfigMap.** It appears
  only under `global.externalRabbitmqDefinitions.connection.protocol`, which
  configures the bootstrap Job. Set that to `https` with port `443` when pointing
  the Job at AmazonMQ.
- **KEDA needs credentials of its own.** `keda.triggerAuthentication` reads
  `RABBITMQ_DEFAULT_USER` / `RABBITMQ_DEFAULT_PASS` out of the manager Secret. If
  the ExternalSecret does not populate both, the ScaledJob authenticates as
  nobody and the worker never scales.
- The reporter chart ships `rabbitmq.enabled: true`. Set it to `false`; there is
  no `rabbitmq.external` key.

## Cost

`mq.m7g.medium`, SINGLE_INSTANCE, roughly **USD 100/month** in dev — the most
expensive datastore in the product, and there is no cheaper option. RabbitMQ 4.x
runs only on `mq.m7g.*` (`mq.m5.*` is accepted only for a broker still pinned to
3.13), and `mq.t3.micro` is closed to new RabbitMQ brokers, so `mq.m7g.medium` is
the floor. The only dev lever is the node count, which is why dev stays
SINGLE_INSTANCE. *Estimates — price them against the AWS Pricing Calculator.*

## Engine version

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

## Validation

```bash
terraform fmt -check -recursive .
terraform init -backend=false -input=false
terraform validate
tflint --config=../../../../../.tflint.hcl
trivy config . --severity HIGH,CRITICAL --tf-exclude-downloaded-modules --quiet
```
