# infra-base/eks

Shared EKS cluster for one environment. This is base infrastructure, so it runs with
`product = "lerian"` and every name it creates derives from the naming module:

```
cluster name        lerian-{env}-eks
admin IAM role      lerian-{env}-eks-admin-role
developer IAM role  lerian-{env}-eks-developer-role
node group          lerian-{env}-eks-{node group key}
node IAM role       lerian-{env}-eks-{node group key}
KMS alias           alias/eks/lerian-{env}-eks
control plane logs  /aws/eks/lerian-{env}-eks/cluster
IRSA roles          lerian-{env}-eks-{ebs-csi,cluster-autoscaler,aws-load-balancer-controller,external-dns,cert-manager}
```

Because the environment is part of every one of those names, `dev`, `stg` and `prd`
can coexist inside a single AWS account.

## What it provisions

| Area | Detail |
|---|---|
| Control plane | `terraform-aws-modules/eks/aws 21.30.2`, `authentication_mode = "API"` (access entries, no `aws-auth` ConfigMap) |
| Endpoint | private always on; public optional and always CIDR-restricted (`allowed_api_access_cidrs`) |
| Access | EKS access entries for the admin role (`AmazonEKSClusterAdminPolicy`) and developer role (`AmazonEKSViewPolicy`), plus the Terraform caller when `enable_cluster_creator_admin_permissions = true` |
| Secret encryption | customer managed KMS key (`terraform-aws-modules/kms/aws 1.5.0`) for etcd envelope encryption of Kubernetes secrets, key rotation on. `create_kms_key = false` on the EKS module so it does not create a second key or fight over the alias |
| Control plane logs | all five types (`api`, `audit`, `authenticator`, `controllerManager`, `scheduler`), retention configurable |
| Addons | `coredns`, `kube-proxy`, `vpc-cni`, `metrics-server`, `aws-ebs-csi-driver` (bound to its IRSA role) |
| Compute | configurable map of EKS managed node groups; IMDSv2 required, gp3 encrypted root volumes |
| Node networking | node SG rules for node-to-node, ALB health checks into the NodePort range, egress to the VPC and 443 out |
| IRSA | `ebs-csi` always; `cluster-autoscaler`, `aws-load-balancer-controller`, `external-dns` and `cert-manager` behind flags |

Nothing in this stack creates a VPC, subnets or NAT — those belong to
`infra-base/vpc`. It creates no DNS zone and no DNS record either: the ExternalDNS
and cert-manager IRSA roles below are IAM permissions over a **public** hosted zone
the client already owns, for ingress hostnames and ACME DNS-01 challenges. No stack
in this repository manages a hosted zone.

## Dependency on infra-base/vpc — the names must match

This stack does **not** create its network. It resolves it:

- VPC by `tag:Name` = `lerian-{env}-vpc` (override with `vpc_name`)
- subnets by `tags = { Type = "private" }` inside that VPC (override with `subnet_tag_type`)

The coupling that actually bites is the other direction. `infra-base/vpc` tags its
subnets with `kubernetes.io/cluster/lerian-{env}-eks`, and that string is derived
independently there from the same `{product}-{environment}-{component}` rule. EKS and
the AWS Load Balancer Controller use those tags to discover subnets, so:

> If you change `product` (or the component suffix) in one stack, you must change it
> in the other. A mismatch does not fail `terraform apply` — it fails later, quietly,
> as ingresses that never get an ALB and subnets EKS refuses to use.

Apply order: `vpc` → `eks`.

## Usage

```bash
cd examples/aws/infra-base/eks

# dev
terraform init \
  -backend-config=../../backend/dev.hcl \
  -backend-config="key=aws/infra-base/eks/terraform.tfstate"

cp envs/dev.tfvars-example envs/dev.tfvars   # then edit allowed_api_access_cidrs
terraform plan  -var-file=envs/dev.tfvars
terraform apply -var-file=envs/dev.tfvars
```

Switching environments in the same working directory needs `-reconfigure`, since the
backend key changes:

```bash
terraform init -reconfigure \
  -backend-config=../../backend/stg.hcl \
  -backend-config="key=aws/infra-base/eks/terraform.tfstate"
```

`backend.tf` holds an empty `backend "s3" {}` on purpose: bucket, region and lock
table come from `examples/aws/backend/{env}.hcl`, written by `examples/aws/bootstrap`.
The bucket is already per environment, so the state key does not repeat the env.

Then point kubectl at the cluster with the ready-made command:

```bash
$(terraform output -raw update_kubeconfig)
# aws eks update-kubeconfig --name lerian-dev-eks --region us-east-1
```

With `cluster_endpoint_public_access = false` (the prd default) that command only
works from inside the VPC — bastion, VPN or a self-hosted CI runner in a private
subnet.

### `allowed_api_access_cidrs` — why the examples ship a broken placeholder

The dev and stg `tfvars-example` files set `allowed_api_access_cidrs` to
`"<PUT-YOUR-EGRESS-IP-HERE>/32"`, which is deliberately not a valid CIDR. Fill it in
with your real public egress address before planning:

```bash
curl -s https://checkip.amazonaws.com     # -> 203.0.113.10   (exemplo; use o SEU)
# allowed_api_access_cidrs = ["<seu-ip>/32"]
```

The placeholder is broken on purpose because the two obvious alternatives are both
worse:

- **A realistic-looking example address.** The files used to ship the RFC 5737
  documentation ranges (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`). Those
  are the correct blocks to write in prose, and AWS refuses them in
  `publicAccessCidrs` — copying the file unedited fails about a minute into the
  apply with `InvalidParameterException: The following CIDRs are not allowed in
  publicAccessCidrs`, after the KMS key, both IAM roles and the log group already
  exist. The EKS docs only say the list "cannot include reserved addresses" and never
  enumerate them, so the error reads as a bug in the stack rather than an unedited
  placeholder.
- **An empty list.** With `cluster_endpoint_public_access = true`, AWS treats an empty
  `publicAccessCidrs` as `0.0.0.0/0`. The apply *succeeds* and the Kubernetes API ends
  up open to the internet. `check "api_endpoint_exposure"` flags it, but a `check` is a
  warning — it does not stop the apply. An empty list is only correct in prd, where the
  public endpoint is off and the list has nothing to filter.

An invalid CIDR is the only placeholder that fails loudly, at plan time, before
anything is created. `terraform_data.api_access_cidr_guard` in `main.tf` turns it into
an error that names the fix, alongside two related guards:

| Rejected at plan time | Why |
|---|---|
| Malformed entries and IPv6 blocks | not a valid IPv4 CIDR; EKS also refuses IPv6 blocks on an IPv4 cluster |
| RFC 5737 documentation ranges, plus loopback, link-local, multicast, benchmarking, `240.0.0.0/4` and the other IANA special-purpose blocks | AWS refuses them in `publicAccessCidrs` — no apply can succeed |
| RFC 1918 private ranges and RFC 6598 CGNAT | this list only filters traffic reaching the **public** endpoint, where the source address is always public, so these match nobody while looking like they allowlist the office. In-VPC access is what `cluster_endpoint_private_access` is for |

`0.0.0.0/0` is deliberately *not* a plan error: AWS accepts it, so it is a judgement
about exposure rather than an impossible apply, and bootstrapping from a dynamic
address is a real reason to open it for one apply. It raises the
`check "api_endpoint_exposure"` warning instead — the same warning the empty-list case
raises, since the exposure is identical.

## Environment sizing

| | dev | stg | prd |
|---|---|---|---|
| Node groups | 1 (`default`) | 1 (`general`) | 2 (`general` + tainted `heavy`) |
| Instances | `t3.medium` x86, 2 nodes | `c7g.large` ARM, 3 nodes | `c7g.xlarge` + `c7g.2xlarge` ARM |
| Root disk | 20 GB | 50 GB | 100 / 150 GB |
| API endpoint | public, IP allowlisted | public, IP allowlisted | private only |
| Log retention | 7 days | 30 days | 90 days |
| Autoscaler / LB controller | off | on | on |
| ExternalDNS / cert-manager | off | off | on |

Node group sizing guidance by TPS lives in the `node_groups` variable description.
ARM (`c7g.*` with an `AL2_ARM_64` / `AL2023_ARM_64_STANDARD` ami_type) gives 21-37%
better price/performance; burstable `t3.*`/`t4g.*` are for non-production only.

`disk_size = null` keeps the AMI default root volume. Any other value produces a
gp3, encrypted `/dev/xvda` root volume — which assumes an Amazon Linux root device
layout. Bottlerocket splits os/data volumes and needs its own launch template, which
this stack does not model.

## Desired-capacity ownership

Each `node_groups` entry accepts `desired_capacity_owner`:

| Value | Desired capacity after creation | Resource path |
|---|---|---|
| `external` (default, including existing configurations) | Terraform does not reconcile `desired_size`; an operator or controller owns it | Existing upstream EKS module |
| `terraform` (explicit opt-in) | Terraform reconciles `min_size`, `max_size` and `desired_size` together | Root-owned static node group |

`create_autoscaler_role` provisions an IAM role and discovery tags for external
node groups. It neither installs a controller nor proves that no controller is
running when false. Check Cluster Autoscaler, Karpenter, scheduled scaling and
other automation before selecting Terraform ownership. Never let two controllers
own the same desired capacity. Static groups do not receive the role flag's
Cluster Autoscaler discovery tags; explicit discovery tags through `tags` or
`extra_tags` are rejected for static groups.

For a **new** static group:

```hcl
node_groups = {
  default = {
    desired_capacity_owner = "terraform"
    instance_types         = ["t3.medium"]
    ami_type               = "AL2023_x86_64_STANDARD"
    min_size               = 3
    max_size               = 3
    desired_size           = 3
  }
}
```

This snippet alone is only safe for a cluster created with it. **Adding the first
static group to an existing external-only cluster also moves the three shared
add-ons** (CoreDNS, metrics-server and EBS CSI), even when the group itself is a
brand-new key with nothing to adopt. Without the three shared `moved` blocks from
[the adoption steps](#adopt-an-existing-group-without-replacing-nodes), the plan
deletes and recreates those add-ons. The re-create can then fail, because of
`preserve = true` and `resolve_conflicts_on_create = "NONE"`, and leave them
unmanaged. Add the shared moves in the same change. The saved plan must show the
add-ons as moved and unchanged, and only the new group's resources as created.

After adoption, edit all three sizing values to the intended bounds and desired
capacity, review the saved Terraform plan and apply that reviewed plan. Increasing
minimum and desired together produces one EKS scaling-config update, avoiding
`Minimum capacity 3 can't be greater than desired size 2`. A desired-only change
also produces an in-place update, and later plans reconcile desired-capacity drift.
Scale-down can evict workloads; review disruption budgets and capacity first.
EKS update acceptance does not mean all nodes are Ready.

Static groups currently support the shared node security group only
(`create_security_group = false`, the default). An existing group with a private
security group cannot opt in by deleting that setting. It needs a separately
reviewed adoption design. Storage settings/defaults are unchanged by ownership.
The static path retains the root's published AMI bootstrap renderer and latest
AMI release selection; review any unrelated AMI or launch-template update
separately from capacity.

### Adopt an existing group without replacing nodes

**Changing only the ownership selector is unsafe.** Terraform otherwise sees the
old upstream resources disappear and new root resources appear. No automatic
migration is embedded in this root because configuration keys and deployed
versions differ between stacks. Static node groups, their roles and launch
templates use `prevent_destroy`; this is a further guard, not a substitute for
reviewing the old upstream addresses.

When the first static group is introduced, three **shared cluster add-ons** also
move from the upstream module to root resources: CoreDNS, metrics-server and EBS
CSI. This lets networking add-ons finish before static compute, and pod-dependent
add-ons wait for both static and external-owned compute. Otherwise a fresh cluster
at `-parallelism=1` could wait for add-on pods before nodes were allowed to start.
External-only stacks keep their existing add-on addresses. The first static-group
adoption therefore needs **ten moves**, including these three once-per-cluster
moves; subsequent static-group adoptions need seven group moves each. This
expanded migration scope requires its own reviewed plan and separate permission
before any live operation.

1. Select the correct account, region, workspace and backend. Obtain a protected
   state backup and inspect the exact installed upstream module/provider versions
   and resource addresses. The mock adoption fixture exercises EKS module 21.30.2;
   it is not proof that every older deployed module has the same attributes.
2. Confirm that no external controller targets this group. Keep all current
   sizing, AMI, labels, taints, role, subnets and storage settings unchanged for
   adoption. Resolve existing drift before combining it with an ownership move.
3. Prepare explicit `moved` blocks for **each** configured key. The complete
   `default` example in [the test fixture](tests/fixtures/adoption/migration.tf)
   uses production root addresses and can be adapted into a reviewed root `.tf`
   file. It moves these seven objects:

   | Existing address under `module.eks.module.eks_managed_node_group["default"]` | New root address |
   |---|---|
   | `aws_eks_node_group.this[0]` | `aws_eks_node_group.static["default"]` |
   | `aws_launch_template.this[0]` | `aws_launch_template.static_node["default"]` |
   | `aws_iam_role.this[0]` | `aws_iam_role.static_node["default"]` |
   | `aws_iam_role_policy_attachment.this["AmazonEKSWorkerNodePolicy"]` | `aws_iam_role_policy_attachment.static_node["default/AmazonEKSWorkerNodePolicy"]` |
   | `aws_iam_role_policy_attachment.this["AmazonEC2ContainerRegistryReadOnly"]` | `aws_iam_role_policy_attachment.static_node["default/AmazonEC2ContainerRegistryReadOnly"]` |
   | `aws_iam_role_policy_attachment.this["AmazonEKS_CNI_Policy"]` | `aws_iam_role_policy_attachment.static_node["default/AmazonEKS_CNI_Policy"]` |
   | `module.user_data.null_resource.validate_cluster_service_cidr` | `module.static_node_user_data["default"].null_resource.validate_cluster_service_cidr` |

   Also include these shared moves **once per cluster** when adding its first
   static group:

   | Existing root address | New root address |
   |---|---|
   | `module.eks.aws_eks_addon.this["coredns"]` | `aws_eks_addon.static_post_compute["coredns"]` |
   | `module.eks.aws_eks_addon.this["metrics-server"]` | `aws_eks_addon.static_post_compute["metrics-server"]` |
   | `module.eks.aws_eks_addon.this["aws-ebs-csi-driver"]` | `aws_eks_addon.static_post_compute["aws-ebs-csi-driver"]` |

4. In the same reviewed configuration, set that group's
   `desired_capacity_owner = "terraform"`. Generate a refreshed saved plan, but
   do not apply it yet. Require **zero create/delete/replace actions** for the
   adoption and unchanged physical IDs, role ARN, subnet IDs, node-group name,
   launch-template ID/version, AMI release and user data. Preserve add-on IDs,
   versions, service-account roles, timeouts and conflict-resolution settings.
   The mock fixture requires every managed resource, including all three moved
   add-ons, to be `no-op`.
5. If the plan proposes node replacement, a new launch-template version, an AMI
   rollout, missing policies, or another unexpected change, stop. Discovery-tag
   removal on a previously tagged group can change launch-template contents;
   the no-op fixture deliberately starts without those tags. Such a stack needs
   its own staged, reviewed transition, not a forced adoption apply.
6. Only after separate approval, apply the reviewed adoption plan through the
   normal deployment process. No real state move/import/apply is performed by
   this implementation or its tests. Keep the moved blocks for other users of
   the same stack. Ownership reversal also requires reviewed reverse address
   moves: first delete the group's forward blocks, then add the reverse ones.
   Changing the selector back alone is not a rollback. Returning the last static
   group to external ownership also requires reversing the three shared add-on
   moves the same way.

### Retire a Terraform-owned group

A static group's node group, IAM role and launch template use `prevent_destroy`,
and no variable lifts it. Removing the key from `node_groups` therefore makes the
plan fail, on purpose: these resources run the workloads. To remove a static
group:

1. Return it to external ownership first: set
   `desired_capacity_owner = "external"`, **delete the group's forward `moved`
   blocks** and add the reverse ones for its seven objects. Kept forward blocks
   make Terraform reject the plan with "Moved object still exists" once the
   group is declared under `module.eks` again. If it is the cluster's last
   static group, do the same for the three shared add-on moves. Review a plan
   that shows only moves.
2. Once the group is external again, which has no `prevent_destroy`, remove its
   key from `node_groups` in a separate change. Review the plan, which destroys
   exactly that group's resources, and drain workloads before applying it.

Do not edit the `lifecycle` blocks or use `terraform state rm` to get around
this.

If a resource is genuinely absent from state, explicit import/adoption may be
needed after identity verification. Do not import a remote node group into both
old and new addresses, delete a live node group to make the plan pass, or use
`-replace` as a migration shortcut.

### CLI contract and offline tests

`node_group_capacity_owners` is a map from configuration key to owner, for example
`{ default = "terraform", batch = "external" }`. It is independent of role flags.
`node_group_names` keeps the provider's `cluster:nodegroup` identifiers, ordered
by configuration key, and `node_group_iam_role_arns` includes both ownership paths.
Direct CLI EKS scaling must refuse Terraform-owned groups and direct operators to
reviewed Terraform plan/apply. It must not silently change ownership or state
addresses. Legacy roots without this selector/output retain external ownership;
configuration/output disagreement must fail closed.

Normal init/validate keeps the published Terraform 1.9.0 floor. The opt-in
stateful suite lives in `capacity-tests/`, outside Terraform's automatically loaded
`tests/` directory, because its `state_key` syntax requires Terraform >= 1.11.
Plain init on 1.9/1.10 must not parse that syntax. The capacity inspector explicitly
initializes and runs this suite with `-test-directory=capacity-tests`. On
Terraform 1.9.0, CI checks only this EKS root and its two fixtures, through
`scripts/test-eks-cold-init.py`. Every other root is validated on >= 1.11,
because some already need it (`gcp/cloud-sql` uses write-only attributes).
From the repository root:

```sh
terraform -chdir=examples/aws/infra-base/eks init -backend=false
terraform -chdir=examples/aws/infra-base/eks validate
terraform -chdir=examples/aws/infra-base/eks test # Default tag suite only
# Terraform >=1.11: inspector performs opt-in init/test in capacity-tests/.
python3 -I scripts/test-eks-capacity.py
# Equivalent direct invocation after opt-in init:
# terraform -chdir=examples/aws/infra-base/eks init -backend=false -test-directory=capacity-tests
# terraform -chdir=examples/aws/infra-base/eks test -test-directory=capacity-tests
terraform -chdir=examples/aws/infra-base/eks/tests/fixtures/adoption init -backend=false
python3 -I scripts/test-eks-capacity-graph.py
python3 -I scripts/test-eks-cold-init.py
# Reproduce CI's versions.tf discovery across every Terraform root:
python3 -I scripts/test-eks-cold-init.py --all
```

The capacity check runs at `-parallelism=1` and inspects actual plan actions and
before/after state for desired 2-to-3, simultaneous minimum/desired updates,
external-owner no-op, static drift reconciliation, and all ten adoption moves
with preserved IDs and no managed-resource changes. It also creates a fresh
all-static mock cluster. The graph check verifies networking precedes static
compute and pod-dependent add-ons wait for both compute paths, with no reverse
dependencies. The adoption fixtures symlink production `.tf` files and omit real
provider/backend configuration. The tracked `tests/_modules` directory symlink
preserves the production naming-module relative path inside both fixtures; no
local `*_override.tf` files are required.

The cold-init check copies Git-visible source files into a temporary checkout,
preserves symlinks, and uses a fresh `TF_DATA_DIR` for each root. Ignored files,
including `*_override.tf`, and existing module manifests cannot hide a broken
checkout. It initializes with `-backend=false` and validates the EKS root plus
both fixtures as standalone roots, because CI discovers their `versions.tf`
symlinks too. `--all` applies the same check to every root CI discovers. Use
`--terraform /path/to/terraform-1.9.0` (or a 1.10 binary) to check compatibility
with the published floor independently of the modern test runner. These checks
download modules/providers but need no cloud credentials or backend and never
plan, apply or migrate real state.

## What still has to be installed after apply

This stack creates **IAM roles, not controllers**. Nothing below can be installed
through the EKS `addons` block; each one is a Helm chart, installed manually, by
GitOps, or by whatever pipeline the client uses. Wire the matching role ARN onto the
controller's service account (`eks.amazonaws.com/role-arn` annotation).

| Component | Needed when | Role ARN output | Service account |
|---|---|---|---|
| [Cluster Autoscaler](https://artifacthub.io/packages/helm/cluster-autoscaler/cluster-autoscaler) | node count should follow demand | `cluster_autoscaler_role_arn` | `kube-system:cluster-autoscaler` |
| [AWS Load Balancer Controller](https://artifacthub.io/packages/helm/aws/aws-load-balancer-controller) | exposing APIs through an internal ALB (or a public one, not recommended) | `load_balancer_controller_role_arn` | `kube-system:aws-load-balancer-controller` |
| [NGINX Ingress Controller](https://artifacthub.io/packages/helm/ingress-nginx/ingress-nginx) | client standardises on NGINX ingress | none required | — |
| [ExternalDNS](https://artifacthub.io/packages/helm/external-dns/external-dns) | Services/Ingresses should publish their hostnames into a Route53 hosted zone the client owns | `external_dns_role_arn` | `kube-system:external-dns` |
| [cert-manager](https://artifacthub.io/packages/helm/cert-manager/cert-manager) | TLS certificates via Route53 DNS-01 | `cert_manager_role_arn` | `cert-manager:cert-manager` |

### The default StorageClass

Unlike the controllers above, the **EBS CSI driver is already installed** by this
stack, as the `aws-ebs-csi-driver` addon, with its IRSA role wired on
(`ebs_csi_role_arn`). What the cluster still cannot do is honour a
PersistentVolumeClaim that names no class: from EKS 1.30 on, `gp2` ships
without the `storageclass.kubernetes.io/is-default-class` annotation, and this
stack adds nothing to replace it. A chart with a PVC therefore stays `Pending`
until a default class exists, and the reason is easy to miss — the driver is
there, the role is there, and the claim simply never binds.

That is about the version a cluster was **created** at, not the one it runs
now: a cluster created earlier and upgraded in place keeps the `gp2` default it
was born with, and `cluster_version` takes any version string with no floor
enforced here. Check `kubectl get sc` first and clear the annotation off every
default already there, `gp2` or otherwise: with more than one default, a
classless PVC gets the most recently created, so which one it lands on comes
down to creation order.

The addon can create a default class itself — `configuration_values =
jsonencode({ defaultStorageClass = { enabled = true } })` on
`aws-ebs-csi-driver` gives `ebs-csi-default-sc` (gp3, `WaitForFirstConsumer`,
expandable). This stack leaves it off on purpose: that class sets no
`encrypted` parameter, so its volumes are only encrypted if the account has EBS
encryption by default on, and its `reclaimPolicy` is fixed at `Delete`. The
class below states both, and belongs with the controllers, under whatever
applies them:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: gp3
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: ebs.csi.aws.com
parameters:
  type: gp3
  encrypted: "true"
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

`reclaimPolicy: Delete` discards the volume together with the claim, which is
what an evaluation environment wants and what production does not: for prd use
`Retain`, so deleting a release does not take the data with it. The price is
that a released volume stays in the account, billed, until someone deletes it
— `Retain` makes cleanup a manual step.

Notes:

- The Cluster Autoscaler also needs the ASG auto-discovery tags. This stack adds
  `k8s.io/cluster-autoscaler/enabled` and `k8s.io/cluster-autoscaler/lerian-{env}-eks`
  to external-owned node groups when `create_autoscaler_role = true`.
  Terraform-owned static groups are excluded; verify the underlying ASG tags
  when configuring controller auto-discovery.
- The AWS Load Balancer Controller discovers subnets from the tags set by
  `infra-base/vpc` (`kubernetes.io/role/elb` on public, `kubernetes.io/role/internal-elb`
  on private) — see the name-matching warning above.
- Narrow `external_dns_hosted_zone_arns` and `cert_manager_hosted_zone_arns` from the
  default `hostedzone/*` to the id of the hosted zone the cluster actually has to
  write into, before prd. No stack in this repository creates that zone — it is the
  client's public zone for ingress hostnames and DNS-01 challenges.
- Products deploying with Amazon MQ must set `RABBITMQ_URI: "amqps"` in their Helm
  values for any component using cloud AMQP.

## Outputs consumed by other stacks

| Output | Consumer |
|---|---|
| `oidc_provider_arn` | `_modules/s3-bucket` and any product stack minting IRSA roles against this cluster |
| `oidc_provider_url` / `oidc_provider` | IAM trust policies written by hand (`<issuer>:sub` condition keys) |
| `cluster_name` | Helm/GitOps values, `kubernetes.io/cluster/<name>` tags, autoscaler discovery |
| `cluster_endpoint`, `cluster_certificate_authority_data` | kubeconfig generation, CI runners, ArgoCD cluster registration |
| `cluster_primary_security_group_id`, `node_security_group_id` | datastore modules, as the source security group for RDS/DocumentDB/Valkey/AmazonMQ ingress |
| `kms_key_arn` | audit evidence that secrets are envelope-encrypted with a CMK |
| `admin_role_arn`, `developer_role_arn` | the roles humans assume before `kubectl` |
| `update_kubeconfig` | copy-paste onboarding command |

## Migration notes (from the pre-v2 `examples/aws/eks` stack, removed in v2)

Same modules, same versions, same node SG rules and addons. What changed:

1. `var.name` (default `midaz-eks`) is gone. `product` + `environment` feed the naming
   module instead; `environment` has no default and is validated against dev/stg/prd.
2. IAM role names, the KMS alias, node group names and node IAM role names all come
   from `module.naming.name`. Previously `midaz-eks-admin-role` and
   `midaz-eks-default-nodepool` were environment-less with `use_name_prefix = false`,
   so a second environment in the same account collided on apply.
3. The KMS alias dropped its duplicated environment (`eks/midaz-eks-dev` →
   `eks/lerian-dev-eks`), and `create_kms_key = false` was added to the EKS module so
   it stops creating a second, unused key aliased off the cluster name.
4. `vpc_name` is now derived (`lerian-{env}-vpc`) instead of being a required literal.
5. The single hardcoded `default` node group became the `node_groups` map. The
   per-node-group `instance_types` allowlist was relaxed — it rejected `t3.medium`,
   which dev needs — and the TPS guidance moved into the variable description.
6. `additional_tags` became `extra_tags`, passed through the naming module so every
   resource carries `Product`, `Environment`, `ManagedBy` and `Repository`.
7. Added: `external-dns` and `cert-manager` IRSA flags, `oidc_provider_arn` /
   `oidc_provider_url` outputs, `update_kubeconfig` output, configurable control plane
   log retention, and a `check` block that fails the plan when the public endpoint is
   enabled with an empty CIDR allowlist.

## Upgrading the IRSA roles to `terraform-aws-modules/iam` v6

The five IRSA roles moved from `iam-role-for-service-accounts-eks ~> 5.33` to
`iam-role-for-service-accounts ~> 6.11`. That clears the deprecated
`data.aws_region.current.name` warning `terraform validate` used to print under AWS
provider 6.x. The first plan on an existing cluster should show this and nothing
else for IAM:

- **The five roles are not touched.** They keep the address `aws_iam_role.this[0]`
  and their exact names (`use_name_prefix = false`), so the ARNs on the service
  account annotations stay valid.
- **The four managed policies are recreated** (EBS CSI, Cluster Autoscaler, AWS Load
  Balancer Controller, ExternalDNS). v6 builds one policy per role under a new
  address, and it is now named `lerian-{env}-eks-{role}` instead of
  `AmazonEKS_*_Policy-<random>`. For each role the plan creates the new policy and
  its attachment and destroys the old pair. In a single apply Terraform destroys
  the old pairs in parallel with creating the new ones, so a controller can lose
  its grant mid-apply, and if a create fails (a name already taken, a transient
  IAM error) nothing rolls back. Apply it in two steps instead, so the new grants
  are attached while the old ones are still there:

  ```bash
  # 1. Add the new policies and attachments; the old pairs stay attached.
  #    Terraform refuses a targeted plan that leaves out a pending move, and
  #    v6 moves two things: cert-manager's attachment (the moved block) and
  #    each module's data.aws_partition.current, which gains a count in v6
  #    (current -> current[0]). The partition targets are read-only.
  terraform apply -var-file=envs/<env>.tfvars \
    -target='module.ebs_csi_irsa_role.aws_iam_role_policy_attachment.this[0]' \
    -target='module.ebs_csi_irsa_role.data.aws_partition.current' \
    -target='module.cluster_autoscaler_irsa_role[0].aws_iam_role_policy_attachment.this[0]' \
    -target='module.cluster_autoscaler_irsa_role[0].data.aws_partition.current' \
    -target='module.aws_load_balancer_controller_irsa_role[0].aws_iam_role_policy_attachment.this[0]' \
    -target='module.aws_load_balancer_controller_irsa_role[0].data.aws_partition.current' \
    -target='module.external_dns_irsa_role[0].aws_iam_role_policy_attachment.this[0]' \
    -target='module.external_dns_irsa_role[0].data.aws_partition.current' \
    -target='module.cert_manager_irsa_role[0].aws_iam_role_policy_attachment.this' \
    -target='module.cert_manager_irsa_role[0].aws_iam_role_policy_attachment.additional' \
    -target='module.cert_manager_irsa_role[0].data.aws_partition.current'
  # 2. The full apply then only removes the old pairs.
  terraform apply -var-file=envs/<env>.tfvars
  ```

  Drop every `-target` of a role whose `create_*_role` flag is off in this
  environment (its attachment and partition lines go together, and the three
  cert-manager lines go together). Tested on a real cluster: step 1 adds the
  4 new policies and attachments and records the moves (8 added, 0 destroyed),
  step 2 destroys only the 4 old pairs, and a final plan shows no changes.
- **cert-manager's `dns01` attachment moves** from `this["dns01"]` to
  `additional["dns01"]` through a `moved` block in `iam.tf`. It is a state-only
  rename: no change in AWS.

If the plan shows any `aws_iam_role` being replaced, stop: a role name drifted.
