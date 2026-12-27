# Lerian-terraform-foundation Changelog

## [3.0.1](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v3.0.1)

🔄 Behavior changes:
- The AWS guide now has new installations keep the chart's Valkey instead of using ElastiCache, because in non-cluster mode ElastiCache does not persist every write, so a failover can lose a confirmed balance change or let a request post twice. The trade-off is a single pod in one Availability Zone, so posting stops until it recovers. The guide now covers sizing, safe recovery of the volume after node failure, and EKS node replacement. Existing ElastiCache installations keep their current store, and the stack, inputs and outputs remain available. (#122, @fredcamaral)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v3.0.0...v3.0.1)

---

## [3.0.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v3.0.0)

⚠️ Breaking changes / action required:
- The DocumentDB stacks now require Terraform `1.16.3` or later, where they accepted `1.5` before. With an older version `terraform init` stops with a version error and nothing changes in the environment, so upgrade Terraform before touching these stacks again, routine changes included; `1.16.0` to `1.16.2` are not enough because they still delete the key on a forced replace. (#121, @fredcamaral)

🛠️ Fixes:
- Destroying a DocumentDB stack that keeps a final snapshot (`skip_final_snapshot = false`, as in the stg and prd examples) no longer schedules the deletion of the only KMS key that decrypts the snapshot. The key is taken out of the state and left in AWS, the alias goes with the stack so the same stack can be created again, and the key now lives in a small local module under the same state addresses. (#121, @fredcamaral)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v2.0.1...v3.0.0)

---

## [2.0.1](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v2.0.1)

✨ Features:

- The GCP example stack has a new `durable_writes` variable. When set to `true`, it renders `noeviction` and writes every change to disk before answering (AOF, `append_fsync = ALWAYS`). It defaults to `false`, and the example sets it to `true` for a new instance. (#120, @fredcamaral)

🛠️ Fixes:

- The shared AWS cache group and the Azure cache no longer evict keys, since both now use `noeviction`. Previously the AWS group evicted keys when full (`volatile-lru`, the engine default) and the Azure cache evicted any key, which could drop balances not yet in PostgreSQL, idempotency keys and open fee debts. (#120, @fredcamaral)
- The Azure `shard_count` keeps its default of 2, but the example now uses `0` (no cluster) for a new cache, because the default Midaz engine refuses cluster mode. The Azure README now says not to use this stack for Midaz, because the service runs Redis 6.0, is closed to new customers and is retired in 2028. The READMEs also state what these settings do not cover, for example that ElastiCache without cluster mode cannot write each change to disk. (#120, @fredcamaral)

🧰 Maintenance:

- The `release` job in `ci.yml` now resolves its runner through org variables as `vars.RELEASE_RUNNERS || vars.FALLBACK_RUNNERS`, so it never runs on a Blacksmith runner, and a new `runner-labels.yml` workflow enables the runner-labels lint. (#117, @fredcamaral)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v2.0.0...v2.0.1)

---

## [2.0.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v2.0.0)

⚠️ Breaking changes / action required:
- Environments with a RabbitMQ `3.13` broker whose tfvars do not set `engine_version` now plan an upgrade to `4.3`, which AWS rejects. Direct module callers that do not set `host_instance_type` move from `mq.m5.large` to `mq.m7g.large`, which reboots the broker and shrinks a cluster node's disk from 200 GB to 15 GB. Before applying, pin `engine_version = "3.13"` and your current `host_instance_type` in `envs/<env>.tfvars`, then follow the UPGRADE-GUIDE. (#115, @bedatty)

🔄 Behavior changes:
- New AmazonMQ RabbitMQ brokers created from the AWS examples now default to RabbitMQ `4.3` on Graviton (`mq.m7g.*`). The stg/prd examples and the module default use `mq.m7g.large`, and dev stays on `mq.m7g.medium`. (#115, @bedatty)
- The module now fails at plan time when an engine of major version `4` or higher is paired with a non-`mq.m7g` instance type, instead of letting AmazonMQ reject the broker at creation. `3.13` on `mq.m5` still plans. (#115, @bedatty)

🛠️ Fixes:
- `terraform init` in `examples/azure/network` works again. The archived Azure network module, which the registry now answers with a 404, is sourced from its `5.3.0` GitHub tag with the same module code and address, so existing state only needs `terraform init` re-run. (#116, @bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.16.3...v2.0.0)

---

## [1.16.3](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.16.3)

✨ Features:
- Added an opt-in `node_groups.<key>.desired_capacity_owner` setting for the AWS EKS foundation. The default `"external"` leaves existing node groups and their creation-only `desired_size` behavior unchanged. Setting `"terraform"` gives Terraform full ownership of the group's scaling configuration, including `desired_size`, so desired-only scaling and raising `min_size` above the live desired count now work. Ownership is reported per configuration key in `node_group_capacity_owners` and is independent of `create_autoscaler_role`. Terraform-owned groups reject discovery tags and currently require shared security groups (`create_security_group=false`). (#114, @bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.16.2...v1.16.3)

---

## [1.16.2](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.16.2)

🛠️ Fixes:
- Creating a DocumentDB cluster from the AWS product stack examples no longer fails on a rejected `docdb5.0` parameter group. Every DocumentDB `.tfvars-example` now sets `engine_version = "5.0.0"` next to `parameter_group_family = "docdb5.0"`, and the `mongodb-documentdb` module now validates the family format and refuses, at plan time, a pinned version whose major.minor does not match the family. Environments already generated from older examples should add this pin before creating a new cluster. Leave `engine_version` null only to keep the version AWS chose for an existing cluster, which still shows no diff. (#110, @bedatty)

🧰 Maintenance:
- The EKS example's five IRSA roles moved from `terraform-aws-modules/iam` v5 (`5.60.0`) to `iam-role-for-service-accounts` `~> 6.11` (`6.11.3`), which clears the deprecated-region warning from `terraform validate`. Role names and root inputs and outputs are unchanged, and the release-notes CI caller now uses `release-notes.yml` instead of the deprecated `gptchangelog.yml`. (#111, #113, @bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.16.1...v1.16.2)

---

## [1.16.1](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.16.1)

Fixes:
- Made the S3 lockfile an opt-in, staged migration to improve flexibility in AWS environments. (@bedatty)
- Locked Terraform state with an S3 lockfile instead of DynamoDB for better state management. (@bedatty)

Improvements:
- Routed the public repository's CI jobs to `PUBLIC_RUNNERS` for optimized job execution. (@bedatty)
- Resolved runners through organization variables only, streamlining the CI configuration. (@bedatty)

Documentation:
- Updated documentation to ensure every writer is aware of the environment's lock mode during the lockfile move. (@bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.16.0...v1.16.1)

---

## [1.16.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.16.0)

Features:
- Added zone redundancy and high availability configuration for PostgreSQL Flexible Server and improved validation checks. (@guimoreirar)

Fixes:
- Applied high availability toggles in place and raised the Azure Kubernetes Service provider version floor. (@fredcamaral)
- Ensured no standby configuration without zone redundancy and maintained compatibility for Redis inputs. (@fredcamaral)
- Pinned the Azure Redis provider to the `3.x` line. (@bedatty)

Improvements:
- Standardized the agent compatibility policy in documentation. (@fredcamaral)
- Formatted the Azure Redis provider block for better readability. (@bedatty)
- Migrated CI workflow jobs to Blacksmith runners. (@fredcamaral)
- Consolidated the `main` branch as the only branch by integrating fixes from `develop`. (@fredcamaral)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.15.1...v1.16.0)

---

## [1.15.1](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.1)

Features:
- Migrate shared workflows to `shared-workflows-public`. (@bedatty)

Fixes:
- Install only this repository's Git hooks during `make init`. (@fredcamaral)

Improvements:
- Clean the public repository of internal names, mixed regions, and hook deletion. (@fredcamaral)
- Keep a local `environments.conf` file out of the repository. (@fredcamaral)
- Remove internal tool names from comments and documentation. (@fredcamaral)
- Use a consistent example region, `us-east-1`, in every `tfvars` example. (@fredcamaral)
- Move the license from Apache `2.0` to Elastic License `2.0`. (@fredcamaral)
- Retire the `lerian.dev` estate roots. (@fredcamaral)
- Drop references to tooling not shipped with this tree. (@fredcamaral)
- Complete the support matrix and remove the region caveat. (@fredcamaral)
- Improve the accuracy of wording related to the environments file and secrets role. (@fredcamaral)
- State where AWS passwords are stored and who may assume the roles. (@fredcamaral)
- Scope AWS ESO prefixes and stack repeats per environment. (@fredcamaral)
- Edit `tfvars` before planning in the AWS README. (@fredcamaral)
- Close gaps in the AWS walkthrough for paste, PRD, and teardown. (@fredcamaral)
- Take issues from anyone and pull requests only from Lerian. (@fredcamaral)
- Clarify what the installed Git hooks check. (@fredcamaral)
- Show the AWS path as plain Terraform. (@fredcamaral)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.15.0...v1.15.1)

---

## [1.15.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.0)

Features:
- Record the creator of a state bucket in AWS, ensuring this information is captured once. (@bedatty)

Improvements:
- Add test coverage for the `CreatedBy` field in the AWS bootstrap tag contract. (@bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.14.0...v1.15.0)

---

## [1.15.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.0)

Features:
- Record the creator of a state bucket in AWS, ensuring this information is captured once. (@bedatty)

Improvements:
- Add test coverage for the `CreatedBy` attribute in the AWS bootstrap tag contract to ensure it functions as expected. (@bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.14.0...v1.15.0)

---

## [1.15.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.0)

Features:
- Record the creator of a state bucket to enhance tracking and auditing capabilities. (@bedatty)

Improvements:
- Add test coverage for the `CreatedBy` attribute in the bootstrap tag contract to ensure proper functionality. (@bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.14.0...v1.15.0)

---

## [1.15.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.0)

Features:

- Record the creator of a state bucket in AWS, ensuring this information is captured once. (@bedatty)

Improvements:

- Add test coverage for the `CreatedBy` attribute in the AWS bootstrap tag contract to ensure it functions as expected. (@bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.14.0...v1.15.0)

---

## [1.15.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.0)

Features:

- Record the creator of a state bucket in AWS, ensuring this information is captured once. (@bedatty)

Improvements:

- Add test coverage for the `CreatedBy` attribute in the AWS bootstrap tag contract to verify its correct implementation. (@bedatty)

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.14.0...v1.15.0)

---

## [1.15.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.0)

- **Features:**
  - Record who created a state bucket, once (#95)
  - Record who created a state bucket, once

- **Tests:**
  - Cover CreatedBy in the bootstrap tag contract

Contributors: @bedatty, @lerian-studio-midaz-push-bot[bot]

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.14.0...v1.15.0)

---

## [1.15.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.15.0)

- **Features**
  - Record who created a state bucket, once (#95)
  - Record who created a state bucket, once

- **Tests**
  - Cover CreatedBy in the bootstrap tag contract

Contributors: @bedatty, @lerian-studio-midaz-push-bot[bot]

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.14.0...v1.15.0)

---

## [1.14.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.14.0)

- **Features:**
  - Add lender S3 root for issuance custody.

- **Improvements:**
  - Update CHANGELOGs for lerian-terraform-foundation:v1.13.0.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.13.0...v1.14.0)

---

## [1.13.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.13.0)

- Features:
  - Allow each upload role to trust a chosen list of git refs.

- Improvements:
  - Refactor AWS to make upload refs a set and remove unreachable refusals.
  - Document refs on the migrations upload roles.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.12.0...v1.13.0)

---

## [1.12.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.12.0)

- **Features:**
  - Added support for running Midaz Valkey with a `maxmemory-policy` set to `noeviction`.
  - Introduced IRSA root for `products/lender/secrets`.
  - Enabled trust for several repositories from a single GitHub OIDC root.

- **Fixes:**
  - Narrowed the lender role to its M2M credentials and tested its policy.
  - Moved the gateway upload role in code and ensured shared role names are refused.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.11.0...v1.12.0)

---

## [1.11.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.11.0)

- Features:
  - Add bootstrap cost tags and propagation tests for AWS.

- Fixes:
  - Preserve Terraform test JSON output in CI for AWS.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.10.0...v1.11.0)

---

## [1.11.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.11.0)

- Features:
  - Added bootstrap cost tags and propagation tests for AWS foundation.

- Fixes:
  - Preserved Terraform test JSON output in CI for AWS foundation.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.10.0...v1.11.0)

---

## [1.11.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.11.0)

- Features:
  - Add bootstrap cost tags and propagation tests.

- Fixes:
  - Preserve Terraform test JSON output in CI.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.10.0...v1.11.0)

---

## [1.10.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.10.0)

- **Features:**
  - Added streaming-hub valkey root stack.

- **Fixes:**
  - Locked streaming-hub valkey from the first apply.
  - Defaulted streaming-hub valkey to the locked posture.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.9.3...v1.10.0)

---

## [1.9.3](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.9.3)

- Fixes:
  - The hosted zone guard has been updated to return to `prevent_destroy = true`, ensuring better protection against accidental deletions.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.9.2...v1.9.3)

---

## [1.9.2](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.9.2)

- Fixes:
  - Resolved an issue where the DNS root was incorrectly marked as destroyable, ensuring stability and preventing unintended deletions.
  
Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.9.1...v1.9.2)

---

## [1.9.1](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.9.1)

- Fixes:
  - Restrict the cert-manager role to TXT challenge records.
  - Fence the challenge name and refuse any wildcard ARN.
  
- Improvements:
  - Document what the challenge-name fence does to CNAME delegation.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot]

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.9.0...v1.9.1)

---

## [1.9.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.9.0)

Features:
- Added `products/network/lerian-dev-zones` to enhance network configurations.

Fixes:
- Resolved an issue in AWS where the apply process would fail if the certificate had no matching validation option.
- Corrected the indexing of the `domainFilters` key and updated the `tfvars` example for clarity.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.8.0...v1.9.0)

---

## [1.8.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.8.0)

- **Features**
  - Added consignado product roots, including Secrets Manager IRSA and the public edge.
  - Introduced the vpc-peering-requester root for the control plane.
  - Added the vpc-peering-accepter root for the app stacks.
  - Implemented the route53-delegation root for the child zones.
  - Added the oidc-cross-account-role root for the control plane.

- **Fixes**
  - Ensured the ESO role has access to the installation/ prefix where the KEK resides.
  - Corrected the custody Deny to be anchored at both ends and to this account with its eight verbs.
  - Made the borrowed S3 policies an explicit input to ensure clarity and correctness.
  - Refused narrowed custody Deny and unverified peering requests to improve security.
  - Rejected invalid apply_method at plan time to prevent runtime errors.

- **Improvements**
  - Renamed the underwriter product root to lender for better clarity.
  - Published iam_policy_names from the tenant-manager S3 root to enhance visibility.
  - Collapsed a tautological conditional in an output for code simplification.
  - Corrected documentation to accurately describe mechanisms and outputs.
  - Made TLS an invariant of every postgres root to ensure consistent security.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot], @radagast-lerian[bot]

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.7.0...v1.8.0)

---

## [1.7.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.7.0)

- **Features:**
  - Allow peered CIDRs through the database network ACL.

- **Fixes:**
  - Refuse a non-IPv4 peer CIDR at plan time.
  - Bound the peer CIDR list to the network ACL quota.

Contributors: @fred, @lerian-studio-midaz-push-bot[bot],

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.6.0...v1.7.0)

---

## [1.6.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.6.0)

- **Features:**
  - Added `lerian-infra`, the Go orchestrator for Terraform roots.
  - Introduced `lerian-infra` with managed templates, secret references, and a release pipeline.
  - Rewrote `deploy.sh` for the v2 AWS layout.
  - Added AWS product stacks for various plugins and services, including `plugin-br-pix-switch`, `br-sfn`, `br-sisbajud`, `matcher`, and more.
  - Introduced AWS modules for naming, network contracts, and datastore configurations.

- **Fixes:**
  - Addressed the private DNS record by zone ID for Azure.
  - Removed committed Terraform plan files and widened the ignore pattern.
  - Generated URL-safe credentials in every AWS datastore module.

- **Improvements:**
  - Scoped the `tfsec` logging exception to the AWS state bucket.
  - Allowed AWS, GCP, and Azure as commit scopes in CI.
  - Migrated CI workflows to Blacksmith runners.

Contributors: @ferr3ira-gabriel, @ferr3ira.gabriel, @fred, @lerian-studio-midaz-push-bot[bot], @primo.ruiz.v

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.5.0...v1.6.0)

---

## [1.5.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.5.0)

Features:
- Added support for AmazonMQ cluster mode.
- Upgraded documentation to include details on AmazonMQ cluster mode.

Fixes:
- Addressed feedback from CodeRabbit review to improve code quality.

Improvements:
- Reorganized AmazonMQ documentation into a dedicated docs folder for better structure and accessibility.

Contributors: @ferr3ira-gabriel, @ferr3ira.gabriel

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.4.0...v1.5.0)

---

## [1.5.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.5.0)

- Features:
  - Added support for AmazonMQ cluster mode.
  - Upgraded documentation to include AmazonMQ cluster mode support.

- Fixes:
  - Addressed feedback from CodeRabbit review.

- Improvements:
  - Reorganized AmazonMQ documentation into a dedicated docs folder.

Contributors: @ferr3ira-gabriel, @ferr3ira.gabriel

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.4.0...v1.5.0)

---

## [1.4.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.4.0)

- **Features:**
  - Updated AWS instance types to newer generation (m7g) and added disclaimer for instance type selection.

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.3.0...v1.4.0)

---

## [1.3.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.3.0)

- **Features:**
  - Added AWS Load Balancer Controller support for EKS clusters.
  - Improved EKS configuration with additional security and networking options.

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.2.0...v1.3.0)

---

## [1.2.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.2.0)

- **Features:**
  - Added DocumentDB infrastructure module for MongoDB-compatible database deployments.
  - Updated EKS tfvars and addons configuration.

- **Improvements:**
  - Updated AWS EKS Terraform module to v21.0 with renamed parameters.

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.1.0...v1.2.0)

---

## [1.1.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.1.0)

- **Features:**
  - Created AmazonMQ module for RabbitMQ broker deployments.
  - Created DocumentDB module for MongoDB-compatible deployments.
  - Added optional TLS parameter for RDS and Valkey modules.
  - Added KMS key encryption for DocumentDB.
  - Added storage encryption for DocumentDB.
  - Added components for different cloud providers (AWS, GCP, Azure).
  - Added CosmosDB module for Azure resources.

- **Fixes:**
  - Excluded audit logging for RabbitMQ vulnerability in tfsec.
  - Removed unusable parameters from modules.

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.0.2...v1.1.0)

---

## [1.0.2](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.0.2)

- **Fixes:**
  - Fixed small issues on AWS template configurations.

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.0.1...v1.0.2)

---

## [1.0.1](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.0.1)

- **Fixes:**
  - Updated deploy script and infrastructure configurations.

- **Improvements:**
  - Updated GKE setup for ARM compatibility.

[Compare changes](https://github.com/LerianStudio/lerian-terraform-foundation/compare/v1.0.0...v1.0.1)

---

## [1.0.0](https://github.com/LerianStudio/lerian-terraform-foundation/releases/tag/v1.0.0)

- **Features:**
  - Initial release of Midaz Terraform Foundation.
  - AWS infrastructure modules: VPC, Route53, RDS, Valkey, EKS, AmazonMQ.
  - GCP infrastructure modules: VPC, Cloud DNS, Cloud SQL, Valkey, GKE.
  - Azure infrastructure modules: Network, DNS, Database, Redis, AKS.
  - Multi-cloud deployment script with interactive prompts.
  - Semantic versioning with automated releases.

- **Improvements:**
  - Enhanced security configurations across all cloud providers.
  - Standardized naming conventions for infrastructure components.

[View all changes](https://github.com/LerianStudio/lerian-terraform-foundation/commits/v1.0.0)

