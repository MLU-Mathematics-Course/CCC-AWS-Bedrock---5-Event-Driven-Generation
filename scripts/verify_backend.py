"""Read back the six Step 5 resources from the AWS APIs. No writes."""
import json
import os
from urllib.parse import unquote

import boto3
from botocore.exceptions import ClientError

from infra.stack import build


def require(valid, message):
    if not valid:
        raise RuntimeError(message)


def normalize(value):
    """Ignore IAM's ordering and single-element list serialization choices."""
    if isinstance(value, dict):
        return {k: normalize(v) for k, v in value.items()}
    if isinstance(value, list):
        items = [normalize(v) for v in value]
        if len(items) == 1:
            return items[0]
        return sorted(items, key=lambda item: json.dumps(item, sort_keys=True))
    return value


def iam_document(doc):
    return json.loads(unquote(doc)) if isinstance(doc, str) else doc


def resolve(value, stack, account, region, log_arns):
    """Resolve just the CloudFormation intrinsics used by the role policies."""
    if isinstance(value, list):
        return [resolve(v, stack, account, region, log_arns) for v in value]
    if not isinstance(value, dict):
        return value
    if "Fn::Sub" in value:
        return (value["Fn::Sub"].replace("${AWS::StackName}", stack)
                .replace("${AWS::AccountId}", account).replace("${AWS::Region}", region))
    if "Fn::GetAtt" in value:
        logical_id, attribute = value["Fn::GetAtt"]
        require(attribute == "Arn", "Unexpected template attribute")
        return log_arns[logical_id]
    return {k: resolve(v, stack, account, region, log_arns) for k, v in value.items()}


def verify():
    stack, account = os.environ["STACK"], os.environ["LAB_ACCOUNT"]
    session = boto3.Session()
    region = session.region_name
    require(region == "us-west-2", "Unexpected region")
    require(session.client("sts").get_caller_identity()["Account"] == account, "Wrong AWS account")
    cf, s3, logs, iam = (session.client(service) for service in ("cloudformation", "s3", "logs", "iam"))
    plan = build(False)
    info = cf.describe_stacks(StackName=stack)["Stacks"][0]
    require(info["Description"] == plan["Description"], "Unexpected stack description")
    require(info["StackStatus"] in ("CREATE_COMPLETE", "UPDATE_COMPLETE"),
            f"Stack is {info['StackStatus']}. Read the events before retrying.")
    outputs = {p["OutputKey"]: p["OutputValue"] for p in info["Outputs"]}
    resources = {}
    for page in cf.get_paginator("list_stack_resources").paginate(StackName=stack):
        for item in page["StackResourceSummaries"]:
            name = item["LogicalResourceId"]
            require(item["ResourceStatus"] in ("CREATE_COMPLETE", "UPDATE_COMPLETE"),
                    f"{name} is {item['ResourceStatus']}")
            resources[name] = item
    expected = plan["Resources"]
    require(set(resources) == set(expected), "Expected exactly the six Step 5 resources. Check the stack phase.")
    for name, resource in expected.items():
        require(resources[name]["ResourceType"] == resource["Type"], f"Wrong type for {name}")
    print("Stack", info["StackStatus"], "in", region)
    for name, field in (("AudioBucket", "AUDIO_BUCKET"), ("TextBucket", "TEXT_BUCKET")):
        bucket = os.environ[field]
        require(outputs[name] == resources[name]["PhysicalResourceId"] == bucket, f"Wrong bucket for {name}")
        params = dict(Bucket=bucket, ExpectedBucketOwner=account)
        s3.head_bucket(**params)
        require(s3.get_bucket_location(**params)["LocationConstraint"] == region, f"{name} region")
        settings = s3.get_public_access_block(**params)["PublicAccessBlockConfiguration"]
        required = expected[name]["Properties"]["PublicAccessBlockConfiguration"]
        require(all(settings.get(k) is True for k in required), f"Missing public access block on {name}")
        rules = s3.get_bucket_encryption(**params)["ServerSideEncryptionConfiguration"]["Rules"]
        require(any(r.get("ApplyServerSideEncryptionByDefault", {}).get("SSEAlgorithm") == "AES256"
                    for r in rules), f"Unexpected encryption for {name}")
        targets = s3.get_bucket_notification_configuration(**params)
        require(not targets.get("LambdaFunctionConfigurations"), f"Unexpected Lambda trigger on {name}")
        print("PASS", name, "owner, region, four public access blocks, SSE-S3, no Lambda trigger")
    log_arns = {}
    for task in ("Transcribe", "Summarize"):
        name = task + "Logs"
        group = f"/aws/lambda/{stack}-{task.lower()}"
        require(resources[name]["PhysicalResourceId"] == group, f"Unexpected name for {name}")
        pages = logs.get_paginator("describe_log_groups").paginate(logGroupNamePrefix=group)
        records = [row for page in pages for row in page["logGroups"] if row["logGroupName"] == group]
        require(len(records) == 1 and records[0].get("retentionInDays") == 7, f"Check retention for {name}")
        log_arns[name] = records[0]["arn"]
        print("PASS", name, "exact group name and seven-day retention")
    for task in ("Transcribe", "Summarize"):
        name = task + "Role"
        role_name = resources[name]["PhysicalResourceId"]
        role = iam.get_role(RoleName=role_name)["Role"]
        require(role["Arn"].startswith(f"arn:aws:iam::{account}:role/"), f"Wrong owner for {name}")
        wanted = resolve(expected[name]["Properties"], stack, account, region, log_arns)
        trust = iam_document(role["AssumeRolePolicyDocument"])
        require(normalize(trust) == normalize(wanted["AssumeRolePolicyDocument"]), f"Check {name} Lambda trust")
        policy = wanted["Policies"][0]
        names = [n for page in iam.get_paginator("list_role_policies").paginate(RoleName=role_name)
                 for n in page["PolicyNames"]]
        require(names == [policy["PolicyName"]], f"Unexpected inline policies on {name}")
        attached = iam.get_paginator("list_attached_role_policies").paginate(RoleName=role_name)
        require(not any(page["AttachedPolicies"] for page in attached), f"Unexpected managed policy on {name}")
        actual = iam.get_role_policy(RoleName=role_name, PolicyName=policy["PolicyName"])["PolicyDocument"]
        require(normalize(iam_document(actual)) == normalize(policy["PolicyDocument"]),
                f"Check the actions, resources and conditions for {name}")
        print("PASS", name, "Lambda trust and policy documents match the template")
    print("PASS: 6/6 Step 5 resources verified.")


if __name__ == "__main__":
    try:
        verify()
    except ClientError as exc:
        err = exc.response["Error"]
        raise SystemExit(f"Verification stopped at {exc.operation_name}: {err['Code']} - {err['Message']}")
    except (RuntimeError, KeyError) as exc:
        raise SystemExit(f"Verification stopped: {exc}")
