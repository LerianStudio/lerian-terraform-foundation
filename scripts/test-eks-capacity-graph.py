#!/usr/bin/env python3
"""Check offline ordering against production HCL, without backend/providers.

Initialize tests/fixtures/adoption with terraform init -backend=false first.
Graph arrows point from dependent to prerequisite. No plan/apply is performed.
"""
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
fixture = ROOT / "examples/aws/infra-base/eks/tests/fixtures/adoption"
result = subprocess.run(
    ["terraform", f"-chdir={fixture}", "graph", "-type=plan"],
    capture_output=True, text=True, check=True,
)
edges = {}
for dependent, prerequisite in re.findall(r'"([^"\n]+)" -> "([^"\n]+)"', result.stdout):
    edges.setdefault(dependent, set()).add(prerequisite)


def reachable(start, target):
    pending, visited = [start], set()
    while pending:
        node = pending.pop()
        if node == target:
            return True
        if node not in visited:
            visited.add(node)
            pending.extend(edges.get(node, ()))
    return False


static = "[root] aws_eks_node_group.static (expand)"
network = "[root] module.eks.aws_eks_addon.before_compute (expand)"
post = "[root] aws_eks_addon.static_post_compute (expand)"
external = "[root] module.eks.module.eks_managed_node_group.aws_eks_node_group.this (expand)"
assert reachable(static, network), "Static compute must wait for prerequisite networking addons"
assert reachable(post, static), "Pod-dependent addons must wait for static compute"
assert reachable(post, external), "Mixed clusters' pod-dependent addons must also wait for external-owned compute"
assert not reachable(network, static), "Networking must not wait for static compute"
assert not reachable(static, post), "Static compute must not wait for pod-dependent addons"
assert not reachable(external, static), "Default external compute path must not depend on static compute"
print("EKS graph: networking -> static compute -> pod addons; pod addons also wait for external compute; no reverse dependencies")
