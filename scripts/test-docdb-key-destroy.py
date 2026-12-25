#!/usr/bin/env python3
"""A destroyed DocumentDB stack must leave its KMS key in AWS; no AWS calls.

Plans the real module over a hand-written state that holds the addresses and key
arguments of already applied stacks. AWS is a local stub, the credentials are fake.
Requires Terraform >= 1.16.3; provider downloads require network access.
"""
import http.server
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import threading
from urllib.parse import parse_qs

ROOT = Path(__file__).resolve().parents[1]
ACCOUNT = "123456789012"
ARN = f"arn:aws:iam::{ACCOUNT}:user/test"
NAME = "midaz-stg-docdb"
KEY_ARN = f"arn:aws:kms:us-east-1:{ACCOUNT}:key/test-key"
MODULE = "module.documentdb"
KEY = f"{MODULE}.module.docdb_kms_key[0].aws_kms_key.this[0]"
ALIAS = f'{MODULE}.module.docdb_kms_key[0].aws_kms_alias.this["docdb/{NAME}"]'
CLUSTER = f"{MODULE}.aws_docdb_cluster.main[0]"

# Stub answers for the module's data sources, by query action or JSON target.
QUERY = {
    "GetCallerIdentity": f"<GetCallerIdentityResult><Account>{ACCOUNT}</Account><Arn>{ARN}</Arn>"
    "<UserId>test</UserId></GetCallerIdentityResult>",
    "DescribeVpcs": "<vpcSet><item><vpcId>vpc-1</vpcId><cidrBlock>10.0.0.0/16</cidrBlock>"
    f"<ownerId>{ACCOUNT}</ownerId><state>available</state></item></vpcSet>",
    "DescribeVpcAttribute": "<vpcId>vpc-1</vpcId><enableDnsSupport><value>true</value></enableDnsSupport>"
    "<enableDnsHostnames><value>true</value></enableDnsHostnames>"
    "<enableNetworkAddressUsageMetrics><value>false</value></enableNetworkAddressUsageMetrics>",
    "DescribeRouteTables": "<routeTableSet><item><routeTableId>rtb-1</routeTableId><vpcId>vpc-1</vpcId>"
    "<associationSet><item><main>true</main><routeTableAssociationId>a-1</routeTableAssociationId>"
    "</item></associationSet></item></routeTableSet>",
    "DescribeSubnets": "<subnetSet><item><subnetId>subnet-1</subnetId></item></subnetSet>",
    "DescribeDBClusters": "<DescribeDBClustersResult><DBClusters><DBCluster>"
    "<DBClusterIdentifier>shared-stg-docdb</DBClusterIdentifier><Engine>docdb</Engine>"
    "</DBCluster></DBClusters></DescribeDBClustersResult>",
}
SECRET = {"ARN": f"arn:aws:secretsmanager:us-east-1:{ACCOUNT}:secret:shared", "Name": "shared",
          "CreatedDate": 0, "LastChangedDate": 0}


class Stub(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        target = self.headers.get("X-Amz-Target", "")
        if target:
            answer = json.dumps(SECRET)
        else:
            action = parse_qs(body)["Action"][0]
            answer = f"<{action}Response>{QUERY[action]}</{action}Response>"
        self.send_response(200)
        self.end_headers()
        self.wfile.write(answer.encode())

    def log_message(self, *args):
        pass


def statement(sid, actions, principal):
    return {"Sid": sid, "Effect": "Allow", "Action": actions, "Resource": "*",
            "Principal": {"AWS": principal}}


# The policy terraform-aws-modules/kms/aws 1.5.0 put on existing keys.
POLICY = {"Version": "2012-10-17", "Statement": [
    statement("Default", "kms:*", f"arn:aws:iam::{ACCOUNT}:root"),
    statement("KeyAdministration", [
        "kms:Create*", "kms:Describe*", "kms:Enable*", "kms:List*", "kms:Put*", "kms:Update*",
        "kms:Revoke*", "kms:Disable*", "kms:Get*", "kms:Delete*", "kms:TagResource",
        "kms:UntagResource", "kms:ScheduleKeyDeletion", "kms:CancelKeyDeletion"], ARN),
    statement("KeyUsage", [
        "kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"], ARN),
]}


def resource(address, attributes):
    """State v4 entry for a `module...type.name[key]` address."""
    path, _, key = address.rpartition("[")
    module, kind, name = path.rsplit(".", 2)
    return {"module": module, "mode": "managed", "type": kind, "name": name,
            "provider": 'provider["registry.terraform.io/hashicorp/aws"]',
            "instances": [{"index_key": json.loads(key[:-1]), "schema_version": 0,
                           "attributes": attributes}]}


def state():
    tags = {"Product": "midaz", "Environment": "stg", "ManagedBy": "terraform",
            "Repository": "lerian-terraform-foundation", "Name": f"docdb/{NAME}"}
    return {"version": 4, "terraform_version": "1.16.0", "serial": 1, "lineage": "test", "outputs": {},
            "resources": [
                resource(KEY, {
                    "arn": KEY_ARN, "id": "test-key", "key_id": "test-key",
                    "description": f"KMS key for DocumentDB {NAME}", "deletion_window_in_days": 10,
                    "enable_key_rotation": True, "rotation_period_in_days": 365, "is_enabled": True,
                    "key_usage": "ENCRYPT_DECRYPT", "customer_master_key_spec": "SYMMETRIC_DEFAULT",
                    "multi_region": False, "bypass_policy_lockout_safety_check": False,
                    "policy": json.dumps(POLICY), "tags": tags, "tags_all": tags, "region": "us-east-1"}),
                resource(ALIAS, {
                    "arn": f"arn:aws:kms:us-east-1:{ACCOUNT}:alias/docdb/{NAME}",
                    "id": f"alias/docdb/{NAME}", "name": f"alias/docdb/{NAME}", "target_key_id": "test-key",
                    "target_key_arn": KEY_ARN, "region": "us-east-1"}),
                resource(CLUSTER, {
                    "id": NAME, "cluster_identifier": NAME, "engine": "docdb", "kms_key_id": KEY_ARN,
                    "availability_zones": ["us-east-1a", "us-east-1b", "us-east-1c"],
                    "storage_encrypted": True, "master_username": "docdbadmin", "port": 27017,
                    "db_subnet_group_name": f"{NAME}-subnet-group", "skip_final_snapshot": False,
                    "final_snapshot_identifier": f"{NAME}-final-snapshot", "region": "us-east-1"}),
            ]}


FIXTURE = """
provider "aws" {
  region                      = "us-east-1"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_region_validation      = true
  skip_requesting_account_id  = true
}

variable "mode" {
  type    = string
  default = "dedicated"
}

module "documentdb" {
  source = "../modules/mongodb-documentdb"

  product             = "midaz"
  environment         = "stg"
  mode                = var.mode
  skip_final_snapshot = false
}
"""


def main():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Stub)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    env = {k: v for k, v in os.environ.items() if not k.startswith(("AWS_", "TF_"))}
    env.update(AWS_ACCESS_KEY_ID="test", AWS_SECRET_ACCESS_KEY="test", AWS_CONFIG_FILE=os.devnull,
               AWS_SHARED_CREDENTIALS_FILE=os.devnull, AWS_EC2_METADATA_DISABLED="true",
               AWS_ENDPOINT_URL=f"http://127.0.0.1:{server.server_port}", NO_PROXY="127.0.0.1")
    with tempfile.TemporaryDirectory(prefix="foundation-docdb-key-") as temp:
        modules, stack = Path(temp) / "modules", Path(temp) / "stack"
        for module in ("mongodb-documentdb", "naming"):
            shutil.copytree(ROOT / "examples/aws/_modules" / module, modules / module,
                            ignore=shutil.ignore_patterns(".terraform*"))
        stack.mkdir()
        (stack / "main.tf").write_text(FIXTURE)
        (stack / "terraform.tfstate").write_text(json.dumps(state()))

        def terraform(*args):
            result = subprocess.run(["terraform", f"-chdir={stack}", *args, "-no-color"],
                                    env=env, capture_output=True, text=True, check=False, timeout=600)
            if result.returncode:
                raise SystemExit(f"terraform {args[0]} failed\n{result.stdout}{result.stderr}")
            return result.stdout

        def actions(*args):
            terraform("plan", "-refresh=false", "-input=false", "-out=plan", *args)
            changes = json.loads(terraform("show", "-json", "plan"))["resource_changes"]
            return {c["address"]: c["change"]["actions"] for c in changes if c["mode"] == "managed"}

        terraform("init", "-input=false")

        destroy = actions("-destroy")
        assert destroy == {KEY: ["forget"], ALIAS: ["delete"], CLUSTER: ["delete"]}, destroy
        print("destroy: the key is forgotten, the alias and the cluster are deleted")

        kept = actions()
        assert kept[KEY] == ["no-op"] and kept[ALIAS] == ["no-op"], kept
        assert kept[CLUSTER] in (["no-op"], ["update"]), kept
        print("existing stack: key and alias unchanged, cluster not replaced")

        replaced = actions(f"-replace={KEY}")
        assert replaced[KEY] == ["forget", "create"], replaced
        print("replace: the old key is forgotten, never deleted")

        shared = actions("-var=mode=shared")
        assert shared == {KEY: ["forget"], ALIAS: ["delete"], CLUSTER: ["delete"]}, shared
        print("switch to shared: the key is forgotten, the alias and the cluster are deleted")
    server.shutdown()


if __name__ == "__main__":
    main()
