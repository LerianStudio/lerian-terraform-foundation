#!/usr/bin/env python3
"""Cold-init a clean source snapshot without ignored files or module manifests.

Default: EKS root plus both fixtures. --all reproduces CI's versions.tf discovery
for every root. No backend, plan/apply, cloud API calls or real state operations.
Module/provider downloads require network access. Sources are copied with symlinks
preserved from git's tracked + nonignored untracked files, so local ignored
*_override.tf files cannot hide a broken checkout before a fix is committed.
"""
import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--all", action="store_true", help="Cold-init every CI-discovered root")
parser.add_argument("--terraform", default="terraform", help="Terraform binary, e.g. a 1.9/1.10 compatibility build")
args = parser.parse_args()
TARGETS = (
    "examples/aws/infra-base/eks",
    "examples/aws/infra-base/eks/tests/fixtures/legacy",
    "examples/aws/infra-base/eks/tests/fixtures/adoption",
)
sources = subprocess.check_output(
    ["git", "-C", str(ROOT), "ls-files", "-z", "--cached", "--others",
     "--exclude-standard", "--", "examples"],
).decode().split("\0")
with tempfile.TemporaryDirectory(prefix="foundation-cold-init-") as temp:
    snapshot = Path(temp) / "source"
    for name in filter(None, sources):
        source, dest = ROOT / name, snapshot / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        if source.is_symlink():
            dest.symlink_to(os.readlink(source))
        elif source.is_file():
            shutil.copy2(source, dest)
    targets = TARGETS
    if args.all:
        # Same discovery as .github/workflows/ci.yml. find does not follow
        # directory symlinks, but versions.tf FILE symlinks are discovered.
        result = subprocess.check_output(
            ["find", "examples", "-name", "versions.tf", "-not", "-path", "*/.terraform/*"],
            cwd=snapshot, text=True,
        )
        targets = sorted({str(Path(path).parent) for path in result.splitlines()})
        if not targets:
            raise SystemExit("No CI Terraform roots found")
    plugins = Path(temp) / "plugins"
    plugins.mkdir()
    for index, target in enumerate(targets):
        env = {**os.environ, "TF_DATA_DIR": str(Path(temp) / "data" / str(index)),
               "TF_PLUGIN_CACHE_DIR": str(plugins), "AWS_EC2_METADATA_DISABLED": "true"}
        print(f"[{index + 1}/{len(targets)}] cold init {target}", flush=True)
        for command in (("init", "-backend=false", "-input=false", "-no-color"),
                        ("validate", "-no-color")):
            result = subprocess.run(
                [args.terraform, f"-chdir={snapshot / target}", *command],
                env=env, capture_output=True, text=True, check=False,
            )
            if result.returncode:
                raise SystemExit(f"{target}: {command[0]} failed\n{result.stdout}{result.stderr}")
        print(f"{target}: cold init and validate passed", flush=True)
    print(f"Cold init and validate: {len(targets)} roots passed", flush=True)
