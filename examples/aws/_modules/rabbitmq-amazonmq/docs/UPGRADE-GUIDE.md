# AmazonMQ Upgrade Guide

This guide has two parts: upgrading an existing RabbitMQ 3.13 broker to 4.x
(next section), and migrating a single-instance broker to cluster mode (the rest
of the file, which starts at "Single Instance to Cluster Mode").

## Upgrading an existing broker from RabbitMQ 3.13 to 4.3

New brokers created from this repo's examples come up on RabbitMQ 4.3 on
`mq.m7g.*`. A broker that already exists on 3.13 must not simply follow the new
defaults.

**Pin both values first.** The product roots now default `engine_version` to
`"4.3"` (it was `"3.13"`). Their `host_instance_type` default was already
`mq.m7g.medium` and did not change, so an existing product-root env that does
not pin `host_instance_type` sees no instance change from this release. The
module's own defaults moved (`engine_version` to `"4.3"`, `host_instance_type`
from `mq.m5.large` to `mq.m7g.large`); that matters only to a caller that uses
the module directly, who would also see an instance type change that reboots the
broker. An existing env whose tfvars does not pin `engine_version` would plan an
engine change from 3.13 straight to 4.3, which AWS rejects (there is no direct
3.13 to 4.3 path). Set `engine_version = "3.13"` and the broker's current
`host_instance_type` explicitly in the env tfvars until you are ready to move,
so a later change of either default cannot reach the broker unannounced. Note
that an unpinned `host_instance_type` in a stg or prd env lands on the
product-root default `mq.m7g.medium`, which for a cluster means 5 GB of disk per
node and a size AWS rates for evaluation. This pin is only for a broker that
still runs 3.13. A broker already on 4.x must pin its current version (for
example `"4.2"`) until you choose to move it, because a plain apply on the
unpinned 4.3 default plans the 4.2 to 4.3 upgrade; and it must never be pinned
back to 3.13: AWS rejects downgrades.

**A broker already on 4.x** (created on 4.x, upgraded by AWS, or already moved
by you) is affected differently: with the default `resource_limits`, its first
apply after adopting this module creates the module configuration and attaches
it, which **replaces any configuration attached outside Terraform** (keys set
there, such as a `connection_max` raised in the console, are lost) and reboots
the broker: immediately with `apply_immediately = true` (the dev default, an
unannounced outage), or at the maintenance window with `false`. Before applying,
read the whole configuration the broker uses now: `aws mq describe-broker`
gives its id and revision under `Configurations.Current`, and
`aws mq describe-configuration-revision` returns its content base64-encoded in
`Data`. The module renders only the eight `resource_limits` keys. If the current
configuration holds only those limits (AWS's generated defaults described in
the check below do not count), copy the limits into `resource_limits`, and run
the apply in a window, or set `resource_limits = {}` for that first apply and
attach the configuration in a separate one (see "When `{}` is used" under step 5).
If it holds anything else, it is an externally configured broker (see the
check below): keep `resource_limits = {}` on it for good, because attaching the
module configuration would drop those keys at the next reboot, and set
`max_message_size` through its own configuration as described under
"Externally configured brokers: the path outside Terraform" below.

**Check for an externally configured broker before step 1.** An externally
configured broker is any broker, on 3.13 or 4.x, whose current configuration was
attached outside Terraform and holds keys the module cannot render (the module
renders only the eight `resource_limits` keys): `consumer_timeout` at another
value, `heartbeat`, OAuth 2.0, LDAP or mTLS settings, `aws.arns.*` and similar.
AWS creates a first configuration revision for a broker created without one,
so read the current one on each broker, 3.13 included, before step 1 and before
a first apply on a 4.x broker. `Data` comes back base64-encoded;
`base64 --decode` works on Linux and macOS:

```bash
aws mq describe-broker --broker-id <id> \
  --query '{Current:Configurations.Current,Pending:Configurations.Pending}'
aws mq describe-configuration-revision --configuration-id <cfg-id> \
  --configuration-revision <cfg-rev> --query Data --output text | base64 --decode
```

Keys at their AWS default values do not count. AWS's configurable-values page
lists `consumer_timeout` (1800000 ms) and
`secure.management.http.headers.enabled` (`true`) among the defaults, and the
revision AWS generates for a broker created without a configuration is
expected to hold just those two lines plus comments (AWS does not document its
content):

```text
secure.management.http.headers.enabled = true
consumer_timeout = 1800000
```

A configuration whose only keys are those two, at exactly those values, is not
external: the module configuration leaves both keys out, so the same AWS
defaults apply after step 4 or 5b (inferred, untested against AWS). That covers
a broker deployed from this repo before the module attached a configuration.
Any other key, or either key at a different value, makes the broker external.

If the content is external, set `resource_limits = {}` in its env tfvars now,
even while it still runs 3.13, and leave it there permanently: the module then
never creates or attaches a configuration for this broker. Steps 1, 2, 3 and 5a
apply to it unchanged. Step 4, step 5b, every "restore the map" instruction and
every resume gate that names the module configuration do not: use the path under
"Externally configured brokers: the path outside Terraform" after step 5. AWS
takes one configuration per broker, so a module configuration can never be added
next to an external one; it would replace it.

**Do not just change `engine_version`.** The order is below, and each step is
its own `terraform apply`, so you can confirm the broker is healthy in between.

1. **Move to `mq.m7g.*` on 3.13.** Change `host_instance_type` to an `mq.m7g.*`
   size (for example `mq.m5.large` to `mq.m7g.large`), keep
   `engine_version = "3.13"`. RabbitMQ 4 does not run on `mq.m5`. 3.13 on
   `mq.m7g` is valid. Expect a reboot; in a cluster AWS restarts one node at a
   time. **For a cluster this also shrinks each node's disk** from 200 GB on
   `mq.m5` to the `mq.m7g` default (15 GB on `mq.m7g.large`, 25 GB on
   `mq.m7g.xlarge`; 2 GiB of it is reserved as the disk-free limit). The size can
   only be raised once the broker is on 4.x, and only outside Terraform. Check
   per-node disk use and queue depth first, and choose a larger `mq.m7g` size if
   needed.
2. **Migrate classic queues to quorum queues.** Before the 3.13 to 4.2 step,
   migrate classic queues to quorum queues on any broker where that is possible,
   with the Amazon MQ queue migration tool (RabbitMQ web console under Admin >
   Queue Migration, or the HTTP API). It is mandatory for classic mirrored
   queues, which RabbitMQ 4 does not support and which make AWS block the upgrade
   (single-instance brokers cannot hold them; on cluster brokers AmazonMQ's
   default policy `ha-all`, owned by AWS, mirrors every classic queue). It is
   recommended for plain classic queues: they remain supported on 4.x, but the
   AWS pages disagree on whether they block the upgrade (the in-place page,
   `upgrading-rabbitmq-v3-to-v4-inplace.html`, says only mirrored queues do; the
   troubleshooting page,
   `troubleshooting-action-required-codes-rabbitmq-not-upgradeable-to-v4.html`,
   says "the broker has classic queues"), and quorum is AWS's durability
   recommendation on 4.x anyway. Queue type is fixed at declaration, so the
   migration is application work outside Terraform (new quorum queues with
   publishers and consumers moved over, or a policy and shovel based move). AWS
   recommends finishing it by 2027-05-14. AWS checks readiness when the upgrade
   starts. Both pages are under
   https://docs.aws.amazon.com/amazon-mq/latest/developer-guide/.
3. **Check Khepri, then 3.13 to 4.2.** First confirm the broker does not have
   the Khepri metadata store enabled. AWS documents that a 3.13 broker with
   Khepri enabled has no in-place path to 4: the upgrade eligibility check puts
   it in `CRITICAL_ACTION_REQUIRED` with `RABBITMQ_BROKER_NOT_UPGRADEABLE_TO_V4`
   and applies nothing. Check through the management API (the console URL is
   `terraform output console_url`; the user is `terraform output
   admin_username`). curl prompts for the password, which is in the secret
   `{product}-{env}-rabbitmq/password`, so it never reaches the command line
   where other local users could read it in the process list:

   ```bash
   curl -s -u "$(terraform output -raw admin_username)" \
     "$(terraform output -raw console_url)/api/feature-flags" \
     | jq '.[] | select(.name == "khepri_db") | {name, state}'
   ```

   `state` `"enabled"` means Khepri is on: do **not** run this step. AWS has no
   in-place path for it and points to a blue-green deployment, which AmazonMQ
   does not manage (`upgrading-rabbitmq-v3-to-v4-blue-green.html` on
   docs.aws.amazon.com/amazon-mq/latest/developer-guide/). With this module the
   side-by-side broker is a second module instance in a **separate root with its
   own state**, built like Step 1 of "Single Instance to Cluster Mode" below but
   with the same topology and `engine_version = "4.3"` (a new broker can start on
   4.3 directly). The broker name is `{product}-{env}-rabbitmq-{single|cluster}`,
   and the security group and the secret are named from `{product}-{env}` alone,
   so `append_deployment_suffix` cannot separate two brokers of the same
   topology: give the new root a different `product` value (for example
   `midaz-mqmig`; the module accepts any lowercase value up to 24 characters).
   The product roots under `examples/aws/products/` pin `product` by validation,
   so the new root calls the module directly, as the Step 1 snippet does, instead
   of being a copy of a product root. What changes against the single-to-cluster
   procedure: the new broker has the same topology and a new engine, queues and
   users are recreated on it (Step 2), and clients are repointed at the new
   `terraform output` endpoint and secret (`midaz-mqmig-{env}-rabbitmq/password`
   in the example); the old root is then destroyed. The new broker keeps the
   `-mqmig` names afterwards. `"disabled"` (or no `khepri_db` entry) lets you
   continue.
   Sources: `upgrading-rabbitmq-v3-to-v4-inplace.html` and
   `troubleshooting-action-required-codes-rabbitmq-not-upgradeable-to-v4.html`
   on docs.aws.amazon.com/amazon-mq/latest/developer-guide/.

   Then set `engine_version = "4.2"` **and `resource_limits = {}`** in the same
   apply. The module attaches a configuration only on a 4.x engine, and without
   `{}` this apply would create the 4.x configuration and attach it in the same
   `UpdateBroker` call as the engine change, while the broker still runs 3.13.
   AWS does not document that combination and it has not been run against AWS;
   `{}` is a precaution, not a documented AWS rule, and it keeps the upgrade
   (its own outage) free of a configuration change. AmazonMQ supports in-place
   upgrades from 3.13 to 4.2 only. An externally configured broker already has
   `{}` from the check above.

   **Run steps 3 and 4 in one planned window, with publishers stopped.** (For an
   externally configured broker, run step 3 and the path outside Terraform
   instead of step 4, in one window.) From the moment the broker runs 4.2 until
   the step 4 configuration is current, it enforces the 4.x default limits,
   524288-byte messages among them. A larger publish gets
   `406 PRECONDITION_FAILED`, and a publisher that does not use confirms loses
   it without noticing. In stg and prd set
   `apply_immediately = true` for both applies; with `false` the upgrade runs
   unattended at the maintenance window and the broker can sit on the defaults
   for hours before anyone runs step 4. Stop the publishers before the step 3
   apply and resume them only when the `describe-broker` check below shows the
   step 4 configuration as `currentConfig` with no `pendingConfig`. For an
   externally configured broker the gate is its own configuration: the id and
   revision you associated in the path outside Terraform, as `currentConfig`
   with no `pendingConfig`. The module's `<broker>-4.2` configuration does not
   exist for it and can never satisfy the gate.

   If the eligibility check finds classic queues or Khepri, AWS puts the broker
   in `CRITICAL_ACTION_REQUIRED` with `RABBITMQ_BROKER_NOT_UPGRADEABLE_TO_V4`,
   applies nothing and leaves the broker available for publishing and consuming.
   Per the AWS troubleshooting page, migrate the classic queues to quorum queues
   with the Amazon MQ queue migration tool (RabbitMQ web console, Admin > Queue
   Migration, or the HTTP API); if Khepri is enabled there is no in-place path,
   so use a blue-green deployment instead. Once the underlying issue is resolved
   Amazon MQ clears `CRITICAL_ACTION_REQUIRED` by itself, and AWS also lets you
   clear it by updating the broker engine version back to 3.13 with `UpdateBroker`.
   Do that outside Terraform: run `aws mq update-broker --broker-id <id>
   --engine-version 3.13` and keep `engine_version = "3.13"` pinned in the
   tfvars. Setting `"3.13"` in tfvars and applying does nothing: the provider
   reads the current `EngineVersion` (still 3.13), so the plan shows no change.
   With `apply_immediately = true`, the apply that triggered the check also
   errors, because the provider waits for the broker to reach `RUNNING` and it
   stays in `CRITICAL_ACTION_REQUIRED`. With `false` (the stg/prd examples) the
   apply succeeds and the check runs at the maintenance window.
   Source: `troubleshooting-action-required-codes-rabbitmq-not-upgradeable-to-v4.html`.
4. **Restore `resource_limits` (module-managed brokers only; an externally
   configured broker keeps `{}` and uses the path below instead).** Once
   `describe-broker` reports `EngineVersion` 4.2 with no pending values, remove
   the override (the module default raises `max_message_size` to 128 MiB, the
   3.13 behaviour; add the other limits your workload needs) and apply. This
   creates the configuration and attaches it; AWS applies it on a reboot, which
   the provider performs when `apply_immediately = true`. After the upgrade the
   broker is on the 4.x default limits (512 KiB messages among them) until this
   step lands, which is why the publishers stay stopped from step 3 until then.
   With `apply_immediately = false` (stg and prd examples) the new configuration
   waits for the maintenance window reboot, so in stg and prd set
   `apply_immediately = true` (or reboot the broker manually) for this apply, in
   the same window as step 3; the check below must show the configuration
   current before you resume the publishers or start step 5.
5. **4.2 to 4.3, in two applies.** 4.3 can only be reached from 4.2.
   - **5a.** Set `engine_version = "4.3"` **and `resource_limits = {}`** and
     apply. The module drops the 4.2 configuration from state (it is kept in AWS,
     see below) and sends the engine change with the broker's current
     configuration unchanged (see the note under the path outside Terraform);
     the broker block is optional and computed, so the broker keeps the
     configuration it has. Wait for `describe-broker` to show 4.3 with no
     pending values.
   - **5b.** (Module-managed brokers only.) Restore `resource_limits` and apply.
     The module creates the `<broker>-4.3` configuration (its engine version
     cannot change in place, so a 4.3 configuration is always a new object) and
     attaches it; AWS applies it on a reboot, as in step 4. An externally
     configured broker skips 5b and does the equivalent outside Terraform, with
     a new configuration for 4.3.

   Run 5a and 5b in one planned window too, with `apply_immediately = true` and
   the publishers stopped until the check shows the `<broker>-4.3`
   configuration current. For an externally configured broker, run 5a and the
   path outside Terraform in one window, and gate the publishers on its own
   configuration being current, never on a `<broker>-4.3` configuration. This
   repo has not verified whether the 4.2 configuration stays in effect once the
   engine is on 4.3; if it does not, the broker is on the 512 KiB default
   between the two applies, as after step 3.

   **This sequence is untested against AWS, and so is the single-apply
   alternative.** Both apply to module-managed brokers only: an externally
   configured broker keeps `{}`, so it has no single-apply variant and nothing
   to restore. Leaving the map set and changing only `engine_version`
   replaces the configuration (`create_before_destroy`) and switches the broker
   to the new one in the same `UpdateBroker` call as the engine change. AWS does
   not document that combination. Two applies are recommended because a failure
   then lands on the engine change alone, with nothing to unwind. If a single
   apply was run and failed after the new configuration was created, set
   `resource_limits = {}`, apply the engine change, confirm 4.3, then restore the
   map in a second apply (module-managed brokers); if that reports a name clash,
   delete the unused `<broker>-4.3` configuration by hand first.

   The old configuration is **kept in AWS** (the module sets `skip_destroy`;
   Terraform never deletes it). With `apply_immediately = false` the broker would
   still be using the old one until the maintenance window, and AWS refuses to
   delete a configuration in use. Delete the retired configuration by hand once
   no broker uses it.

   **When `{}` is used.** In three temporary cases, as precautions (none is a
   documented AWS rule, none has been run against AWS): step 3 (3.13 to 4.2),
   step 5a (4.2 to 4.3), and a first apply on a broker already on 4.x that you
   want to run apart from attaching the configuration. For a module-managed
   broker, restore the map in the next apply every time. The fourth case is
   permanent: an externally configured broker keeps `{}` for good, the restore
   rule does not apply to it, and its limits live in its own configuration (next
   section).

   **Externally configured brokers: the path outside Terraform.** The module
   never manages this broker's configuration (`resource_limits = {}` for good).
   Terraform still does the engine changes (steps 1, 3 and 5a); the limits go in
   through the AWS CLI. Use it in place of steps 4 and 5b, in the same window as
   the engine apply, with the publishers stopped. Nothing here has been run
   against AWS.

   1. Re-read `Configurations.Current` now (the check above), not the snapshot
      taken before step 1, and save its content as `current.conf`; copy it to
      `merged.conf`. In `merged.conf`, add `max_message_size = 134217728` and
      any other limit key the workload needs, or update the line if the key is
      already there (one line per key), and keep every other key. Limit
      keys exist on 4.x only (AWS fixes the limits on 3.13 and offers no
      override), so do this after the broker runs the 4.x engine. On 4.3,
      `consumer_timeout` no longer applies to classic queues, only to quorum
      queues.
   2. Choose where the content goes. A configuration is created for one engine
      version and cannot change it (`UpdateConfiguration` takes only `data` and
      `description`). A new revision of the current configuration is the
      smallest change, but whether AWS accepts 4.x limit keys in a revision of a
      configuration created for 3.13 is unverified, and so is whether a
      configuration created for 4.2 stays in effect on 4.3. The add-a-revision
      option applies to the 4.2 round only (after step 3) and carries that
      caveat. The 4.3 round (after step 5a) always creates a new 4.3
      configuration, as the module does. When in doubt, create a new
      configuration for the engine the broker runs now. `<engine-version>` is
      `4.2` after step 3 and `4.3` after step 5a:

      ```bash
      aws mq create-configuration --engine-type RABBITMQ \
        --engine-version <engine-version> \
        --name <broker-name>-<engine-version>-external \
        --query '{Id:Id,Revision:LatestRevision.Revision}'
      aws mq update-configuration --configuration-id <new-cfg-id> \
        --data "$(base64 < merged.conf | tr -d '\n')" \
        --description "external keys + resource limits" \
        --query '{Id:Id,Revision:LatestRevision.Revision,Warnings:Warnings}'
      ```

      `Warnings` must come back empty. `<new-rev>` below is the Revision that
      `update-configuration` prints (the merged content). It is never the
      Revision 1 that `create-configuration` prints: that one holds AWS's
      generated defaults and would drop every external key at the reboot.
      (`base64 --wrap=0`, used in the AWS
      examples, is GNU only; the pipe above works on macOS too.) In the 4.2
      round only, to add a revision instead, run just the second command with
      the current configuration id (`<cfg-id>`); no new id exists on that
      route.
   3. Associate it and reboot. The association adds a pending change only; a
      single-instance broker is offline during the reboot, a cluster reboots one
      node at a time. The CLI reference writes the shorthand as
      `Id=...,Revision=...`; the AWS Developer Guide example uses lowercase,
      which was not tested here:

      ```bash
      aws mq update-broker --broker-id <id> \
        --configuration Id=<new-cfg-id>,Revision=<new-rev>
      aws mq reboot-broker --broker-id <id>
      ```

      On the add-a-revision route write `Id=<cfg-id>,Revision=<new-rev>`.

   4. Gate: resume the publishers only when `describe-broker` shows this
      configuration id and revision as `Configurations.Current` and
      `Configurations.Pending` is empty, with the broker `RUNNING`, and the
      content of that revision matches what you intended: decode it with
      `describe-configuration-revision` (as in the check above) and diff it
      against `merged.conf`. The id and revision alone do not prove the content.
      The module's `<broker>-<version>` configuration is not part of this check.
      Not run against AWS.

   Keep `resource_limits = {}` in tfvars throughout; the broker's configuration
   block is optional and computed, so the plan shows no configuration diff. At
   the engine apply, the provider re-sends the broker's current configuration id
   and revision with the engine change (inferred from the provider source, not
   run here). Settle any pending configuration before an engine apply, or it is
   overwritten by the current one. If the configuration carries
   `aws.arns.assume_role_arn`, the identity running Terraform, and the one
   running `aws mq update-broker`, need `iam:PassRole` on that role. Delete a
   retired configuration with `aws mq delete-configuration` once no broker uses
   it; AWS answers 409 while one still does.

**Downtime.** During 3.13 to 4.2, "Amazon MQ blocks all external traffic to the
broker during the upgrade.", and the downtime depends on queue depth, so drain
queues first. The endpoint does not change and no endpoint or code change is
needed, provided the workload fits the 4.x limits and client requirements listed
under "Before 4.2" below. A single-instance broker is unavailable while it
restarts on the new version. AmazonMQ has no managed blue-green; running a
second broker yourself avoids the downtime but needs clients repointed. For 4.2
to 4.3 AWS states no specific downtime; the general engine-upgrade behaviour is
that a single-instance broker is offline while it reboots and a cluster takes
one node down at a time (inferred for this step, so test it in a lower
environment).

**`apply_immediately` decides when each step happens.** With `true` (the module
default) the change starts when `terraform apply` runs, so run it when you are
ready for the outage. With `false` (the stg and prd examples, and the
shared-resources root default) the apply only records the change and AWS performs
it in the next maintenance window. Until then the broker still reports its old
instance type and engine version, so `terraform plan` keeps showing the same
diff. Do not start a step before the previous one has really taken effect:

```bash
aws mq describe-broker --broker-id <id> \
  --query '{type:HostInstanceType,pendingType:PendingHostInstanceType,version:EngineVersion,pendingVersion:PendingEngineVersion,currentConfig:Configurations.Current,pendingConfig:Configurations.Pending}'
```

Every pending value (`pendingType`, `pendingVersion` and `pendingConfig`) must
be empty and `type`/`version`/`currentConfig` must show the result of the
previous step. A configuration change (step 4) also waits for a reboot when
`apply_immediately = false`. Alternatively set `apply_immediately = true` in the
env tfvars for the duration of the upgrade and run each apply inside a planned
outage.

**Before 4.2** (the 3.13 to 4.2 step brings these):

- Check connection, channel, queue and consumer counts against the 4.x default
  resource limits. A configuration that raises them can only be applied once the
  broker is on 4.x, and it needs another reboot to take effect, so if the
  workload exceeds the defaults, set them in `resource_limits` and apply right
  after the 3.13 to 4.2 step (step 4 above); on an externally configured broker
  put them in its own configuration instead (path outside Terraform, above).
- Check the quorum queue redelivery limit of 20 (messages redelivered more often
  are dead-lettered or dropped).
- Check client libraries: `amqplib` older than 0.10.7 or any client with
  `frame_max` below 8192 can no longer connect.

**Application checks before 4.3:** no transient non-exclusive queues, no
`basic.qos` with `global=true`, no `x-queue-version=1`, and no reliance on
`consumer_timeout` for classic queues. See "RabbitMQ 4 on AmazonMQ" in the module
README. After 4.x, per-queue CloudWatch metrics are gone (use the Prometheus
endpoint) and `auto_minor_version_upgrade` must remain `true`.

**3.13 end of support.** AWS deprecated 3.13 on 2026-12-15. From 2027-02-08 you
can no longer create 3.13 brokers or `mq.m5` brokers. On 2027-03-22 `mq.m5`
reaches end of life for RabbitMQ and AWS upgrades remaining `mq.m5` brokers to
`mq.m7g` in a maintenance window. On 2027-06-15 3.13 reaches end of support: AWS
upgrades single-instance brokers still on 3.13 to 4.2 in a maintenance window,
but does **not** upgrade cluster brokers, and a cluster broker still on 3.13
loses network access that day. Finish the path above before then. If AWS
performs either upgrade before you do, update `host_instance_type` /
`engine_version` in that env's tfvars to what the broker now reports before the
next apply. Otherwise Terraform plans a revert that AWS rejects. On a 4.x broker
with the default `resource_limits`, the next apply also creates the module
configuration and attaches it, and so reboots the broker when `apply_immediately
= true`; an externally configured broker, which keeps `{}`, is not touched.
Until that configuration is current the broker runs on the 4.x default limits,
512 KiB messages among them, so do not leave it for later. Run it in a window,
or set `resource_limits = {}` for that apply and attach the configuration in a
separate one (see "When `{}` is used" under step 5). An externally configured
broker gets its limits through the path outside Terraform instead.

---

## AmazonMQ Upgrade Guide: Single Instance to Cluster Mode

> **Migration note.** Migrated from the pre-v2 `examples/aws/amazonmq/docs`
> directory, removed in v2. Two things changed that matter for this procedure:
>
> 1. The AmazonMQ topology variable is now `broker_deployment_mode`, not
>    `deployment_mode`. The name `mode` is taken by the Lerian sharing contract
>    (`dedicated` / `shared`) and has nothing to do with broker topology.
> 2. There is **no DNS record in front of the broker**, and none is coming. An
>    intermediate revision of this module published a private-zone CNAME
>    (`rabbitmq.{product}.{dns_zone_name}`) and this guide used to say the CNAME
>    softened the endpoint change. That is no longer true, and the premise was
>    wrong anyway: the broker certificate covers `*.mq.<region>.on.aws`, AmazonMQ
>    exposes AMQPS only, so an alias in front of the broker fails hostname
>    verification. The endpoint churn this guide warns about is therefore real and
>    unmitigated - the broker id is part of the hostname, so a recreated broker is
>    a new host. It reaches consumers through `terraform output` (`endpoint` /
>    `amqp_endpoint`), which is how the Helm values are generated on every deploy.

## CRITICAL WARNING: Resource Recreation

**Migrating from `SINGLE_INSTANCE` to `CLUSTER_MULTI_AZ` causes RESOURCE RECREATION.**

This means:
- The existing broker will be DESTROYED
- All queues will be DELETED
- All pending messages will be LOST
- Application credentials need to be reconfigured
- A new cluster broker will be created with a new endpoint

### Why This Happens

AWS AmazonMQ does not support in-place upgrade from single-instance to cluster mode. Terraform will detect this as a resource replacement because:

1. The `broker_deployment_mode` change requires a new broker
2. The broker name changes (e.g., `midaz-dev-rabbitmq-single` to `midaz-dev-rabbitmq-cluster`)
3. The `subnet_ids` configuration changes (1 subnet to 2-3 subnets)

---

## Recommended Upgrade Procedure

**Our recommendation:** Create a NEW cluster broker alongside the existing single-instance broker, then switch traffic. Do NOT apply terraform changes directly over the existing broker.

### Prerequisites

Before starting the upgrade:

- [ ] Ensure you have at least 2-3 private subnets in DIFFERENT availability zones
- [ ] Verify the instance type is in the `mq.m7g.*` family for RabbitMQ 4.x (`mq.m5.*` only for a broker still on 3.13), in **either** topology. `mq.t3.micro` is no longer offered for RabbitMQ and `mq.t2.*` is not offered for RabbitMQ; either fails `CreateBroker`. Sizing up for the cluster is optional
- [ ] Plan for brief application restart during traffic switch
- [ ] Have application deployment access ready

### Step 1: Create New Cluster Broker (Keep Single Instance Running)

**Purpose:** Create the new cluster broker without destroying the existing single-instance.

Add a second instance of this module to the product root, alongside the existing
one, and configure it for cluster mode. Because `append_deployment_suffix` puts
`-single` / `-cluster` in the broker name, the two brokers do not collide:

```hcl
# Existing single-instance broker: keep it exactly as it is.
module "rabbitmq" {
  source = "../_modules/rabbitmq-amazonmq"

  product                = "midaz"
  environment            = "dev"
  broker_deployment_mode = "SINGLE_INSTANCE"
  host_instance_type     = "mq.m7g.medium"
  engine_version         = "3.13" # pin to what the existing broker runs; the module default is now "4.3"
}

# New cluster broker. Nothing to deconflict on the DNS side - neither module
# instance creates a record. Traffic is switched by repointing the Helm values
# at the new broker's endpoint in Step 5.
module "rabbitmq_cluster" {
  source = "../_modules/rabbitmq-amazonmq"

  product                = "midaz"
  environment            = "dev"
  broker_deployment_mode = "CLUSTER_MULTI_AZ"
  host_instance_type     = "mq.m7g.large"
  engine_version         = "4.3" # a new broker can start on 4.3 directly
}
```

The new cluster starts on 4.3, so the application must pass the "Before 4.2" and
"Application checks before 4.3" lists above before Step 5 repoints clients. The
queue creation in Step 2 without an `x-queue-type` argument creates quorum queues
on 4.x.

Note: the two module instances would collide on the secret and the security
group, which are named from `module.naming.name` without the topology suffix. For
the duration of the migration, run the cluster broker from a separate root stack
(its own state and its own `product` value, e.g. `midaz-mqmig`), or import the
existing secret into the new instance. Apply the new stack:

```bash
terraform init
terraform apply -var-file=envs/dev.tfvars
```

**Expected duration:** ~10 minutes for cluster creation.

At this point you will have BOTH brokers running:
- `midaz-dev-rabbitmq-single` (existing, still serving traffic)
- `midaz-dev-rabbitmq-cluster` (new, ready to receive traffic)

### Step 2: Setup Queues and Credentials on New Cluster

**Purpose:** Prepare the new cluster with the same queue configuration.

```bash
# Get new cluster endpoint
terraform output amqp_endpoint   # full amqps://host:5671 URI
terraform output console_url              # https URL on 443, used as <new-cluster-console-url> below

# Retrieve password securely to a temporary file (not stdout/shell history)
umask 077
aws secretsmanager get-secret-value \
  --secret-id "midaz-dev-rabbitmq/password" \
  --query SecretString --output text --no-cli-pager > /tmp/mq_password.txt
chmod 600 /tmp/mq_password.txt

# Create queues on new cluster using RabbitMQ Management API
# Read password from file to avoid exposing in environment variables
curl -u "rabbitmqadmin:$(cat /tmp/mq_password.txt)" -X PUT \
  <new-cluster-console-url>/api/queues/%2F/your-queue-name \
  -H "content-type: application/json" \
  -d '{"durable": true}'
```

> **Security Note:** Avoid exporting secrets to environment variables (`export MQ_PASSWORD=...`) as they persist in shell history and process listings. The `/tmp/mq_password.txt` file will be used in Steps 4 and 7 - clean it up after Step 7 completes.

### Step 3: Turn Off Traffic to Midaz Application

**Purpose:** Prevent new messages from being added to queues during switch.

Disable incoming traffic to your Midaz application. The method depends on your infrastructure setup (ingress controller, load balancer, API gateway, etc.).

### Step 4: Drain Existing Queues

**Purpose:** Process all pending messages to prevent data loss.

```bash
# Monitor queue depths until empty (using credentials from temp file).
# <old-broker-console-url> is `terraform output console_url` in the old
# broker's root.
curl -u "rabbitmqadmin:$(cat /tmp/mq_password.txt)" \
  <old-broker-console-url>/api/queues | jq '.[] | {name, messages}'
```

**Verification:** All queues should show `messages: 0` before proceeding.

### Step 5: Switch Application to New Cluster

**Purpose:** Point the application to the new cluster broker.

Update your application's Helm values with the new cluster endpoint and credentials, then redeploy.

### Step 6: Re-enable Traffic

Re-enable incoming traffic to your Midaz application using the same method you used to disable it.

### Step 7: Verify Operation

```bash
# Check application logs for successful connections
kubectl logs -l app=midaz-app | grep -i rabbitmq

# Verify messages are being processed on new cluster
curl -u "rabbitmqadmin:$(cat /tmp/mq_password.txt)" \
  <new-cluster-console-url>/api/queues | jq '.[] | {name, messages}'

# Clean up: remove temporary password file after verification
rm -f /tmp/mq_password.txt
history -c  # Optional: clear shell history if password was accidentally exposed
```

### Step 8: Destroy Old Single-Instance Broker (After Stabilization)

**Purpose:** Clean up the old broker after confirming the new cluster is stable.

**Wait at least a few hours** before destroying the old broker, in case you need to rollback.

```bash
cd examples/aws/products/midaz/rabbitmq
terraform destroy -var-file=envs/dev.tfvars
```

Once a 4.x configuration exists, `terraform destroy` leaves the `<broker>-<version>`
configurations in AWS (the module sets `skip_destroy`); delete them by hand once
the broker is gone.

---

## Alternative: In-Place Upgrade (NOT RECOMMENDED)

**WARNING: We strongly advise against applying this change directly over an existing AmazonMQ broker in production environments.**

If you choose to upgrade in-place:
- The existing broker will be **DESTROYED**
- All queues, messages, and configurations will be **PERMANENTLY LOST**
- There is **NO ROLLBACK** option
- Downtime is approximately **10-15 minutes**

**Use this method ONLY for non-production environments (dev, test, staging).**

**DISCLAIMER:** If you proceed with an in-place upgrade and lose RabbitMQ objects (queues, messages, bindings, etc.), this is entirely at your own risk. We are not responsible for any data loss resulting from this approach.

### Step 1: Update Terraform Variables

Update your `.tfvars` file with the following changes:

#### Terraform Variables Reference

| Variable | Single Instance | Cluster Mode | Change Required | Why |
|----------|-----------------|--------------|-----------------|-----|
| `broker_deployment_mode` | `SINGLE_INSTANCE` | `CLUSTER_MULTI_AZ` | **YES** | Enables 3-node HA cluster with automatic failover |
| `host_instance_type` | `mq.m7g.medium` or larger | Same list — any `mq.m7g.*` (`mq.m5.*` only on 3.13) | **No** | The deployment mode does not constrain the type. RabbitMQ 4.x runs only on `mq.m7g.*` in **both** modes; `mq.m5.*` is accepted only for a broker pinned to 3.13, and `mq.t3.micro` / `mq.t2.*` are not offered for RabbitMQ. Size up for a production cluster because you want the capacity, not because AWS requires it. |
| `engine_type` | `RabbitMQ` or `ActiveMQ` | `RabbitMQ` only | **YES** if using ActiveMQ | ActiveMQ does not support `CLUSTER_MULTI_AZ` mode |
| `engine_version` | Any supported | Same as single instance | **No** for a broker that is not recreated; **recreate on 4.3** otherwise | The topology change itself does not require an engine change: for an existing broker that is not being recreated, keep the env's pinned value and upgrade the engine separately, following "Upgrading an existing broker from RabbitMQ 3.13 to 4.3". Because this procedure and the side-by-side one destroy and recreate the broker, create it on `"4.3"` with an `mq.m7g.*` type once the application passes the "Before 4.2" and "Application checks before 4.3" lists. 3.13 is only possible until 2027-02-08: AWS no longer creates 3.13 or `mq.m5` RabbitMQ brokers after that date. If the env is on 4.x, `host_instance_type` must be an `mq.m7g.*` type. |
| `name` | e.g., `midaz-dev-rabbitmq` | e.g., `midaz-dev-rabbitmq` | No | Suffix `-single` or `-cluster` auto-added by Terraform |
| `vpc_name` | VPC with 1+ private subnet | VPC with 2-3 private subnets in different AZs | **YES** if VPC lacks multi-AZ subnets | Cluster requires subnets in different AZs for HA |
| `environment` | Any | Any | No | Tag only, no functional impact |
| `mq_admin_user` | Any | Any | No | Same username works, but new password generated |
| `publicly_accessible` | `true` or `false` | `true` or `false` | No | Same behavior in both modes |
| `auto_minor_version_upgrade` | `true` | `true` | No | Required `true` by AWS for RabbitMQ 3.13 and later; it applies patch versions in the maintenance window |

#### EBS Storage Differences (AWS defaults; not configurable through Terraform)

| Instance Type | Single Instance Disk | Cluster Mode Disk (per node) |
|---------------|---------------------|------------------------------|
| `mq.m7g.medium` | 200 GB | 5 GB |
| `mq.m5.large` | 200 GB | 200 GB |
| `mq.m5.xlarge` | 200 GB | 200 GB |
| `mq.m7g.large` | 200 GB | 15 GB |
| `mq.m7g.xlarge` | 200 GB | 25 GB |

**Note:** In cluster mode, replicated (quorum) queues keep a copy on every
node; a classic queue lives on one node; either way the per-node disk is the
limit (15 GB by default on `mq.m7g.large` cluster nodes). AWS manages EBS
volumes automatically - you cannot configure disk size via Terraform (AWS
allows it for 4.x cluster brokers, but the `aws_mq_broker` resource has no
argument for it yet).

**Note:** The `mq.m5.*`, `mq.m7g.large` and `mq.m7g.xlarge` rows were measured on live brokers; the `mq.m7g.medium` row is the AWS documented default, not measured here. The table previously listed `mq.t3.micro` at 20 GB / "not supported"; that row (20 GB single, no cluster support) was accurate while AWS offered the type for RabbitMQ. It is now closed to new RabbitMQ brokers and existing ones reached end of support on 2026-10-01, so the row was dropped.

#### Example .tfvars Changes

```hcl
# Before (Single Instance)
broker_deployment_mode = "SINGLE_INSTANCE"
engine_version         = "3.13"          # the env's pinned value
host_instance_type     = "mq.m7g.medium"

# After (Cluster Mode)
# Create the new broker on "4.3" with an mq.m7g.* type once the application
# passes the "Before 4.2" and "Application checks before 4.3" lists. This
# procedure destroys and recreates the broker anyway, and AWS stops creating
# 3.13 (and mq.m5) RabbitMQ brokers on 2027-02-08, so a 3.13 apply after that
# date would destroy the old broker and then fail CreateBroker.
broker_deployment_mode = "CLUSTER_MULTI_AZ"
engine_version         = "4.3"           # this procedure recreates the broker, so create
                                         # it on 4.3 (3.13 only until 2027-02-08)
host_instance_type     = "mq.m7g.large"  # OPTIONAL: sizing choice, not a requirement.
                                         # mq.m7g.medium can also run a cluster, but it
                                         # gets 5 GB of disk per node and AWS rates it for
                                         # evaluation.
```

#### Key Constraints for Cluster Mode

1. **broker_deployment_mode**: Must be `CLUSTER_MULTI_AZ`
2. **host_instance_type**: Must be an `mq.m7g.*` type for RabbitMQ 4.x (`mq.m5.*` only for 3.13) — the same requirement as SINGLE_INSTANCE, since the topology does not narrow the list. `mq.t3.micro` / `mq.t2.*` are not offered for RabbitMQ in any mode. Sizing up for the cluster is a capacity decision, not an AWS constraint
3. **engine_type**: Must be `RabbitMQ` (ActiveMQ does not support cluster mode)
4. **VPC**: Must have 2-3 private subnets in DIFFERENT availability zones

### Step 2: Review Terraform Plan

```bash
cd examples/aws/products/midaz/rabbitmq
terraform plan -var-file=envs/dev.tfvars

# EXPECTED OUTPUT:
# aws_mq_broker.main will be destroyed
# aws_mq_broker.main will be created
# aws_secretsmanager_secret.mq_password will be destroyed
# aws_secretsmanager_secret.mq_password will be created
# aws_mq_configuration.main must be replaced   (created instead if the old broker ran 3.13; absent if resource_limits is {})
```

**Verify the plan shows resource replacement, not just update.**

When the old broker is already on 4.x, the configuration is replaced too
(on 3.13 it had none, so the plan creates one): its name is built from the broker name, which
carries `-single` / `-cluster`, so the new topology gets a new name
(`midaz-dev-rabbitmq-single-4.3` becomes `midaz-dev-rabbitmq-cluster-4.3`).
`create_before_destroy` creates the new configuration first and attaches it to the
new broker. The old configuration stays in AWS (`skip_destroy`): Terraform drops
it from state and never deletes it. Delete it by hand once no broker uses it.

### Step 3: Apply Terraform

```bash
terraform apply -var-file=envs/dev.tfvars
```

**Expected duration breakdown (based on real-world testing):**

| Phase | Duration |
|-------|----------|
| Destroy single-instance broker | ~10 seconds |
| Security group cleanup | ~1 minute |
| Create cluster broker | **~10 minutes** |
| **Total upgrade time** | **~11-12 minutes** |

**Note:** During this time, your application will have NO message broker connectivity. Plan for approximately **10-15 minutes of downtime**.

**IMPORTANT: The broker endpoint URL will change!** The broker ID is part of the endpoint URL, so when the broker is recreated, you get a completely new endpoint:

```
# Example endpoint change:
Before: amqps://b-xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx.mq.us-east-2.on.aws:5671
After:  amqps://b-yyyyyyyy-yyyy-yyyy-yyyy-yyyyyyyyyyyy.mq.us-east-2.on.aws:5671
```

You **must** update your application configuration with the new endpoint after the upgrade completes.

### Step 4: Retrieve New Credentials and Endpoint

```bash
# Get new broker endpoint
terraform output amqp_endpoint   # full amqps://host:5671 URI

# Retrieve password securely to a temporary file (not stdout/shell history)
umask 077
aws secretsmanager get-secret-value \
  --secret-id "midaz-dev-rabbitmq/password" \
  --query SecretString --output text --no-cli-pager > /tmp/mq_password.txt
chmod 600 /tmp/mq_password.txt

# Clean up after use
# rm -f /tmp/mq_password.txt && history -c
```

### Step 5: Setup Queues on New Broker

Recreate your queues on the new cluster:

```bash
# Using RabbitMQ Management API (credentials from temp file)
curl -u "rabbitmqadmin:$(cat /tmp/mq_password.txt)" -X PUT \
  <new-broker-console-url>/api/queues/%2F/your-queue-name \
  -H "content-type: application/json" \
  -d '{"durable": true}'
```

### Step 6: Update Application Configuration

Update your application's Helm values with the new cluster endpoint (broker host), then redeploy.

Your application must support **automatic reconnection** for cluster mode. During maintenance or failover, connections will be severed and need to be re-established.

### Step 7: Re-enable Traffic

```bash
# Scale application back up
kubectl scale deployment midaz-app --replicas=3

# Or re-enable load balancer/ingress
```

### Step 8: Verify Operation

```bash
# Check application logs for successful connections
kubectl logs -l app=midaz-app | grep -i rabbitmq

# Verify messages are being processed
curl -u "rabbitmqadmin:$(cat /tmp/mq_password.txt)" \
  <new-broker-console-url>/api/queues | jq '.[] | {name, messages}'
```

---

## Rollback Considerations

### If Upgrade Fails

1. **Do NOT revert Terraform immediately** - this will destroy the new cluster
2. Debug the issue first
3. If you must rollback:
   ```bash
   # Revert tfvars to single-instance
   broker_deployment_mode = "SINGLE_INSTANCE"
   host_instance_type     = "mq.m7g.medium"
   
   # Apply - WARNING: This destroys the cluster and creates a new single-instance
   terraform apply -var-file=envs/dev.tfvars
   ```

### If Application Fails to Connect

1. Verify security group allows traffic from application
2. Check the new endpoint URL is correct
3. Verify credentials are updated in application config
4. Check RabbitMQ logs in CloudWatch

---

## Testing Recommendations

### Before Production Upgrade

1. **Test in staging environment first**
   - Create a staging cluster with same configuration
   - Verify application connects successfully
   - Run load tests to verify performance

2. **Verify subnet configuration**
   ```bash
   # List private subnets and their AZs
   aws ec2 describe-subnets \
     --filters "Name=tag:Type,Values=private" \
     --query 'Subnets[*].[SubnetId,AvailabilityZone]' \
     --output table
   ```

3. **Test failover behavior**
   - Connect to cluster
   - Simulate node failure
   - Verify automatic failover works

### Acceptance Criteria

- [ ] Application connects to new cluster endpoint
- [ ] Messages are produced and consumed successfully
- [ ] No message loss detected
- [ ] Monitoring/alerting is reconfigured for new broker
- [ ] Terraform state shows healthy cluster resources

---

## Quick Reference

| Aspect | SINGLE_INSTANCE | CLUSTER_MULTI_AZ |
|--------|-----------------|------------------|
| Subnets Required | 1 | 2-3 (different AZs) |
| Instance Types | `mq.m7g.*` (`mq.m7g.medium` smallest); `mq.m5.*` only on 3.13 | Identical — topology does not narrow the list |
| Engine Types | ActiveMQ, RabbitMQ | RabbitMQ ONLY |
| High Availability | No | Yes |
| Automatic Failover | No | Yes |
| Typical Cost | $ | $$$ |

---

## Support

If you encounter issues during migration:

1. Check AWS CloudWatch logs for the broker
2. Review Terraform state: `terraform state show aws_mq_broker.main`
3. Contact infrastructure team with:
   - Terraform plan output
   - Application error logs
   - Broker CloudWatch logs
