#!/usr/bin/env python3
"""Check real Terraform resource plans with mocked providers; no AWS calls.

Requires Terraform >= 1.16.3 and init -backend=false in every tested root.
Nested module resources are not visible to root tftest assertions, so inspect
Terraform's verbose JSON plan instead of duplicating the upstream HCL.
"""

import json
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]


def test_plan(relative, by_run=False, test_directory=None):
    command = ["terraform", f"-chdir={ROOT / relative}", "test", "-json", "-verbose"]
    if test_directory:
        command.append(f"-test-directory={test_directory}")
    result = subprocess.run(
        command,
        capture_output=True,
        text=True,
        check=False,
    )
    events = [json.loads(line) for line in result.stdout.splitlines()]
    if result.returncode:
        raise RuntimeError(result.stdout + result.stderr)
    summary = next(
        event["test_summary"] for event in events if event["type"] == "test_summary"
    )
    assert summary["failed"] == 0 and summary["passed"] > 0, summary
    print(f"{relative}: {summary['passed']} test runs passed")
    plans = [event for event in events if event["type"] == "test_plan"]
    assert plans, f"{relative}: no verbose plans returned"
    if by_run:
        return {event["@testrun"]: event["test_plan"] for event in plans}
    return [event["test_plan"] for event in plans]


def check_eks(plan):
    resources = plan["resource_changes"]
    templates = [r for r in resources if r["type"] == "aws_launch_template"]
    groups = [r for r in resources if r["type"] == "aws_eks_node_group"]
    assert len(templates) == len(groups) == 2, (
        "Expected both managed node groups and their launch templates"
    )
    for template in templates:
        batch = '["batch"]' in template["address"]
        group = "batch" if batch else "default"
        expected = {
            "Product": "lerian",
            "Environment": "dev",
            "ManagedBy": "terraform",
            "Repository": "lerian-terraform-foundation",
            "Project": "test-project",
            "CostCenter": "batch-cost-center" if batch else "test-cost-center",
            "Owner": "batch-owner" if batch else "test-owner",
            "Name": f"lerian-dev-eks-{group}",
            "k8s.io/cluster-autoscaler/enabled": "true",
            "k8s.io/cluster-autoscaler/lerian-dev-eks": "owned",
        }
        specs = {
            s["resource_type"]: s["tags"]
            for s in template["change"]["after"]["tag_specifications"]
        }
        for kind in ("instance", "volume", "network-interface"):
            assert specs.get(kind) == expected, (template["address"], kind, specs)
        node = next(
            r for r in groups if r["module_address"] == template["module_address"]
        )
        assert node["change"]["after"]["tags"] == expected
        assert len(node["change"]["after"]["launch_template"]) == 1
    # EKS owns the underlying ASGs. If the root starts managing one, require a
    # deliberate propagation test rather than silently ignoring the new path.
    assert not any(
        r["type"] in ("aws_autoscaling_group", "aws_autoscaling_group_tag")
        for r in resources
    )
    print("EKS: instance, volume and ENI launch tags verified for both node groups")
    check_eks_irsa(resources)


IRSA_ROLES = {
    "ebs_csi_irsa_role": "ebs-csi",
    "cluster_autoscaler_irsa_role": "cluster-autoscaler",
    "aws_load_balancer_controller_irsa_role": "aws-load-balancer-controller",
    "external_dns_irsa_role": "external-dns",
    "cert_manager_irsa_role": "cert-manager",
}


def check_eks_irsa(resources):
    # Service accounts are annotated with these role ARNs. The IAM module (v6)
    # defaults use_name_prefix to true, which would append a random suffix and
    # change every ARN, so the exact names are pinned here.
    def in_module(r, module):
        return r.get("module_address", "").split("[")[0] == f"module.{module}"

    for module, suffix in IRSA_ROLES.items():
        roles = [
            r for r in resources if r["type"] == "aws_iam_role" and in_module(r, module)
        ]
        assert len(roles) == 1, (module, [r["address"] for r in roles])
        after = roles[0]["change"]["after"]
        assert after.get("name") == f"lerian-dev-eks-{suffix}", (module, after.get("name"))
        assert not after.get("name_prefix"), (module, after.get("name_prefix"))

        policies = [
            r for r in resources if r["type"] == "aws_iam_policy" and in_module(r, module)
        ]
        attachments = [
            r for r in resources
            if r["type"] == "aws_iam_role_policy_attachment" and in_module(r, module)
        ]
        # Every role carries exactly one policy. cert-manager's is the root's
        # TXT-only dns01 policy, so its module must not build one of its own.
        assert len(attachments) == 1, (module, [r["address"] for r in attachments])
        if module == "cert_manager_irsa_role":
            assert not policies, [r["address"] for r in policies]
            assert attachments[0]["address"].endswith('additional["dns01"]'), (
                attachments[0]["address"]
            )
        else:
            # Pinned too: with use_name_prefix = false the module would otherwise
            # name it "EBS_CSI" and friends, which collides between two
            # environments sharing an account.
            assert len(policies) == 1, (module, [r["address"] for r in policies])
            name = policies[0]["change"]["after"].get("name")
            assert name == f"lerian-dev-eks-{suffix}", (module, name)
    print("EKS: five IRSA roles keep their exact names; cert-manager has one attachment")


def check_valkey_noeviction(root, plan):
    # Midaz keeps balances in Valkey until they reach Postgres: eviction loses them.
    groups = [
        r for r in plan["resource_changes"]
        if r["type"] == "aws_elasticache_parameter_group"
    ]
    assert len(groups) == 1, (root, [r["address"] for r in groups])
    params = groups[0]["change"]["after"]["parameter"]
    assert {"name": "maxmemory-policy", "value": "noeviction"} in params, (root, params)
    print(f"{root}: parameter group renders maxmemory-policy = noeviction")


def check_gcp_valkey(runs):
    def instance(run):
        instances = [
            r for r in runs[run]["resource_changes"]
            if r["type"] == "google_memorystore_instance"
        ]
        assert len(instances) == 1, (run, [r["address"] for r in instances])
        after = instances[0]["change"]["after"]
        return after.get("engine_configs") or {}, after["persistence_config"][0]

    # Never evict, and write every change to disk before answering.
    configs, persistence = instance("midaz_instance")
    assert configs.get("maxmemory-policy") == "noeviction", configs
    assert persistence.get("mode") == "AOF", persistence
    assert persistence["aof_config"][0].get("append_fsync") == "ALWAYS", persistence
    # Unset, the module sets neither, as before the variable existed.
    configs, persistence = instance("durable_writes_unset")
    assert not configs, configs
    assert persistence.get("mode") == "RDB", persistence
    print("gcp valkey: durable_writes renders noeviction and AOF ALWAYS; unset renders RDB")


def check_product_console_documentdb(runs):
    # engine_version must reach AWS exactly as the caller set it. A pin plans
    # that pin, any patch of the family included. Null must stay unset, never
    # derived from the family: a derived x.y.0 would plan a downgrade on every
    # cluster AWS created or upgraded to a later patch, and DocumentDB refuses.
    # The expect_failures runs plan no cluster and are not listed here.
    expected = {
        "pinned_like_tfvars_example": "5.0.0",
        "later_patch": "5.0.2",
        "null_sends_no_version": None,
    }
    for run, want in expected.items():
        assert run in runs, f"run {run} returned no plan"
        clusters = [
            r for r in runs[run]["resource_changes"]
            if r["type"] == "aws_docdb_cluster"
        ]
        assert len(clusters) == 1, (run, [r["address"] for r in clusters])
        got = clusters[0]["change"]["after"].get("engine_version")
        assert got == want, (run, clusters[0]["address"], got)
    print(
        "product-console documentdb: engine_version planned as pinned "
        "(5.0.0, 5.0.2) and left unset when null"
    )

if __name__ == "__main__":
    test_plan("examples/aws/bootstrap")
    # Capacity/adoption runs now share this root but use different group/tag
    # fixtures. Inspect only the cost-tag contract's explicitly named plan.
    check_eks(test_plan("examples/aws/infra-base/eks", by_run=True)["cost_tags"])
    for root, test_directory in (
        ("examples/aws/products/midaz/valkey", None),
        ("examples/aws/products/shared-resources/valkey", "plan-tests"),
    ):
        for plan in test_plan(root, test_directory=test_directory):
            check_valkey_noeviction(root, plan)
    check_gcp_valkey(
        test_plan("examples/gcp/valkey", test_directory="plan-tests", by_run=True)
    )
    test_plan("examples/azure/redis", test_directory="plan-tests")
    check_product_console_documentdb(
        test_plan("examples/aws/products/product-console/documentdb", by_run=True)
    )
