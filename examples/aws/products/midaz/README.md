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

There is no `msk/` directory here, and that is not an oversight.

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

Either way, these clusters accept only TLS with SASL/SCRAM. Set in `global.streaming`:
`enabled: true`, `brokers` (the `endpoint` output), `tlsEnabled: "true"`,
`saslMechanism: SCRAM-SHA-512` and `saslUsername` (the stack's `scram_username`, `lerian`).
Remove only the overrides migrated to those settings: `STREAMING_ENABLED`,
`STREAMING_BROKERS`, `STREAMING_TLS_ENABLED`, `STREAMING_SASL_MECHANISM` and
`STREAMING_SASL_USERNAME`, from both `ledger.configmap` and `ledger.extraEnvVars`.
Keep `STREAMING_SCHEMA_REGISTRY_URL` and all unrelated overrides. Copy the `password` of
the stack's secret as `STREAMING_SASL_PASSWORD` to the ledger Secret. Leave standalone CRM
streaming off by default; it does not inherit the global enable flag. Compare renders before
and after: for already-enabled CRM, pin only unintended inherited changes to keep its prior
brokers, TLS, SASL mechanism, username, password source/overrides, topics and consumers.
Do not enable CRM or weaken security. For a deliberate ledger broker switch, confirm the new
brokers, TLS, SASL mechanism, username and password take effect together.
Before upgrading ledger 3.8 to 4.8 or routing standalone CRM writes to ledger, pause writes and inventory every old publisher and consumer on either shared or dedicated MSK.
Move topics `lerian.streaming.ledger_<resource>.<event>` to `lerian.streaming.ledger`, and `ce-type` `studio.lerian.<resource>.<event>` to
`studio.lerian.ledger.<resource>.<event>`, normalizing hyphens to underscores; old topic names already use underscores.
CRM events move to the same topic only for writes ledger handles. Here `<event>` means `created`, `updated` or `deleted` in the first two rows:

| CRM 3.8.4 topic | CRM 3.8.4 `ce-type` | Ledger 4.8 `ce-type` |
|---|---|---|
| `lerian.streaming.crm_holder.<event>` | `studio.lerian.holder.<event>` | `studio.lerian.ledger.holder.<event>` |
| `lerian.streaming.crm_alias.<event>` | `studio.lerian.alias.<event>` | `studio.lerian.ledger.instrument.<event>` |
| `lerian.streaming.crm_alias.related_party_deleted` | `studio.lerian.alias.related-party-deleted` | `studio.lerian.ledger.instrument.related_party_deleted` |

Raw Kafka consumers must retain old subscriptions while old publishers or backlog remain; these routing mappings do not imply payload compatibility.
Streaming Hub 1.3.0 consumes the old topic/header contract; 1.4.0 consumes application topics. Do not assume dual read: stop every old publisher and drain the old backlog through the old consumer before retiring it. Coordinate a compatible Hub migration while writes remain paused, with no consumer gap. Hub 1.3.0 rejects hyphenated event types, including the old related-party event.
After ledger 4.8 runs, before switching producers or routing writes to it, read `GET /v1/catalog` on the target Hub. Update subscriptions' `event_types` with exact `eventKey` values and supported schema majors, not Kafka topics or `ce-type` values. Replace explicit `alias.created`, `alias.updated` and `alias.deleted` with `instrument.created`, `instrument.updated` and `instrument.deleted`; check `instrument.related_party_deleted` and every other normalized key against that catalog. Preserve unrelated entries and per-key `event_majors` pins: PATCH replaces both lists/maps when supplied. Do not expand to a wildcard; stop if a required key or major is unsupported. Confirm delivery before resuming production writes.
With multi-tenant mode and `STREAMING_TENANT_KAFKA=true`, use `lerian.streaming.<tenant-key>.ledger` through Tenant Manager brokers, independent of shared/dedicated MSK; `<tenant-key>` is the lowercase, dashless tenant UUID. The default Hub consumer is not proof of tenant-topic support: verify the target Hub's per-tenant consumer matches those brokers and topics before switching.
Enabled Tracer inherits `global.streaming.enabled` unless overridden. Keep its deliberate
streaming settings: supply `STREAMING_SASL_PASSWORD` in the Tracer Secret for its effective SCRAM
user, or explicitly set `tracer.configmap.STREAMING_ENABLED: "false"`.
The ledger creates its own two topics. Every product on the shared cluster holds `lerian`
and can read and write them. Option 2 separates them, but Streaming Hub delivers only events from its own
Kafka cluster: a Midaz on another cluster publishes events the shared hub never sees.
Products whose events the hub delivers must use the same cluster as that hub.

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

The naming difference is the whole mechanism:

```
dedicated   midaz-dev-postgres     midaz-dev-postgres/password
shared      shared-dev-postgres    shared-dev-postgres/password
```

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

`infra-base` hands out names under **two** prefixes and they are not a mistake to
be tidied up into one:

| Prefix | What it labels | Examples |
|---|---|---|
| `lerian-` | the **foundation** — always shared, no dedicated counterpart exists | `lerian-{env}-vpc`, `lerian-{env}-eks` |
| `shared-` | the **shared datastore tier** — the half of a dedicated/shared choice | `shared-{env}-postgres`, `shared-{env}-docdb`, `shared-{env}-valkey`, `shared-{env}-rabbitmq`, `shared-{env}-msk` |

The `shared` label only carries information where a dedicated alternative
exists. There is no `midaz-{env}-vpc` and never will be, so labelling the VPC
`shared` would say nothing.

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
Before any Helm upgrade with streaming enabled, migrate the intended brokers and security settings to `global.streaming` [as above](#streaming--msk-is-deliberately-absent) before removing old overrides; keep disabled streaming disabled. Then remove pre-upgrade `STREAMING_CLOUDEVENTS_SOURCE` overrides from `ledger.configmap`, `ledger.extraEnvVars` and the ledger Secret. Verify the effective ledger source is exactly `ledger`, not `crm`, even with streaming disabled.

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
| `global.auth` | `enabled: true`, `host: <Access Manager auth URL>` | such as `http://plugin-access-manager-auth:4000`; with no host the ledger accepts requests without a token. Remove `PLUGIN_AUTH_ENABLED` and `PLUGIN_AUTH_HOST` from `ledger.configmap`, and `PLUGIN_AUTH_ENABLED` and `PLUGIN_AUTH_ADDRESS` from `crm.configmap`: there they win over this, even empty |
| `ledger.configmap` | `DB_ONBOARDING_SSLMODE`, `DB_TRANSACTION_SSLMODE` and their `_REPLICA_` pairs | `require`: RDS refuses plaintext |
| the RDS instance | `max_locks_per_transaction` = `512` | already in `parameters` of the postgres tfvars examples; with the default 64 the daily partition Job [starts to fail after some months](https://github.com/LerianStudio/helm/blob/main/charts/midaz/docs/UPGRADE-11.11.1.md). An instance that already runs takes it after a reboot, the replica first |

Before rollout, check the rendered CRM/fees connections and effective Secret references,
including `global.cloud` presets, datastore masks and remaining overrides. The AWS preset
adds `tls=true` and `tlsInsecure=true`, disabling certificate verification. Set each
connection's `PARAMETERS` explicitly: `retryWrites=false` for these TLS-disabled examples,
or `tls=true&retryWrites=false` without `tlsInsecure` for TLS. Retain other required options.
Parameters resolve from `ledger.configmap.MONGO_*_PARAMETERS`, then
`ledger.datastores.mongo.params`, then `global.datastores.mongo.params`, then the preset.
The masks live at `ledger.datastores.<type>` and `global.datastores.<type>`;
explicit `ledger.configmap` values take precedence over those masks. Keep any existing nondefault database
name, user, password and dedicated connection; a host alone is not a complete handoff.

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

For the single-cluster example, renaming only the CRM database to `crm_renamed`, with native
fees on the default `fees`, still needs all four roles. The Job configuration below applies
only where the [TLS prerequisites](#documentdb-tls) permit that Job; with TLS, declare these
roles in the independent provisioning instead and keep the stock Job off. While `crm.enabled`
is true, its `MONGO_NAME` must match the ledger's `MONGO_CRM_NAME`:

```yaml
global:
  externalMongoDefinitions:
    midazCredentials:
      roles:
        - {role: readWrite, db: onboarding}
        - {role: readWrite, db: transaction}
        - {role: readWrite, db: crm_renamed}
        - {role: readWrite, db: fees}
ledger:
  configmap:
    MONGO_CRM_NAME: crm_renamed
crm:
  configmap:
    MONGO_NAME: crm_renamed
```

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

Everything except the `MONGO_*` unsuffixed block lands on **`ledger.configmap`**.
There is no separate onboarding deployment and no separate transaction
deployment — the ledger container is unified and carries both variable sets.

### Users: created by the chart

For a new installation, Terraform's administrators are for bootstrap, not the ledger.
The chart ships three Jobs for PostgreSQL databases/users, DocumentDB users and RabbitMQ
users/queues. For TLS-enabled DocumentDB, keep the MongoDB Job off and use the independent
declared provisioning in [DocumentDB TLS](#documentdb-tls), also for rotation.
The following stock-Job settings and execution steps apply only where those prerequisites
permit the Job. Enable only the Jobs managing the datastore and user selected above:
set `enabled: true`, `connection.host` to that datastore's `endpoint` and both
`useExistingSecret.name`. For PostgreSQL and DocumentDB, set `connection.port` to the
datastore's `port` output. For AmazonMQ, set `connection.protocol: https`,
`connection.port: "443"` for management and `connection.portAmqp: "5671"`
(the `port` output) for AMQPS:

| Under `global` | Admin Secret, from that datastore's `secret_name` | App Secret for that Job's datastore/user: new passwords on install, existing ones on upgrade |
|---|---|---|
| `externalPostgresDefinitions` | `postgresAdminLogin`: `DB_USER_ADMIN`, `DB_ADMIN_PASSWORD` | `midazCredentials`: `DB_PASSWORD_MIDAZ` |
| `externalMongoDefinitions` | `mongoAdminLogin`: `MONGO_ROOT_USER`, `MONGO_ROOT_PASSWORD` | `midazCredentials`: `MONGO_APP_USER` (`midaz` on a new installation), `MONGO_APP_PASSWORD` |
| `externalRabbitmqDefinitions` | `rabbitmqAdminLogin`: `RABBITMQ_ADMIN_USER`, `RABBITMQ_ADMIN_PASS` | `appCredentials`: `RABBITMQ_DEFAULT_PASS`, `RABBITMQ_CONSUMER_PASS` |

If neither Console collision below exists, take no Console action.

- On the ledger's DocumentDB cluster, check two independent collisions: product-console's
  runtime shares the ledger login (default `midaz`), even with the Console Job off; or an
  enabled Console Job targets the ledger user, even with a distinct runtime login. Before
  any change, prevent that Job from touching the ledger user. If the runtime already has
  a distinct working login, disable the colliding Console Job and keep the runtime user,
  password and existing declared provisioning unchanged.
  Otherwise, for TLS-enabled DocumentDB, keep the Console Job off. Use the independent
  [declared provisioning](#documentdb-tls) for a new, unused Console-only user and password,
  with its complete roles for the existing `configmap.MONGODB_DB_NAME`. Keep the current
  cluster, port, database and full runtime connection parameters. Verify the new login with
  CA and hostname validation before switching `configmap.MONGODB_USER` and the Console
  Secret's `MONGODB_PASS`, then roll out and verify Console access. Stop if this is not ready.
  The following stock-Job path applies only where the TLS prerequisites permit it:
  in a separate Console upgrade or sync, target its current cluster, port and TLS settings
  under `global.externalMongoDefinitions`. Set `mongoAdminLogin.useExistingSecret.name`
  there to an admin Secret containing that cluster's working `MONGO_ROOT_USER` and
  `MONGO_ROOT_PASSWORD`. Set `consoleCredentials.useExistingSecret.name` to a separate app
  Secret containing a new, unused Console-only `MONGO_APP_USER` and a new `MONGO_APP_PASSWORD`.
  For inline credentials, first clear `consoleCredentials.useExistingSecret.name`, then set
  `consoleCredentials.username` and `consoleCredentials.password`; while the Secret name is
  set, the Job ignores those inline values. Do not overwrite another account. Declare
  `consoleCredentials.roles` for its existing `configmap.MONGODB_DB_NAME`; keep that database.
  Before enabling the Job, check that its rendered `MONGO_APP_USER` and `MONGO_APP_PASSWORD`
  reference the new Console login or its Secret, not the ledger's. Run the Job with
  `global.externalMongoDefinitions.enabled: true` while the Console keeps its current login.
  After it succeeds, set `configmap.MONGODB_USER` to the new user and the Console Secret's
  `MONGODB_PASS` to the Job's `MONGO_APP_PASSWORD` (`consoleCredentials.password` without an
  existing Secret), then roll out and verify Console access. The Console Job runs
  `post-install,post-upgrade` / `PostSync`: switching the runtime login before provisioning
  can block user creation on readiness. Finish either separation path before Midaz
  provisioning replaces the ledger user's password or roles. On later upgrades, keep the
  established Console-only credentials and provisioning; do not repeat the separation or
  generate another password.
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
- Keep each connection's current password. Enabled Jobs run at every upgrade: a changed
  password replaces the one in DocumentDB and RabbitMQ under the running pods, and never
  the one in PostgreSQL. Rotate separately, with callers and workers paused:
  1. When rotating PostgreSQL's existing `midaz` role, connect to the RDS primary as the
     database administrator with `psql` and run `\password midaz`. The bootstrap Job skips
     an existing role; it does not rotate its password.
  2. For the chosen datastore/user, update both the declared provisioning's app credential
     source (the bootstrap Job's app Secret only where permitted) and each consumer's
     effective source (component Secret or retained operator Secret). Keep their passwords
     equal, including a retained `mongodb-root-password` override. Include enabled CRM and
     Tracer consumers; Tracer's `DB_PASSWORD` must resolve to the new password before its
     `pre-upgrade` migration hook runs. Update managed external sources and wait for all
     Secrets to sync before upgrading.
  3. For TLS-enabled DocumentDB, execute the independent [declared provisioning](#documentdb-tls)
     with verified CA/hostname and keep the stock MongoDB Job off. For permitted enabled
     bootstrap Jobs, run a Helm upgrade or Argo CD sync (`post-install,pre-upgrade` / `Sync`);
     editing a Secret alone runs none. Wait for provisioning to succeed and verify direct
     access with the application users and new credentials to PostgreSQL, each configured
     DocumentDB database and RabbitMQ. Do not wait for a pod to become Ready as proof that
     its MongoDB credentials work.
  4. Existing Secrets do not change the chart's Secret checksum. After provisioning and
     validation, run `kubectl rollout restart deployment/<deployment> -n <namespace>` for
     every consumer of the changed login, including enabled CRM and Tracer where applicable.
     Check `kubectl rollout status` for each and exercise affected reads and writes before
     resuming work.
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
  and readiness does not prove MongoDB access. Remove
  `RABBITMQ_DEFAULT_USER` and `RABBITMQ_CONSUMER_USER` from `ledger.configmap`: the RabbitMQ
  Job still runs and creates their defaults, `transaction` and `consumer`. Keep their passwords
  in `RABBITMQ_DEFAULT_PASS` and `RABBITMQ_CONSUMER_PASS` if the release already uses those
  users; choose new ones only when switching from other users.

### postgres → `ledger.configmap`

| Terraform | Chart env var |
|---|---|
| `endpoint` | `DB_ONBOARDING_HOST`, `DB_TRANSACTION_HOST` |
| `port` | `DB_ONBOARDING_PORT`, `DB_TRANSACTION_PORT` |
| `replica_endpoint` (or the primary when there is no replica) | `DB_ONBOARDING_REPLICA_HOST`, `DB_TRANSACTION_REPLICA_HOST` |

There is **no plain `DB_HOST` / `DB_PORT`** on the application containers — those
names exist only inside the chart's bootstrap Jobs. Do not wire them.

`DB_ONBOARDING_NAME` and `DB_TRANSACTION_NAME` are **not** emitted: the chart defaults,
`onboarding` and `transaction`, are the databases its Job creates.

The replica host and port are always emitted, and point at the primary when there is no
read replica. The ledger does not start without the replica passwords.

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

`MONGO_*_PARAMETERS` carries `retryWrites=false`, which is mandatory —
DocumentDB does not implement retryable writes and every driver enables them by
default, so omitting it makes every write fail. `tls=true` is appended when
`documentdb_tls = "enabled"`.

#### DocumentDB TLS

Keep `MONGO_*_HOST` as the actual DocumentDB writer endpoint covered by the cluster certificate. `documentdb_tls = "enabled"` appends `tls=true` to `MONGO_*_PARAMETERS`; retain mandatory `retryWrites=false` and all other required parameters. This does not configure other clients' trust.
For ledger 4.8 with lib-commons/v7 v7.54.0, URI-driven TLS trusts the embedded AWS RDS CA bundle; no CA mount is required. A custom CA uses base64-encoded PEM in `ledger.configmap.MONGO_*_TLS_CA_CERT`, not a file path or Secret.
Standalone CRM 3.8.4 must set `crm.configmap.MONGO_TLS_CA_CERT` to single-line base64-encoded PEM of the [RDS CA bundle for the DocumentDB region](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html). Do not put the global bundle in an environment variable: Linux limits the size of a single variable. Ledger URI trust does not configure CRM trust.

Chart 11.11.1's MongoDB Job uses stock `mongo:8`, without the RDS private CA or a setting to supply it. Its TLS `insecure` default skips certificate and hostname checks; setting it to `false` alone does not make bootstrap work. Product Console chart 4.5.30's Job also skips both checks when TLS is on. Do not use either stock Job for TLS-enabled DocumentDB.
Before enabling TLS, or installing, upgrading or syncing against TLS-enabled DocumentDB, set `global.externalMongoDefinitions.enabled: false` in Midaz and Console. Use independent provisioning declared as code and managed by the institution, such as a reviewed provisioning Job using `mongosh --tls --tlsCAFile <region>-bundle.pem` and the actual writer host. Credentials must come from Secrets, never command arguments; no ad hoc manual grants or permission changes.
That process must provision each application user, its selected password (the current one on upgrade) and the full role list for its chosen databases. Keep administrator, runtime and Console credentials separate. Check Console collisions [before any change](#users-created-by-the-chart); verify each login, CA trust and hostname before cutover. Stop if provisioning or trust is not ready; never bypass verification or disable TLS on an existing TLS cluster.

All three example templates still ship with TLS `"disabled"`, matching `products/shared-resources/documentdb`; this is not advice to enable TLS in isolation.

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

`RABBITMQ_PORT_HOST` is the AMQPS port. `helm_values` also emits `RABBITMQ_PORT_AMQP`
and `RABBITMQ_PROTOCOL`, which this chart ignores.

`RABBITMQ_URI` is a **scheme**, not a URI. `amqps` is mandatory: AmazonMQ for RabbitMQ
publishes no plaintext AMQP listener, so the chart default `amqp` cannot connect at all.

**`RABBITMQ_HOST` is the raw broker host**, always, with no switch to flip. The
client speaks AMQPS and the broker certificate covers `*.mq.{region}.on.aws`
only, so it is the one host that works. The cost is that replacing the broker
changes `RABBITMQ_HOST` and is therefore a Helm values change — regenerated by
`terraform output`, so nothing is hardcoded, but the release has to be
re-rendered.

The ledger does not start until the [chart's Job](#users-created-by-the-chart) has created
the users `transaction` and `consumer` and the queues; use the management and AMQPS
connection settings above.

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

The shared secret names carry no topology suffix, so the RabbitMQ one resolves
whether the shared broker is `-single` or `-cluster`.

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
