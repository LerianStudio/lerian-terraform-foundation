#!/usr/bin/env python3
"""Inspect stateful Terraform mock transitions. No backend or AWS access.

Requires Terraform >=1.11 for state_key. Initializes only the opt-in test suite
with -backend=false; normal root init does not parse the 1.11-only test syntax.
"""
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
terraform = ["terraform", f"-chdir={ROOT / 'examples/aws/infra-base/eks'}"]
# Explicit selection is needed during init too, to install the test fixtures'
# modules. Keep this opt-in rather than raising the production root's floor.
initialized = subprocess.run(
    [*terraform, "init", "-backend=false", "-input=false", "-no-color",
     "-test-directory=capacity-tests"], capture_output=True, text=True, check=False,
)
if initialized.returncode:
    raise SystemExit(initialized.stdout + initialized.stderr)
result = subprocess.run(
    [*terraform, "test", "-test-directory=capacity-tests",
     "-filter=capacity-tests/capacity.tftest.hcl", "-parallelism=1", "-json", "-verbose"],
    capture_output=True, text=True, check=False,
)
events = [json.loads(line) for line in result.stdout.splitlines()]
if result.returncode:
    messages = [e for e in events if e["type"] in ("diagnostic", "test_summary")]
    raise SystemExit(json.dumps(messages, indent=2) + result.stderr)
plans = {e["@testrun"]: e["test_plan"] for e in events if e["type"] == "test_plan"}
STATIC = 'aws_eks_node_group.static["static"]'
EXTERNAL = 'module.eks.module.eks_managed_node_group["external"].aws_eks_node_group.this[0]'


def group_change(run, address):
    return next(r["change"] for r in plans[run]["resource_changes"] if r["address"] == address)


def transition(run, before, after):
    change = group_change(run, STATIC)
    assert change["actions"] == ["update"], (run, change)
    assert change["before"]["scaling_config"][0] == before, (run, change)
    assert change["after"]["scaling_config"][0] == after, (run, change)
    for field in ("id", "node_group_name", "node_role_arn", "subnet_ids", "launch_template"):
        assert change["before"][field] == change["after"][field], (run, field, change)
    # Capacity changes must not recreate nodes, roles, or launch templates.
    for resource in plans[run]["resource_changes"]:
        if resource["type"] in ("aws_eks_node_group", "aws_iam_role", "aws_launch_template"):
            assert not ({"create", "delete"} & set(resource["change"]["actions"])), resource


initial = {"min_size": 1, "max_size": 5, "desired_size": 2}
transition("desired_two_to_three", initial, {**initial, "desired_size": 3})
external = group_change("desired_two_to_three", EXTERNAL)
assert external["actions"] == ["no-op"], external
assert external["after"]["scaling_config"][0]["desired_size"] == 2, external
transition("raise_min_and_desired_together", initial, {**initial, "min_size": 3, "desired_size": 3})
transition("reconcile_static_drift", {**initial, "desired_size": 4}, initial)
adoption = plans["adopt_without_replacement"]["resource_changes"]
moved = [r for r in adoption if "previous_address" in r]
assert len(moved) == 10, [(r["address"], r.get("previous_address")) for r in moved]
for resource in adoption:
    if resource["mode"] == "managed":
        assert resource["change"]["actions"] == ["no-op"], resource
    if "previous_address" in resource:
        assert resource["change"]["before"]["id"] == resource["change"]["after"]["id"], resource
summary = next(e["test_summary"] for e in events if e["type"] == "test_summary")
assert summary["failed"] == 0 and summary["passed"] == 13, summary
print("EKS capacity: 13 mock runs passed at parallelism=1; desired 2->3, min+desired together, external untouched, static drift reconciled; 10 adoption moves, all managed resources no-op, IDs preserved")
