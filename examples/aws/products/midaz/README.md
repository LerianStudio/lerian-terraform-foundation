# products/midaz

AWS datastores for the **midaz** product: the double-entry ledger and its CRM.

This is the first product on the v2 structure, and it is the template the other
products follow. Four independent root stacks, one per datastore:

```
examples/aws/products/midaz/
├── postgres/     -> _modules/postgres-rds         midaz-{env}-postgres
├── documentdb/   -> _modules/mongodb-documentdb   midaz-{env}-docdb
├── valkey/       -> _modules/valkey-elasticache   midaz-{env}-valkey   (existing installations only)
└── rabbitmq/     -> _modules/rabbitmq-amazonmq    midaz-{env}-rabbitmq
```

---

## Why these four

From the chart discovery in `infrastructure/IAC/product-infra-dependencies.yaml`,
which was generated from `infrastructure/K8S/helm/charts/*/{Chart.yaml,values.yaml}`:

```yaml
midaz:
  postgresql: yes
  mongodb:    yes
  valkey:     yes
  rabbitmq:   yes
  redpanda:   yes   # optional, default off (STREAMING_ENABLED)
```

All four are hard dependencies, and the midaz chart ships an in-cluster copy of
each, on by default. Turn off the three that the stacks here replace, and
[keep its Valkey](#valkey-keep-the-one-in-the-chart):

| Chart dependency | Version | Repository | Turn off with |
|---|---|---|---|
| `postgresql` | 16.3.5 | charts.bitnami.com/bitnami | `postgresql.enabled: false` + `postgresql.external: true` |
| `mongodb` | 16.4.0 | charts.bitnami.com/bitnami | `mongodb.enabled: false` + `mongodb.external: true` |
| `valkey` | 2.4.7 | registry-1.docker.io/bitnamicharts | leave it on (new installation) |
| `rabbitmq` | 2.1.11 | groundhog2k.github.io/helm-charts | `rabbitmq.enabled: false` |

> `rabbitmq` has **no** `external` key in the chart's `values.yaml` — `enabled:
> false` is the whole switch. `postgresql` and `mongodb` have both, and both matter:
> `enabled` controls whether the subchart is deployed. Passwords come from the
> subchart's Secret only when `enabled: true` **and** `external: false`; otherwise
> they come from the component's Secret. An operator's `auth.existingSecret`
> overrides that choice.

### Streaming / MSK is deliberately absent

`STREAMING_ENABLED` defaults to `"false"` in the midaz chart — and the key is not
even present in `values.yaml`; the `false` lives only in the templates
(`templates/ledger/configmap.yaml`, `templates/crm/configmap.yaml`). Provisioning
an MSK cluster for a feature that is off by default would be roughly USD 105/month
of idle broker.

If streaming is turned on:

1. **Preferred:** consume the shared cluster.
   `products/shared-resources/msk` owns `shared-{env}-msk` — an OPTIONAL,
   opt-in-by-directory root stack: applying that directory is what enables it,
   and there is no `msk_enabled` toggle any more. A product resolves it with
   `mode = "shared"` on `_modules/streaming-msk`, which reads the cluster by name
   with `data "aws_msk_cluster"` — the same by-name resolution the other four
   modules use.
2. **If midaz needs its own cluster:** add `products/midaz/msk/` as a fifth root
   following exactly the shape of the four below, with
   `mode = "dedicated"`.

Both clusters require TLS and SASL/SCRAM. Prepare target values only. Leave running CRM,
source, streaming and Secret intact until cutover. Charts before 9.1.0 ignore `global.streaming`:
removing ledger overrides can stop publication.
Set `global.streaming`: `enabled: true`, `brokers` (output `endpoint`), `tlsEnabled: "true"`,
`saslMechanism: SCRAM-SHA-512` and `saslUsername` (`scram_username`, `lerian`). Remove only migrated
`STREAMING_ENABLED`, `STREAMING_BROKERS`, `STREAMING_TLS_ENABLED`, `STREAMING_SASL_MECHANISM` and `STREAMING_SASL_USERNAME`
overrides from `ledger.configmap` and `ledger.extraEnvVars`; retain `STREAMING_SCHEMA_REGISTRY_URL` and other settings.
Map the stack secret's `password` to `STREAMING_SASL_PASSWORD` in the ledger Secret.
Compare renders. Standalone CRM ignores global enablement (default off). Preserve its state,
brokers, TLS, SASL mechanism, username, password sources/overrides, topics and consumers; pin unintended inheritance.
Switch ledger brokers, TLS, SASL mechanism and credentials together. Never weaken security.

**Even with streaming off**, inventory RabbitMQ consumers, including disconnected ones. Ledger 4.8 keeps internal writes but drops transaction, overdraft and audit feeds. Stop until owners retire each dependency or prove its replacement. Drain their queues after stopping the last publisher. Kafka changes payloads and skips `PENDING` and `NOTED` transaction events. Enabling streaming later replays nothing. Follow this cutover for migrations to streaming, streaming upgrades from 3.8 and streamed CRM writes moving to ledger. Without Hub, skip only "Hub:" text.

**Before pausing.** If any prerequisite fails, do not pause.

1. Inventory affected MSK producers (shared or dedicated), consumers, keys, destinations, commands and facts both ways (including Lender). Switch together; exclude unrelated paths. Verify permissions without manual grants. Precreate topics (ledger can create its own). Plan to move CRM writes needed by Hub or new raw topics to ledger.
2. Hub: 1.3.0 rejects app-qualified `ce-type` and quarantines hyphenated types. 1.4.0+ reads `lerian.streaming.<app>`, no per-event topics: br-consignado-gw 2.0.0 sends margin to `consignado-gw.consignado_margin.fetched`, 2.1.0 to `lerian.streaming.consignado-gw` (an example, not a pin).
3. Hub: pin a current stable chart/app pair, never downgrading (app 3.4.0 is only the catalog/PATCH floor). Check brokers, producer source and target capabilities in the [Hub upgrade guides](https://github.com/LerianStudio/helm/tree/main/charts/streaming-hub/docs). Have ready: PostgreSQL 15+ (dedicated, certificate-verifying TLS), a license with HTTPS access to `license.lerian.io`, dedicated Redis/Valkey with `RATE_LIMIT_ENABLED=true`, `STREAMING_HUB_DASHBOARD_CURSOR_HMAC_KEY` (32 bytes, base64) and direct webhook egress (webhooks ignore `HTTP_PROXY`, `HTTPS_PROXY` and `NO_PROXY`). Single-tenant `STREAMING_HUB_MANIFEST_SOURCES` (read at boot): every required producer's base URL, comma-separated, with declared client credentials per protected source. Multi-tenant discovers producers via tenant credentials; setting it there prevents boot.
4. Hub: plan the target image's schema/migrations (Job off by default) and chart prerequisites, not 3.4.0's. Crossing `000030`, find duplicate non-deleted subscription names per tenant and delegated scope (pre-20 rows are tenant-wide). Defer until owners resolve them without losing deliveries; create no new ones and do not assume rename support.
5. Before or with its switch, every receiver (raw too) must accept newer minor schemas and added fields, route events without `ledgerId` and handle payloads changed by renames: CRM 3.8.4's `related-party-deleted` carries `aliasId`, ledger 4.8.0's `related_party_deleted` carries `instrumentId`, both at schema `1.0.0`. Hub: also headers, with the short selector key as `X-Lerian-Event-Type: instrument.created` (webhooks), `ce-type` (SQS/RabbitMQ) or `detail-type` (EventBridge); single-tenant omits `X-Lerian-Tenant-Id`, `ce-tenantid` and EventBridge `tenantid`.
6. Raw consumers: verify topics, headers and schema majors independently. Prepare to move `lerian.streaming.ledger_<resource>.<event>` to `lerian.streaming.ledger`, selecting the full `ce-type`, app prefix included, before any side effect and ignoring other types. Map `studio.lerian.<resource>.<event>` to `studio.lerian.ledger.<resource>.<event>`, hyphens to underscores (old topics already use them). CRM events move only for writes ledger handles; `<event>` is `created`, `updated` or `deleted` in the first two rows:

| CRM 3.8.4 topic | CRM 3.8.4 `ce-type` | Ledger 4.8 `ce-type` |
|---|---|---|
| `lerian.streaming.crm_holder.<event>` | `studio.lerian.holder.<event>` | `studio.lerian.ledger.holder.<event>` |
| `lerian.streaming.crm_alias.<event>` | `studio.lerian.alias.<event>` | `studio.lerian.ledger.instrument.<event>` |
| `lerian.streaming.crm_alias.related_party_deleted` | `studio.lerian.alias.related-party-deleted` | `studio.lerian.ledger.instrument.related_party_deleted` |

7. Never test with a real financial transaction, legal registration, notice or disbursement. Test organizations do not isolate deliveries (some events lack a top-level `organizationId`): each receiver must confirm it can identify probes and prevent payments, postings and notices.
8. Plan a safe production probe for each required key, schema and operation at every destination, including direct commands and non-ledger producers. For ledger keys, use an isolated test organization, ledger and accounts for all required writes, including reversals, overdrafts and deletions. Only for inherently external or periodic non-ledger facts, substitute a safe equivalent probe per production path and verify routing, subscriptions and permissions.
9. Rehearse migrations and upgrade from the installed version on representative data and volumes. Isolate test data, credentials, brokers and destinations. Block production access before startup, including queued deliveries. Measure pause and recovery with duplicates. Verify every original event and command at each test receiver, including external and periodic facts. Hub: test subscription edits and manifest refresh with idle producers.
10. Prepare [Helm prerequisites](#helm-handoff) without live changes. Obtain credentials, receiver approvals and probe authorization. Prove durable buffering and input validity through pause and recovery. Hub: audit every match, including catch-alls with `ledger` or no `origin`. Inventory owners, scopes and sinks. Prove the target supports each combination. Plan immutable origin replacements and edits from actual keys. Keep authorized catch-alls; narrow overbroad ones to all authorized keys (`[]` or `["*"]` means all events). Never broaden access or drop unrelated deliveries.
11. Reconcile each producer and destination from the last proved checkpoint (else the start), skipped, unconsumed, failed-publish, quarantined, failed and pending work included. Require processing records or receiver-confirmed repairs; never waive missing evidence, accept loss or replay blindly. Lag, current state, HTTP 2xx, fresh probes and quarantine (rate-limited, incomplete, never auto-replayed) prove no past delivery. Record gaps and resolutions with receivers.

**While admission is frozen.**

1. Stop new work from business writes, command initiators, timers, sweeps, jobs and partner or rail inputs. Buffer external input upstream; discard nothing. Keep recovery jobs, publishers, Hub and consumers running until admitted work, commands, outboxes, old topics and deliveries drain.
2. Repeat step 11 for the remaining deliveries. Stop or fence all legacy writers, including jobs. Verify stable final offsets, empty outboxes and no late work before retiring readers. If work arrives, restart only for the drain and repeat these checks. Unresolved deliveries or missing proof stop retirement.
3. Recheck step 10 and satisfy all prerequisites before the first irreversible change (Hub migrations or ledger upgrade). Until then, keep old paths and resume only if safe. Afterwards, repair forward with admission frozen. Hub: recheck duplicate names (Before pausing, step 4), stop all writers (ingest/all/delivery) if crossing migration 28, apply and verify migrations, then upgrade Hub.
4. Apply target settings and Secret. Start ledger 4.8 and participating producers with streaming **enabled**. Keep inputs, timers, sweeps and jobs stopped so nothing publishes before the probes. Route the planned CRM writes only to ledger. Switch raw and direct-command consumers to their new topics and full `ce-type` values (step 6). Hub: pausing subscriptions drops deliveries.

**Before reopening.**

1. Hub: require a successful manifest refresh; elapsed time (default refresh: 300 seconds) is not proof, and a failed source keeps its old catalog.
2. Hub: confirm `GET /v1/catalog` lists each required `eventKey` and effective schema major. Use exact underscore keys in `event_types`, `event_majors` and `ce-type`: `operation_route.created`, `operation_route.updated`, `operation_route.deleted`, `transaction_route.created`, `transaction_route.updated`, `transaction_route.deleted`; rename `alias.created`, `alias.updated`, `alias.deleted` to `instrument.created`, `instrument.updated`, `instrument.deleted`, `alias.related-party-deleted` → `instrument.related_party_deleted`, `balance.config-changed` → `balance.config_changed`, `balance.overdraft-drawn` → `balance.overdraft_drawn`, `balance.overdraft-repaid` → `balance.overdraft_repaid`, `balance.overdraft-cleared` → `balance.overdraft_cleared`.
3. Hub: for an incorrect `origin`, create a replacement subscription under an unused name with the owner's credential. Have the owner GET both subscriptions. Verify identical `delegated_scope` (absent means tenant-wide). Check the new catalog source and filters. Retire the original only after drain and replacement readiness. For correct origins, apply step 10 edits once. `GET /v1/subscriptions/:id`; PATCH only changed explicit filters/pins, using its `ETag` as `If-Match` and a new caller-chosen `X-Idempotency` key for each distinct request. An unloaded catalog accepts typos: do not rely on rejection. Preserve `schema_major`: GET omits it when unset, so send `schema_major: null`, never default to `1`. Move `event_majors` pins without changing majors or unrelated entries; PATCH replaces supplied lists/maps.
4. Before publication verify assignments, active consumers (including direct commands) and destination authorization for new CRM keys. Hub: recheck all matches. Coordinate sink credentials separately. Require each replacement active, enabled and unpaused; pending subscriptions discard events. Prove exclusive routing without losing old deliveries. If uncertain, stay frozen.
5. With step 10's authorization and step 7's confirmations, run step 8's probes. Match each event ID to processing at every destination. Check quarantine and failures. Stay frozen until all pass: repair forward, reconcile and retest without assuming retries. Release buffered input and resume jobs and writes. Reconcile producers and receivers from the first fact each producer publishes, including external and periodic facts. Stop and repair missing or mismatched deliveries.

With Hub, keep the global consumer on the producer's Kafka cluster. Chart 11.11.1 rejects
`ledger.configmap.STREAMING_TENANT_KAFKA: "true"`; do not bypass its schema. For Hub per-tenant consumption,
require proven per-tenant publishing with `STREAMING_TENANT_KAFKA=true` and a consumer on the same
Tenant Manager brokers and `lerian.streaming.<tenant-key>.ledger` topics (`<tenant-key>` is the lowercase,
dashless tenant UUID). A tenant consumer cannot make the global consumer read another shared cluster.
Enabled Tracer inherits `global.streaming.enabled` unless overridden. Keep its deliberate
streaming settings: supply `STREAMING_SASL_PASSWORD` in the Tracer Secret for its effective SCRAM
user, or explicitly set `tracer.configmap.STREAMING_ENABLED: "false"`.
The ledger creates its own two topics. Every product on the shared cluster holds `lerian`
and can read and write them; option 2 separates them.

---

## Dedicated or shared

Every root takes `mode`:

| `mode` | What the stack does | Resources created |
|---|---|---|
| `dedicated` (default) | Creates the datastore under the midaz name, with its own security group and secret. | All of them |
| `shared` | Creates nothing. Resolves the datastore owned by the matching `products/shared-resources/<service>` root **by name**, through a data source, plus its secret from Secrets Manager. | None |

`shared` is how a cost-sensitive dev environment avoids paying for four datastores
per product. It costs isolation: every product on the shared tier shares one
instance, and `security_group_id` comes back `null` because opening the shared
datastore is the `products/shared-resources/<service>` root's job, not the
product's.

Each module resolves the shared tier through the data source AWS offers for it:

| Module | Data source | Name resolved |
|---|---|---|
| `postgres-rds` | `aws_db_instance` | `shared-{env}-postgres` |
| `mongodb-documentdb` | `aws_rds_cluster` | `shared-{env}-docdb` |
| `valkey-elasticache` | `aws_elasticache_replication_group` | `shared-{env}-valkey` |
| `rabbitmq-amazonmq` | `aws_mq_broker` | `shared-{env}-rabbitmq-single` \| `-cluster` |
| `streaming-msk` | `aws_msk_cluster` | `shared-{env}-msk` |

DocumentDB reads through `aws_rds_cluster` because the AWS provider ships no
`data "aws_docdb_cluster"` at all — DocumentDB clusters are first-class DB
clusters in the RDS control plane, and the data source returns `engine = "docdb"`
with the endpoints, the port and the master username. Verified against a real
account, not inferred from the schema.

RabbitMQ is the one that needs help: `data "aws_mq_broker"` matches the name
exactly, the provider has no list/filter data source for MQ, and the broker name
carries a `-single` / `-cluster` topology suffix — so that suffix has to be
declared. `products/midaz/rabbitmq` exposes `shared_broker_name` for it, default
`shared-{env}-rabbitmq-single` (the `shared-resources/rabbitmq` dev shape). stg
and prd run
`CLUSTER_MULTI_AZ`, so a shared consumer there sets
`shared_broker_name = "shared-{env}-rabbitmq-cluster"`.

### Two prefixes in `infra-base`, on purpose

`infra-base` uses two prefixes:

| Prefix | What it labels | Examples |
|---|---|---|
| `lerian-` | the **foundation** — always shared, no dedicated counterpart exists | `lerian-{env}-vpc`, `lerian-{env}-eks` |
| `shared-` | the **shared datastore tier** — the half of a dedicated/shared choice | `shared-{env}-postgres`, `shared-{env}-docdb`, `shared-{env}-valkey`, `shared-{env}-rabbitmq`, `shared-{env}-msk` |

Not resource names and therefore **not** renamed: the `lerian` PostgreSQL
database name, the `lerian` Kafka SCRAM username, and the
`Repository = "lerian-terraform-foundation"` tag.

### There is no private DNS layer

No stack here creates a CNAME, and there is no `{env}.lerian.internal` zone.
Every AWS datastore presents a certificate for its **own** service domain — RDS
`*.{region}.rds.amazonaws.com`, DocumentDB `*.docdb.amazonaws.com`, AmazonMQ
`*.mq.{region}.on.aws`, ElastiCache `*.{cluster}.{region}.cache.amazonaws.com` —
so a private alias in front of any of them breaks TLS hostname verification for
every client that validates it.

The "stable name" argument does not survive contact with the workflow either:
the Helm values are generated by `terraform output` on every deploy, so there is
no hardcoded host for a CNAME to protect. Every root therefore exports
`endpoint`, the raw AWS host, in both modes.

---

## Deploy order

Before step 6, complete the [Helm handoff prerequisites](#helm-handoff), including
any required Console/ledger login separation before the first Midaz install, upgrade or sync.

```
1. examples/aws/bootstrap                (state bucket + lock table, per env)
2. examples/aws/infra-base/vpc           -> lerian-{env}-vpc
3. examples/aws/infra-base/eks           -> lerian-{env}-eks
4. examples/aws/products/shared-resources/*  -> shared-{env}-*   (OPTIONAL, only for mode = "shared")
5. products/midaz/{postgres,documentdb,rabbitmq}   <- in any order, in parallel
6. helm upgrade --install midaz ...
```

Step 2 is the one hard prerequisite: every root looks the VPC up by `tag:Name`,
and that lookup fails the plan when the target does not exist.

**Step 3 is not.** Each root resolves the EKS node security group with
`data "aws_security_groups"` — the **plural** data source, which returns an empty
list instead of failing when nothing matches. Applying the datastores before the
cluster exists works; the stack warns through
`check "eks_node_security_group_resolved"` and picks the security group up on the
next apply. Until then ingress comes from the `Type=private` subnet CIDRs, which
only depend on step 2.

**Step 4 only matters to a root running `mode = "shared"`** — that root resolves
the shared datastore by name and fails the plan if it is not there yet. A
`dedicated` deployment can skip it entirely. Steps 3 and 4 can also swap: nothing
in `products/shared-resources/*` requires the cluster, for the same
`check "eks_node_security_group_resolved"` reason as above.

The three roots in step 5 have **no dependency on each other**. Separate state
files, separate locks, separate blast radius — run them in parallel.

---

## `module.network` — the shared lookup

The two derived cross-stack names (`lerian-{env}-vpc` and `lerian-{env}-eks`),
the `Type=private` subnet CIDR lookup, the plural EKS node security group lookup
and
`check "eks_node_security_group_resolved"` are **not** written in these four
directories. They live in
[`_modules/product-network`](../../_modules/product-network), which every root
calls identically:

```hcl
module "network" {
  source = "../../../_modules/product-network"

  enabled     = var.mode == "dedicated"
  environment = var.environment

  vpc_name         = var.vpc_name
  eks_cluster_name = var.eks_cluster_name

  allow_private_subnet_cidr_ingress      = var.allow_private_subnet_cidr_ingress
  eks_node_security_group_lookup_enabled = var.eks_node_security_group_lookup_enabled

  allowed_security_group_ids = var.allowed_security_group_ids
  allowed_cidr_blocks        = var.allowed_cidr_blocks
}
```

It creates no AWS resource. `module.network.ingress_security_group_ids` and
`module.network.ingress_cidr_blocks` go straight to the datastore module's
`allowed_security_group_ids` / `allowed_cidr_blocks`, and
`module.network.vpc_name` to its `vpc_name`. `enabled` is what keeps
`mode = "shared"` free of lookups.

The module's own `subnet_tag_type` (`"private"`) is the **ingress** subnet
filter and is left at its default. `var.subnet_tag_type` in these roots
(`"database"`) is the **placement** filter and goes to the datastore module
only — the two are not interchangeable.

---

## Running a stack

Paths below are relative to the service directory and have been verified with
`terraform init`. From `examples/aws/products/midaz/postgres/`, `../../../` lands
on `examples/aws`, where both `backend/` and `_modules/` live — **three** levels
up, not four.

```bash
cd examples/aws/products/midaz/postgres

terraform init \
  -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/midaz/postgres/terraform.tfstate"

cp envs/dev.tfvars-example envs/dev.tfvars   # then edit
terraform plan  -var-file=envs/dev.tfvars -out=tfplan
terraform apply tfplan
```

The other two, same shape:

```bash
cd examples/aws/products/midaz/documentdb
terraform init -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/midaz/documentdb/terraform.tfstate"

cd examples/aws/products/midaz/rabbitmq
terraform init -backend-config=../../../backend/dev.hcl \
  -backend-config="key=aws/products/midaz/rabbitmq/terraform.tfstate"
```

State keys:

| Stack | State key |
|---|---|
| postgres | `aws/products/midaz/postgres/terraform.tfstate` |
| documentdb | `aws/products/midaz/documentdb/terraform.tfstate` |
| rabbitmq | `aws/products/midaz/rabbitmq/terraform.tfstate` |

`*.tfvars` is gitignored; `*.tfvars-example` is not. Copy, then edit.

---

## What gets created

With `mode = "dedicated"` and `environment = "dev"`:

| Stack | AWS resource | Secrets Manager |
|---|---|---|
| postgres | `midaz-dev-postgres` (RDS) | `midaz-dev-postgres/password` |
| documentdb | `midaz-dev-docdb` (DocumentDB) | `midaz-dev-docdb/password` |
| rabbitmq | `midaz-dev-rabbitmq-single` (AmazonMQ) | `midaz-dev-rabbitmq/password` |

The AWS suffix is `docdb` and the chart variables say `MONGO`. Intentional —
`docdb` is the service, `mongodb` is what the application speaks. Both sides of
the contract agree on it; do not "fix" one of them.

The RabbitMQ broker name carries a `-single` / `-cluster` topology suffix; the
secret and the security group never do. That is what lets a consumer resolve the
secret without knowing the topology, and what makes a
`SINGLE_INSTANCE -> CLUSTER_MULTI_AZ` migration a side-by-side procedure. The
broker lookup in shared mode is the one place the suffix has to be spelled out —
see `shared_broker_name` above.

---

## Helm handoff

Every root exports a `helm_values` map holding the **exact** env var names the
midaz chart reads, so wiring the release is a copy rather than a translation:

```bash
cd examples/aws/products/midaz/postgres
terraform output -json helm_values | jq
```

Install chart **11.11.1** (`oci://registry-1.docker.io/lerianstudio/midaz-helm`). The
minimum is 10.0.3: earlier versions give Valkey no volume and evict its keys. To upgrade an existing release, follow the chart's
[UPGRADE guides](https://github.com/LerianStudio/helm/tree/main/charts/midaz/docs) from
your version on: 9.8 needs a drained cutover, and 10.0.3 a drain if Valkey had no volume.
Check [RabbitMQ event consumers and streaming](#streaming--msk-is-deliberately-absent) before upgrading. Follow that cutover only for the cases listed. Keep streaming off if disabled unless migrating consumers. Prepare `global.streaming` only in target values. Remove `STREAMING_CLOUDEVENTS_SOURCE` from target `ledger.configmap`, `ledger.extraEnvVars` and ledger Secret. Verify source `ledger`, not `crm`, even with streaming off.

The defaults below describe a new installation with onboarding, transaction, CRM and native
fees on one DocumentDB cluster using `midaz`. On upgrade, retain each module's database,
data and full connection (scheme, host, port, user, password, TLS/CA and parameters) in its
ConfigMap and Secret. Do not overwrite a separate CRM or already-native fees connection
with onboarding's output or global defaults. While enabled, CRM's unsuffixed settings and
Secret must match the ledger's CRM connection. MongoDB provisioning manages one user on
its configured cluster only: its admin/app Secrets and complete roles list apply there,
not to other clusters. Keep their existing declared provisioning; for TLS-enabled DocumentDB,
[replace the stock MongoDB Job](#documentdb-tls). Declare role changes as code, never with hand-edited grants.

The ledger Secret is yours: set `ledger.useExistingSecret: true` and
`ledger.existingSecretName`. On an upgrade from a Secret the chart made, pick another name and
copy every key first: the upgrade deletes the chart's Secret. Besides the sections below, set:

| Where | Key | Value |
|---|---|---|
| `ledger.configmap` (passwords in the ledger Secret) | `URI`, `HOST`, `PORT`, `USER`, `PASSWORD`, `NAME`, `PARAMETERS` and `TLS_CA_CERT` of `MONGO_CRM_*` and `MONGO_FEES_*` | Keep existing connections and data. If absent (for example, chart 8.7), map CRM from the existing standalone CRM's full `MONGO_*` connection, not an empty store. Only a module without an existing database uses the selected `MONGO_ONBOARDING_*` connection settings, with database `crm` or native `fees`. Set scheme, host, port, user and password explicitly; keep passwords in the Secret. For DocumentDB, include `retryWrites=false` and TLS matching the actual cluster. When a custom CA is needed, set `MONGO_*_TLS_CA_CERT` in `ledger.configmap` to base64-encoded PEM content, not a file path or a Secret value. Never substitute the plugin-fees database. Declare the complete database role list in provisioning; `global.externalMongoDefinitions.midazCredentials.roles` applies only where the stock Job is permitted by the [TLS prerequisites](#documentdb-tls): Helm replaces lists |
| the ledger Secret | `LCRYPTO_HASH_SECRET_KEY`, `LCRYPTO_ENCRYPT_SECRET_KEY` | they protect holder data, so keep them. New installation, or a 3.x release without the CRM: run `openssl rand -hex 32` once for each; nothing rejects a weak hash key. Upgrade: the pair in use, from the ledger Secret of a 4.x ledger, or from the CRM Secret (`crm.enabled: true`) of a 3.x one; with other values the stored holders cannot be read. A CRM on Vault (the chart 8.7.0 default) also needs `KMS_VENDOR`, `KMS_VAULT_ADDR`, `KMS_VAULT_AUTH_METHOD: approle` and `KMS_VAULT_ROLE_ID` in `ledger.configmap`, and `KMS_VAULT_SECRET_ID` here; while `crm.enabled` is true, also set `KMS_VENDOR`, `KMS_VAULT_ADDR` and `KMS_VAULT_AUTH_METHOD: approle` in `crm.configmap`, and supply `KMS_VAULT_ROLE_ID` and `KMS_VAULT_SECRET_ID` through `crm.useExistingSecret: true` and `crm.existingSecretName` (copy its current keys to a differently named external Secret first) |
| the ledger Secret | `LICENSE_KEY` | from Lerian |
| `global.auth` | `enabled: true`, `host: <Access Manager auth URL>` | e.g. `http://plugin-access-manager-auth:4000`. Without a host the ledger accepts requests without a token. Remove overrides from both `configmap` and `extraEnvVars`: `PLUGIN_AUTH_ENABLED` for both services, `PLUGIN_AUTH_HOST` for ledger and `PLUGIN_AUTH_ADDRESS` for CRM. Verify effective settings |
| `ledger.configmap` | `DB_ONBOARDING_SSLMODE`, `DB_TRANSACTION_SSLMODE` and their `_REPLICA_` pairs | `require`: RDS refuses plaintext |
| the RDS instance | `max_locks_per_transaction` = `512` | already in `parameters` of the postgres tfvars examples; with the default 64 the daily partition Job [starts to fail after some months](https://github.com/LerianStudio/helm/blob/main/charts/midaz/docs/UPGRADE-11.11.1.md). An instance that already runs takes it after a reboot, the replica first |

Before rollout, check rendered CRM/fees connections and effective Secrets, including cloud
presets, datastore masks and overrides. Set `PARAMETERS` explicitly: `retryWrites=false` for
these TLS-disabled examples, or the verified settings in [DocumentDB TLS](#documentdb-tls).
Precedence is `ledger.configmap.MONGO_*_PARAMETERS`, `ledger.datastores.mongo.params`,
`global.datastores.mongo.params`, then the preset. Native configmap values override the
`ledger.datastores.<type>` / `global.datastores.<type>` masks.

For Bank Transfer installations still using plugin-fees, including app 3.0.x, follow
[UPGRADE-2.3.md](https://github.com/LerianStudio/helm/blob/main/charts/plugin-br-bank-transfer/docs/UPGRADE-2.3.md#before-you-upgrade).
Leave already-native installations unchanged.

Before either upgrade, check every tenant for a plugin-fees package that can match a TED OUT with `isDeductibleFrom: true`.
A ledger's sole enabled package applies across routes within its amount band, even with no route or a different one; `segmentId` does not narrow it. See [package scope](https://docs.lerian.studio/en/products/midaz/fees/fees-migration-guide#package-scope).
If found, stop for correction under the institution's pricing policy; do not blindly reprice a shared package. A TED OUT must credit the full amount.
App 3.1.0 refuses deductions with HTTP 422 `BTF-3002` even in `legacy`, both at initiation
and when processing a stored quote. Block affected initiations and confirmations on every version.
Never complete a stored deductible quote: app 3.0.2 can credit less in Midaz than the rail
sends. Changing the package does not reprice a stored quote. Only unprocessed,
never-attempted quotes without a reservation may be left to expire. Inspect prior attempts
and reconcile any reservation, possible Midaz hold (even without a stored transaction ID),
rail outcome and postings before upgrading or allowing a replacement, even if the package
was already changed. Expiry does not release holds. Stop and contact support if the state
is unresolved; do not blindly cancel a hold or repeat an uncertain transfer. Only a proven
unsent, unreserved and expired request may be initiated afresh with corrected pricing and
new authorization.

1. Before either upgrade, set `bankTransfer.configmap.MIDAZ_FEE_MODE: "legacy"` and check
   that the rendered configuration contains it. App 3.0.x ignores the setting: keep it in
   the upgrade values. Before starting new Bank Transfer pods, apply the target release's
   migrations to every database through its supported process: Tenant Manager for multi-tenant,
   where the chart migration Job must stay off. App 3.0.2 requires schema floor 55; 3.1.0
   requires 57. An unmigrated tenant's initiation is refused before fees, so pod readiness
   alone does not prove it can transfer. Upgrade every Bank Transfer API/worker pod to app
   3.1.0 or later, then confirm `midaz: fee mode resolved` reports `feeMode=legacy` and `source=config`
   (at boot for single-tenant, per tenant on its first transfer for multi-tenant). Only
   then upgrade Midaz; keep `legacy` throughout both rollouts.
2. Follow the [fees migration guide](https://docs.lerian.studio/en/products/midaz/fees/fees-migration-guide)
   to recreate packages in Midaz with the correct route IDs. Confirm every Bank Transfer
   pod runs 3.1.0 or later, Midaz is 4.1+ and the native permissions listed in UPGRADE-2.3.md
   are declared and reconciled. Verify packages, route IDs, permissions and pricing for
   every tenant sharing the pods. Pause live transfers across those tenants and drain
   in-flight work before switching all Bank Transfer pods to `MIDAZ_FEE_MODE=native`.
   Verify native charges with controlled checks before resuming transfers. Do not copy the
   plugin-fees database or point Midaz at it:
   plugin-fees stores route names, Midaz matches route IDs, and unmatched packages charge zero fee.
3. Keep plugin-fees running until every tenant has no open `legacy` TED IN and no other
   consumer calls it, including Pix Indirect BTG using `CASHIN_FEE_CALCULATION_TYPE=segment`.
   Keep Bank Transfer pinned to `native` after migration; a new pod using `auto` can start
   in `legacy` if it cannot read the ledger version. Do not run the guide's retirement step earlier.

For the single-cluster example with CRM renamed to `crm_renamed` and native fees on `fees`,
declare `readWrite` on all four databases: `onboarding`, `transaction`, `crm_renamed`, `fees`.
Use `global.externalMongoDefinitions.midazCredentials.roles` only where the
[TLS prerequisites](#documentdb-tls) permit the Job; otherwise declare them in independent provisioning.
Set `ledger.configmap.MONGO_CRM_NAME: crm_renamed` and, while `crm.enabled` is true,
`crm.configmap.MONGO_NAME: crm_renamed`.

Vault `token` auth uses the fixed dev token `root`, with no setting for another token.
It is only for a local development Vault and the ledger refuses it unless
`DEPLOYMENT_MODE=local` (the chart default). For every nonlocal installation, set
`ledger.configmap.DEPLOYMENT_MODE: byoc` and use `approle` for Vault. Before switching,
the single-tenant Vault provisioning must declare Transit at `transit-st` and an AppRole
policy with `create` and `update` on `transit-st/encrypt/org-*`, and `update` on
`transit-st/decrypt/org-*`. Midaz relies on the first encryption to create each `org-<id>`
key; `update` alone works only for existing keys. If Transit key auto-creation is disabled
(`disable_upsert`), provision each exact organization key through the declared Vault
provisioning before its first use; do not widen the AppRole policy to bypass that control.
Keep all stored holder data, original keys and key versions, and `update` on the decrypt
paths of their original mounts. Never replace an existing key with an arbitrary new one.

Any other `global.env.name` than `production` lets the ledger run with **no
authentication**: evaluation only.

Configure onboarding and transaction in one ledger deployment.
Use `ledger.configmap` for non-secret connection settings except unsuffixed `MONGO_*`.
Keep passwords in Secrets.

### Users: created by the chart

Use separate bootstrap administrators on install and upgrade, never for new ledger connections. Check [DocumentDB TLS](#documentdb-tls).
The stock PostgreSQL and RabbitMQ Jobs do not verify server identity. Outside evaluation, disable `global.externalPostgresDefinitions.enabled`,
`global.externalRabbitmqDefinitions.enabled` and `rabbitmq.enabled`. Provision in reviewed code before Helm.
Verify RDS with `sslmode=verify-full` and its CA; verify AmazonMQ's CA and hostname before authentication.
For permitted Jobs set `enabled: true`, `connection.host: <endpoint>` and both `useExistingSecret.name` entries. PostgreSQL/DocumentDB use `port`.
AmazonMQ: `connection.protocol: https`, `connection.port: "443"` (management), `connection.portAmqp: "5671"` (AMQPS).

| Under `global` | Admin Secret from `secret_name` | App Secret per Job and user (rotation rules below) |
|---|---|---|
| `externalPostgresDefinitions` | `postgresAdminLogin`: `DB_USER_ADMIN`, `DB_ADMIN_PASSWORD` | `midazCredentials`: `DB_PASSWORD_MIDAZ` |
| `externalMongoDefinitions` | `mongoAdminLogin`: `MONGO_ROOT_USER`, `MONGO_ROOT_PASSWORD` | `midazCredentials`: `MONGO_APP_USER` (`midaz` on a new installation), `MONGO_APP_PASSWORD` |
| `externalRabbitmqDefinitions` | `rabbitmqAdminLogin`: `RABBITMQ_ADMIN_USER`, `RABBITMQ_ADMIN_PASS` | `appCredentials`: `RABBITMQ_DEFAULT_PASS`, `RABBITMQ_CONSUMER_PASS` |

The product-console release is separate from Midaz. Skip separation only for a distinct, non-admin Console-only login;
on TLS-enabled clusters both stock MongoDB Jobs stay off. Every client must meet [DocumentDB TLS](#documentdb-tls).
- Before any change, check whether Console's runtime shares the ledger login (default `midaz`), uses the
  DocumentDB administrator, or its enabled Job targets the ledger user. The Console Terraform output uses the
  administrator: a login distinct from the ledger alone is not safe. Prevent the Console Job touching the ledger user.
  Keep a working distinct non-admin Console-only login and password; disable a colliding Job and retain permitted
  declared provisioning. Otherwise provision a new, unused Console-only login with complete roles for its existing
  `configmap.MONGODB_DB_NAME`, keeping the cluster, port, database and connection parameters.
  For TLS, use independent declared provisioning and configure Console runtime trust separately. Without TLS, under
  `global.externalMongoDefinitions` set `connection.host`, `connection.port`, `tls: false` and `enabled: true` for the stock Job;
  `mongoAdminLogin.useExistingSecret.name` names its admin Secret (`MONGO_ROOT_USER`, `MONGO_ROOT_PASSWORD`),
  `consoleCredentials.useExistingSecret.name` names a separate app Secret (`MONGO_APP_USER`, `MONGO_APP_PASSWORD`)
  and `consoleCredentials.roles` gives the full database role list. That app Secret overrides inline
  `consoleCredentials.username`/`.password`; clear its name before using inline values. Check rendered credentials
  target only the new Console login. Keep the current runtime configuration through a Console Helm upgrade/Argo CD sync:
  its Job runs `post-install,post-upgrade` / `PostSync`. Verify provisioning and direct access with the new credentials first.
  Then switch `configmap.MONGODB_USER` and the Console Secret's `MONGODB_PASS` in a second Console upgrade/sync,
  and verify access before Midaz provisioning changes the ledger login. Retain these credentials on later upgrades.
- Before rotating RDS or DocumentDB, render the ledger, migration Jobs and enabled CRM/Tracer
  to identify each effective Secret and key. `postgresql.auth.existingSecret` supplies
  `password` for the ledger primaries and Tracer's `DB_PASSWORD` (runtime and migration),
  and `replication-password` for the ledger replicas. `mongodb.auth.existingSecret` supplies
  `mongodb-root-password` for all four ledger `MONGO_*_PASSWORD` values and enabled CRM's
  `MONGO_PASSWORD`. These references override component Secrets even with the subcharts
  disabled and `external: true`; one shared key cannot hold independent passwords.
- For independent logins, first copy every current key and working connection password to
  separately named external Secrets for the ledger and enabled CRM/Tracer. Set each component's
  `useExistingSecret: true` and `existingSecretName`, then remove the overriding
  `postgresql.auth.existingSecret` / `mongodb.auth.existingSecret` references without changing
  any credentials. Render again to check the intended Secret/key wins over remaining
  overrides, roll out and verify existing logins before rotating. If deliberately keeping
  a shared source, retain it and update its effective keys; never rotate an unrelated user
  by replacing one shared value.
- With plain Helm and enabled Tracer migrations, move a chart-managed
  `tracer.secrets.DB_PASSWORD` to an external source in a preparatory rollout, before
  changing its PostgreSQL role. Use `tracer.useExistingSecret: true` and `tracer.existingSecretName`
  with a differently named, fully populated Secret containing every current Tracer key and
  its working `DB_PASSWORD`; the upgrade removes the chart-managed Secret. Alternatively,
  retain a deliberate `postgresql.auth.existingSecret` override with its current `password`
  key. Render both runtime and migration references, complete that rollout with unchanged
  credentials and verify current access first. A new value in `tracer.secrets.DB_PASSWORD`
  cannot reach a plain Helm `pre-upgrade` hook: Helm updates the normal Secret afterward.
  Argo CD uses a `Sync` migration hook instead; it does not have that pre-upgrade ordering.
- Generate distinct random passwords. Keep only private, non-default passwords on upgrade, never an administrator's password for an application user.
  Enabled Jobs update changed passwords on upgrade in DocumentDB and RabbitMQ (since chart 9.2.8), not PostgreSQL.
  Pause callers and workers before rotation.
  1. For PostgreSQL, connect to the RDS primary as administrator with
     `psql`, `sslmode=verify-full` and the RDS CA.
     Run `\password midaz`.
  2. For Midaz's chosen datastore/user, update both the declared provisioning's app credential source
     (the bootstrap Job's app Secret only where permitted) and each consumer's effective source. Keep their passwords
     equal, including a retained `mongodb-root-password` override. Include enabled CRM and Tracer; its `DB_PASSWORD`
     must resolve to the new password before its `pre-upgrade` migration hook. For Console, update only its provisioning
     credential source first, keeping it separate from the unchanged runtime source/configuration. Update managed external
     sources and wait for all affected Secrets to sync before upgrading.
  3. Provision independently for disabled Jobs. Follow [DocumentDB TLS](#documentdb-tls).
     Upgrade or sync releases with changed managed values,
     even with its Job off. Also upgrade or sync whenever a permitted Job must run, even for Secret content changes alone.
     Midaz bootstrap Jobs run `post-install,pre-upgrade` / `Sync`. Console's separate release runs
     `post-install,post-upgrade` / `PostSync`: retain its previous runtime configuration through this first rollout.
     Verify provisioning and direct access with the new credentials as every application user to PostgreSQL, each configured
     DocumentDB database and RabbitMQ. Pod readiness is not proof. Only then switch Console's effective runtime credential
     in a second Console rollout; do not force a restart on the old credential between provisioning and switching.
  4. Existing Secrets do not change the chart's Secret checksum. After provisioning, chart updates and effective credential verification,
     run `kubectl rollout restart deployment/<deployment> -n <namespace>` for every consumer of the changed login, including enabled CRM and Tracer.
     Check `kubectl rollout status` for each and exercise affected reads and writes before resuming work.
- Keep admin and application Secrets separate: the ledger pod loads every key of its own.
- In the ledger Secret, use `DB_PASSWORD_MIDAZ` for `DB_ONBOARDING_PASSWORD`,
  `DB_TRANSACTION_PASSWORD` and their `_REPLICA_` pairs only where they use that RDS role.
  Use `MONGO_APP_PASSWORD` only for `MONGO_*_PASSWORD` connections using that Job's cluster
  and user. Keep other passwords and users unchanged; new installs use the `midaz` defaults.
- Run the first install without `--wait` or `--atomic`: Helm would wait for a ledger that
  needs the Jobs.
- An administrator-backed connection keeps its own `DB_*_USER`/`MONGO_*_USER` and matching
  Secret password, replicas included; do not propagate that login to modules using another
  user or cluster. If the datastore targeted by the PostgreSQL/DocumentDB bootstrap Job
  keeps administrator-managed provisioning, leave that Job off: `midaz` has no rights on
  tables another user created. Set users explicitly: an unset user defaults to `midaz`,
  and readiness does not prove MongoDB access.
- RabbitMQ: set `RABBITMQ_DEFAULT_USER` to `transaction` and `RABBITMQ_CONSUMER_USER` to `consumer`.
  On install and upgrade, match `RABBITMQ_DEFAULT_PASS` and `RABBITMQ_CONSUMER_PASS` in the ledger Secret
  to provisioning, including any Job app Secret.
  Check legacy credentials below before upgrading.

### postgres → `ledger.configmap`

| Terraform | Chart env var |
|---|---|
| `endpoint` | `DB_ONBOARDING_HOST`, `DB_TRANSACTION_HOST` |
| `port` | `DB_ONBOARDING_PORT`, `DB_TRANSACTION_PORT` |
| `replica_endpoint` (or the primary when there is no replica) | `DB_ONBOARDING_REPLICA_HOST`, `DB_TRANSACTION_REPLICA_HOST` |

The ledger ignores `DB_HOST` and `DB_PORT`.
Enabled Tracer needs both in `tracer.configmap`, with `DB_SSL_MODE: "require"`: the chart defaults to `disable` and RDS refuses plaintext. Check datastore overrides.

Terraform omits `DB_ONBOARDING_NAME` and `DB_TRANSACTION_NAME`. Match chart 11.11.1's `templates/bootstrap-postgres.yaml`:
provision the `midaz` role and databases `onboarding`, `transaction` and, if enabled, `tracer`. Include database privileges and schema grants, including `CREATE` on `public` for each migration user.

Without a replica, its host and port point to the primary.
The ledger still requires replica passwords.

### documentdb → `ledger.configmap` (and `crm.configmap`)

| Terraform | Chart env var |
|---|---|
| `endpoint` | `MONGO_ONBOARDING_HOST`, `MONGO_TRANSACTION_HOST`, `MONGO_HOST` |
| `port` | `MONGO_ONBOARDING_PORT`, `MONGO_TRANSACTION_PORT`, `MONGO_PORT` |
| literal `"mongodb"` | `MONGO_ONBOARDING_URI`, `MONGO_TRANSACTION_URI`, `MONGO_URI` |
| derived from `documentdb_tls` | `MONGO_*_PARAMETERS` |

`MONGO_*_URI` is **not** a connection string — the chart uses it for the scheme
alone and the application assembles the URI from the surrounding variables.
`mongodb` is the only correct value for DocumentDB: it publishes no SRV records,
so `mongodb+srv` cannot resolve.

`MONGO_*_PARAMETERS` always carries `retryWrites=false`; DocumentDB does not support retryable writes.
The `tls_enabled` output is true and `tls=true` is appended when local `var.documentdb_tls = "enabled"`.
Neither discovers shared-cluster TLS. In shared mode, verify the actual cluster setting and match the local
input and each client's [TLS prerequisites](#documentdb-tls) before connecting; never disable cluster TLS.

#### DocumentDB TLS

Use the actual DocumentDB writer endpoint covered by its certificate for every client.
Explicitly override the AWS `tlsInsecure=true` preset with `tls=true&retryWrites=false`, retaining
other required parameters. Remove all certificate/hostname bypasses from effective client settings.
Ledger 4.8 with lib-commons/v7 v7.54.0 trusts the embedded AWS RDS CA bundle for URI-driven TLS;
a custom CA uses base64 PEM in `ledger.configmap.MONGO_*_TLS_CA_CERT`, not a file path or Secret.
Standalone CRM 3.8.4 must set `crm.configmap.MONGO_TLS_CA_CERT` to single-line base64 PEM of the
[regional RDS CA bundle](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html).
Console chart 4.5.30 / app 3.27.0 needs `configmap.MONGO_PARAMETERS` set explicitly as above,
`extraEnvVars.MONGO_TLS_CA_CERT` with that regional base64 PEM, and its existing `configmap.MONGODB_URI`
scheme, `MONGO_HOST`, `MONGO_PORT` and `MONGODB_DB_NAME`. Check the effective environment, including Secrets.
Do not put the global bundle in an environment variable: Linux limits a single variable's size.

Chart 11.11.1's stock `mongo:8` Job lacks the RDS private CA and a way to supply it; its default
`insecure` skips both checks, and `false` alone does not make it work. Console's stock Job also
skips both checks with TLS. Before enabling TLS or installing/upgrading/syncing against a TLS cluster,
set `global.externalMongoDefinitions.enabled: false` in both releases, even without a login collision.
Use institution-managed provisioning declared as code, e.g. a reviewed Job with
`mongosh --tls --tlsCAFile <region>-bundle.pem` and the actual writer host. Credentials come from
Secrets, never arguments; no ad hoc grants. Provision each app user, its password (current on upgrade)
and full database roles, with separate admin, runtime and Console credentials.
Check [Console collisions](#users-created-by-the-chart) before any change.
Require CA and hostname verification before authentication in every client, including provisioning and Console.
Rehearse on a separate TLS-enabled cluster. To enable TLS, pause all consumers, apply the setting and reboot every instance.
Switch all clients together. Test every connection before resuming. Never disable TLS.
All three templates still ship TLS `"disabled"`, matching `products/shared-resources/documentdb`,
not advice to enable it alone. Without TLS, clients including the Jobs send passwords across the VPC in clear.

The unsuffixed `MONGO_*` block belongs to **CRM** (`crm.enabled`, false by
default). It is emitted regardless so turning CRM on needs no second lookup.

`reader_endpoint` is published but unused — the chart has no read-only Mongo
variable today.

### Valkey: keep the one in the chart

**Already on ElastiCache?** Do not switch by following this page: see
[`valkey/`](valkey/README.md).

For a new installation, set no `valkey.enabled`, `valkey.external` or `REDIS_HOST`: the
ledger then uses the chart's Valkey, with a password the chart generates. With
`global.cloud: aws`, also set `ledger.configmap.REDIS_TLS: "false"`.

Midaz keeps in Valkey balances that are not in PostgreSQL yet, idempotency keys and
open fee debts. The chart's Valkey evicts nothing and writes each change to its volume
before it answers. ElastiCache can do both only in cluster mode, which the default
Midaz engine refuses: after a failover, confirmed operations can be missing from the
balance, a fee debt can disappear and a repeated request can be posted twice.

Before the install:

- Create a [default StorageClass](../../infra-base/eks/README.md#the-default-storageclass),
  with `Retain` in `prd`. The cluster has none, and the 8 GB volume waits for it.
- Size it by [the chart's rule](https://github.com/LerianStudio/helm/blob/main/charts/midaz/README.md#valkey):
  a full Valkey refuses writes. The default 640 MB holds about 150 approvals per second at the
  default `X-TTL` with few balances; about 600,000 balances used in a day fill it alone.
- With Argo CD, which renders a new password at every sync, set
  `valkey.auth.existingSecret` to a Secret of yours with the key `valkey-password`.

You accept one pod in one Availability Zone, which you size and operate. Midaz posts
nothing until the pod is back. If the volume is lost, what only Valkey held is lost. The
volume stays in its zone, so the new pod needs a node with free capacity there.

When a node stops answering and AWS does not replace it, the pod does not come back by
itself: the volume stays attached to that node, which may still write to it. Act in
[this order](https://kubernetes.io/docs/concepts/cluster-administration/node-shutdown/#non-graceful-node-shutdown):

1. Stop its EC2 instance and confirm that the state is `stopped` or `terminated`.
2. If the node is still listed, run `kubectl taint nodes <node> node.kubernetes.io/out-of-service=nodeshutdown:NoExecute`.
   If it is no longer listed, wait: Kubernetes releases the volume by itself.
3. Remove the taint if that same node comes back.

[Node auto repair](https://docs.aws.amazon.com/eks/latest/userguide/node-repair.html), off
by default, replaces a node that is not Ready for 30 minutes. Terraform does not undo it:
`aws eks update-nodegroup-config --cluster-name <cluster> --nodegroup-name <group> --node-repair-config enabled=true`

### rabbitmq → `ledger.configmap`

| Terraform | Chart env var |
|---|---|
| `endpoint` | `RABBITMQ_HOST` |
| `port` (5671) | `RABBITMQ_PORT_HOST` |
| literal `"amqps"` | `RABBITMQ_URI` |

AmazonMQ requires `amqps`, not the chart default `amqp`. `RABBITMQ_URI` is the scheme.
`RABBITMQ_PORT_HOST` is the AMQPS port. For ledger 4.8 the chart ignores the other outputs
`RABBITMQ_PORT_AMQP` and `RABBITMQ_PROTOCOL`. Use the raw `RABBITMQ_HOST` for certificate
verification (`*.mq.{region}.on.aws`). Regenerate values from `terraform output` and
render again after broker replacement.

**Legacy credentials.** Charts through 9.2.8 shipped static RabbitMQ definitions. On AmazonMQ too,
drain and pause all callers before upgrade. Move legacy `midaz` callers to individual logins, verify
access, then retire `midaz` through declared provisioning. The Job removes it only on bundled brokers.
If either ledger password is public or unverified, rotate both independently before upgrading.
Follow the paused procedure above. Jobs through 9.2.7 skip existing users.

Provision independently or use the permitted [chart Job](#users-created-by-the-chart).
Create or update `transaction` and `consumer` with the `management` tag, not `administrator`, then load
`files/rabbitmq/load_definitions.json` from chart 11.11.1. Verify both logins and queues.
Never reimport old definitions or restore old credentials on rollback.

### Turning the subcharts off

```yaml
postgresql:
  enabled:  false
  external: true
mongodb:
  enabled:  false
  external: true
rabbitmq:
  enabled:  false     # no `external` key exists for this one
# valkey stays on. A release on ElastiCache keeps its own values: see valkey/README.md
```

Leaving a subchart enabled alongside its managed counterpart deploys an
in-cluster database nobody talks to.

---

## Secrets

No stack outputs a password. External Secrets Operator reads `secret_name` into the admin
Secret of the [chart's Jobs](#users-created-by-the-chart) or the independent [TLS provisioning](#documentdb-tls).
The postgres secret is JSON
(`username`, `password`). The other two hold only the password: the users are the outputs
`master_username` and `admin_username`.

| Stack | Secret (dedicated) | Secret (shared) |
|---|---|---|
| postgres | `midaz-{env}-postgres/password` | `shared-{env}-postgres/password` |
| documentdb | `midaz-{env}-docdb/password` | `shared-{env}-docdb/password` |
| rabbitmq | `midaz-{env}-rabbitmq/password` | `shared-{env}-rabbitmq/password` |

---

## Dev cost

Approximate `us-east-1` on-demand, `mode = "dedicated"`, minimum sizing:

| Stack | Sizing | ~USD/month |
|---|---|---|
| postgres | `db.t4g.micro`, 20 GB | 15 |
| Valkey | the chart's: 8 GB of `gp3`, plus 0.5 vCPU and 1 GiB of the cluster | 1 |
| rabbitmq | `mq.m7g.medium`, SINGLE_INSTANCE | 100 |
| documentdb | `db.t3.medium`, 1 instance | 60 |
| **total** | | **~175** |

*These are estimates. Price them against your own AWS Pricing Calculator before
committing to a size.*

RabbitMQ is the surprise in that table. The examples create RabbitMQ 4.3 brokers,
and RabbitMQ 4.x runs only on the `mq.m7g.*` family; `mq.m7g.medium` — the
smallest — is roughly `USD 100/month`. The burstable `mq.t3.micro` is no longer an
option: AWS no longer creates RabbitMQ brokers on it. There is no cheap AmazonMQ broker to fall back to, so dev's only
lever is the node count (`SINGLE_INSTANCE`, one node instead of three). The 4.x
behaviour changes and the upgrade path for an existing 3.13 broker are in the
`rabbitmq-amazonmq` module README and `docs/UPGRADE-GUIDE.md`.

DocumentDB has no cheap corner: `db.t3.medium` is the smallest class the service
offers — the RDS micro/small range does not exist for it, and the module rejects
those values with a plan-time precondition rather than five minutes into the
apply. If a dev environment cannot carry that, set `mode = "shared"` on the
documentdb root and consume the shared cluster.

Two more sizing traps the modules catch at plan time rather than at apply time:

- **Performance Insights on `db.t4g.micro`.** AWS does not offer it on
  t2/t3/t4g micro and small. `performance_insights_enabled` must be `false` on
  the dev PostgreSQL sizing.
- **`mq.t3.*` on the RabbitMQ engine.** `mq.t3.micro` is not an option for
  RabbitMQ: AWS no longer creates RabbitMQ brokers on it, and `mq.t2.*` is not
  offered. The smallest broker is `mq.m7g.medium`. RabbitMQ 4.x runs only on
  `mq.m7g.*` (`mq.m5.*` only for a broker pinned to 3.13); the module validates
  this at plan time.

And one that only shows up in a real account: **`engine_version` on PostgreSQL
stays MAJOR-only (`"16"`)**. Pinning a full minor is a maintenance trap — AWS
retired 16.3 and every apply that pinned it started failing with
`Cannot find version 16.3 for postgres`.

---

## Adding another product

Copy this directory to `examples/aws/products/<product>/`, then in each service
root:

1. Change the `product` variable's `default` **and its `validation`** — the
   validation pins the value on purpose, because the derived resource names and
   secret paths are the cross-stack discovery contract and a typo there produces
   resources the Helm release cannot find, with no error.
2. Drop the service directories the product does not use, per
   `product-infra-dependencies.yaml`.
3. Change the state key to `aws/products/<product>/<service>/terraform.tfstate`.
4. Update `helm_values` to that product's chart variable names. **Do not assume
   they match midaz's** — `REDIS_HOST` carrying `host:port` and the inverted
   `RABBITMQ_PORT_*` pair are midaz-chart conventions, not Lerian-wide ones.

Everything else — the `lerian-{env}-vpc` / `lerian-{env}-eks` derivations, the
`shared-{env}-*` resolution of the shared tier, the ingress model, the `check`
block, the provider and backend blocks — is product-independent and copies
verbatim.
