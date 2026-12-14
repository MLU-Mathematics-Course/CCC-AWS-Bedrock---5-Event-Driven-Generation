#!/usr/bin/env bash
# Run from your project root. This helper only fills missing or empty local files.
# It never stages files, pushes to GitHub, changes AWS resources, or executes the embedded scripts.
set -euo pipefail
[[ -d .git && -d infra && -d scripts && -s .gitignore ]] ||
  { echo "Run this at the Lesson 5 repository root."; exit 1; }
expected=https://github.com/MLU-Mathematics-Course/CCC-AWS-Bedrock---5-Event-Driven-Generation.git
[[ "$(git branch --show-current)" == main &&
   "$(git remote get-url origin)" == "$expected" &&
   "$(git remote get-url --push --all origin)" == "$expected" ]] ||
  { echo "Check your branch and GitHub destination with git status -sb and git remote -v."; exit 1; }
for path in .env .venv/bin/python data/dialog.mp3 output/results.txt build/backend.json; do
  git check-ignore -q -- "$path" || { echo "Check .gitignore for $path"; exit 1; }
done
[[ -z "$(git ls-files -ci --exclude-standard)" ]] ||
  { echo "An ignored file is tracked. Review git ls-files -ci --exclude-standard."; exit 1; }
[[ ! -L scripts && ! -L infra && ! -L .env ]] || { echo "Check symbolic links."; exit 1; }
write_file() {
  local file=$1
  if [[ -L "$file" ]]; then echo "Skipping symbolic link $file"; return 1; fi
  if [[ -s "$file" ]]; then
    if cmp -s "$file" -; then echo "Already prepared  $file"; return 0; fi
    echo "Preserved your existing $file. Check its contents before proceeding."
    if [[ "$file" == infra/stack.py || "$file" == scripts/backend.sh || "$file" == scripts/verify_backend.py ]]; then
      echo "This file differs from the Step 5 version. Compare it before deploying."
      return 1
    fi
    return 0
  fi
  cat > "$file"
  echo "Prepared  $file"
}
case "${1:-}" in
  repair)
    write_file .env.example <<'END_REPAIR_0'
# Non-secret settings. scripts/configure.sh generates the local .env.
AWS_REGION=us-west-2
AWS_DEFAULT_REGION=us-west-2
STACK=lesson5-REPLACE
LAB_ACCOUNT=REPLACE
AUDIO_BUCKET=lesson5-REPLACE-audio
TEXT_BUCKET=lesson5-REPLACE-text
MODEL_ID=us.amazon.nova-micro-v1:0
END_REPAIR_0
    ;;
  environment)
    write_file requirements.txt <<'END_ENVIRONMENT_0'
boto3>=1.36,<2
END_ENVIRONMENT_0
    write_file scripts/configure.sh <<'END_ENVIRONMENT_1'
#!/usr/bin/env bash
set -euo pipefail
umask 077
export AWS_PAGER="" AWS_REGION=us-west-2 AWS_DEFAULT_REGION=us-west-2
if [[ ! -s .env ]]; then
  account=$(aws sts get-caller-identity --query Account --output text)
  [[ $account =~ ^[0-9]{12}$ ]] || { echo 'Check your Studio role.'; exit 1; }
  id=$(python3 -c 'import secrets; print(secrets.token_hex(6))')
  sed -e "s/lesson5-REPLACE/lesson5-$id/g" -e "s/LAB_ACCOUNT=REPLACE/LAB_ACCOUNT=$account/" .env.example > .env
fi
chmod 600 .env
source scripts/env.sh
echo "Local configuration ready for $STACK in $AWS_REGION."
END_ENVIRONMENT_1
    write_file scripts/env.sh <<'END_ENVIRONMENT_2'
#!/usr/bin/env bash
# Source this from the project root. Load only the generated non-secret fields.
lesson5_config() {
  local name value current
  [[ -f .env ]] || { echo "Run bash scripts/configure.sh first."; return 1; }
  while IFS='=' read -r name value; do
    case "$name" in
      AWS_REGION|AWS_DEFAULT_REGION|LAB_ACCOUNT|STACK|AUDIO_BUCKET|TEXT_BUCKET|MODEL_ID)
        export "$name=$value" ;;
      '#'*|'') ;;
      *) echo "Unexpected field in .env"; return 1 ;;
    esac
  done < .env
  export AWS_PAGER=""
  [[ $STACK =~ ^lesson5-[a-f0-9]{12}$ && $AUDIO_BUCKET == "$STACK-audio" &&
     $TEXT_BUCKET == "$STACK-text" && $AWS_REGION == us-west-2 &&
     $AWS_DEFAULT_REGION == us-west-2 && $MODEL_ID == us.amazon.nova-micro-v1:0 ]] ||
     { echo 'Check the generated .env settings.'; return 1; }
  current=$(aws sts get-caller-identity --query Account --output text) || return 1
  [[ "$current" == "$LAB_ACCOUNT" ]] || { echo "Wrong AWS account. Stop here."; return 1; }
}
lesson5_config
END_ENVIRONMENT_2
    write_file scripts/private.sh <<'END_ENVIRONMENT_3'
#!/usr/bin/env bash
set -euo pipefail
for p in .env .venv/bin/python data/dialog.mp3 output/results.txt build/live.json; do
  git check-ignore -v -- "$p" || { echo "Stop. $p needs an ignore rule."; exit 1; }
done
if git ls-files -ci --exclude-standard | grep .; then
  echo "Ignored files are already tracked. Inspect them before pushing."
  exit 1
fi
echo 'Private paths are excluded.'
END_ENVIRONMENT_3
    write_file scripts/checkpoint.sh <<'END_ENVIRONMENT_4'
#!/usr/bin/env bash
# Usage from the repository root: bash scripts/checkpoint.sh "Message" path ...
set -euo pipefail
(( $# >= 2 )) || { echo 'Supply a commit message and at least one file.'; exit 2; }
message=$1
shift
test -z "$(git rev-parse --show-prefix)" || { echo "Run at the repository root."; exit 1; }
branch=$(git symbolic-ref --short HEAD)
target=$(git remote get-url --push --all origin)
expected=$(git config --local --get lesson5.origin || true)
[[ -n $expected && $target == "$expected" ]] || { echo "Check the push URL for origin first."; exit 1; }
git diff --cached --quiet || { echo "Review already staged changes first. See the guide."; exit 1; }
for path in "$@"; do
  case "$path" in
    .gitignore|.env.example|requirements.txt|requirements.lock|README.md|src/*.py|infra/*.py|scripts/*.py|scripts/*.sh|tests/*.py|docs/*.md) ;;
    *) echo "Only name individual project source files. Refused $path"; exit 1 ;;
  esac
  [[ -f "$path" && ! -L "$path" && "$path" != *..* ]] || exit 1
done
git status --short --branch
git add -- "$@"
if git diff --cached --quiet; then
  echo "No new changes in those files. Check git status -sb for any unpushed commits."
  exit 0
fi
git diff --cached --check
git --no-pager diff --cached
printf '\nReview the diff for private data. Destination: %s (%s)\n' "$target" "$branch"
read -r -p 'Type push to commit and publish, or press Enter to unstage: ' reply
if [[ "$reply" != push ]]; then
  git restore --staged -- "$@"
  echo 'Unstaged. Local edits retained.'
  exit 1
fi
git commit -m "$message"
git push --set-upstream origin "HEAD:refs/heads/$branch"
local_id=$(git rev-parse HEAD)
remote_id=$(git ls-remote --exit-code origin "refs/heads/$branch" | cut -f1)
[[ "$local_id" == "$remote_id" ]] || { echo 'Remote differs. Inspect git status -sb.'; exit 1; }
git status --short --branch
git log -1 --oneline
echo "Verified on origin/$branch."
END_ENVIRONMENT_4
    ;;
  backend)
    write_file infra/stack.py <<'END_BACKEND_0'
"""Build the backend or the complete CloudFormation template without contacting AWS."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MODEL = "amazon.nova-micro-v1:0"


def sub(value):
    return {"Fn::Sub": value}


def allow(actions, resource, **options):
    return dict(Effect="Allow", Action=actions, Resource=resource, **options)


def role(statements):
    return {
        "Type": "AWS::IAM::Role",
        "Properties": {
            "AssumeRolePolicyDocument": {
                "Version": "2012-10-17",
                "Statement": [{
                    "Effect": "Allow", "Principal": {"Service": "lambda.amazonaws.com"},
                    "Action": "sts:AssumeRole",
                }],
            },
            "Policies": [{
                "PolicyName": "Lesson5Execution",
                "PolicyDocument": {"Version": "2012-10-17", "Statement": statements},
            }],
        },
    }


def build(live=False):
    # Compute names from the stack to avoid dependence on bucket creation order.
    prefix = "${AWS::StackName}"
    audio = "arn:aws:s3:::" + prefix + "-audio"
    text = "arn:aws:s3:::" + prefix + "-text"
    profile = "arn:aws:bedrock:${AWS::Region}:${AWS::AccountId}:inference-profile/us." + MODEL
    models = [f"arn:aws:bedrock:{region}::foundation-model/{MODEL}"
              for region in ("us-east-1", "us-east-2", "us-west-2")]
    grants = {
        "Transcribe": [
            allow("s3:ListBucket", sub(audio)),
            allow("s3:GetObject", sub(audio + "/incoming/*")),
            # Transcribe also checks output access with a temporary object.
            allow("s3:PutObject", [sub(text + "/transcripts/*"),
                                   sub(text + "/.write_access_check_file.tmp")]),
            allow("transcribe:StartTranscriptionJob", "*", Condition={
                "StringEquals": {"transcribe:OutputBucketName": sub(prefix + "-text")},
                "StringLike": {"transcribe:OutputKey": "transcripts/*"},
            }),
        ],
        "Summarize": [
            allow("s3:GetObject", sub(text + "/transcripts/*-transcript.json")),
            allow("s3:PutObject", [sub(text + "/results.txt"), sub(text + "/summaries/*.txt")]),
            allow("bedrock:InvokeModel", sub(profile)),
            allow("bedrock:InvokeModel", models, Condition={
                "ArnEquals": {"bedrock:InferenceProfileArn": sub(profile)}
            }),
        ],
    }
    resources = {}
    outputs = {}
    for task, kind, folder, suffix in [
        ("Transcribe", "Audio", "incoming/", ".mp3"),
        ("Summarize", "Text", "transcripts/", "-transcript.json"),
    ]:
        name = sub(prefix + "-" + task.lower())
        bucket_name = prefix + "-" + kind.lower()
        bucket_id = kind + "Bucket"
        bucket = {
            "BucketName": sub(bucket_name),
            "PublicAccessBlockConfiguration": {
                "BlockPublicAcls": True, "IgnorePublicAcls": True,
                "BlockPublicPolicy": True, "RestrictPublicBuckets": True,
            },
            "BucketEncryption": {"ServerSideEncryptionConfiguration": [
                {"ServerSideEncryptionByDefault": {"SSEAlgorithm": "AES256"}}]},
        }
        resources[bucket_id] = {"Type": "AWS::S3::Bucket", "Properties": bucket}
        outputs[bucket_id] = {"Value": {"Ref": bucket_id}}
        resources[task + "Logs"] = {
            "Type": "AWS::Logs::LogGroup",
            "Properties": {
                "LogGroupName": sub("/aws/lambda/" + prefix + "-" + task.lower()),
                "RetentionInDays": 7,
            },
        }
        logs_arn = {"Fn::GetAtt": [task + "Logs", "Arn"]}
        resources[task + "Role"] = role(grants[task] + [
            allow(["logs:CreateLogStream", "logs:PutLogEvents"], logs_arn)
        ])
        if not live:
            continue
        source = ROOT / "src" / (task.lower() + ".py")
        code = source.read_text(encoding="utf-8")
        if "def lambda_handler(" not in code:
            raise ValueError(f"Missing handler in {source}")
        compile(code, str(source), "exec")
        env = {"S3BUCKETNAMETEXT": sub(prefix + "-text")}
        if task == "Transcribe":
            env["AUDIO_BUCKET"] = sub(prefix + "-audio")
        else:
            env["MODEL_ID"] = "us." + MODEL
        resources[task] = {
            "Type": "AWS::Lambda::Function",
            "Properties": {
                "FunctionName": name, "Runtime": "python3.12", "Handler": "index.lambda_handler",
                "Code": {"ZipFile": code}, "MemorySize": 256, "Timeout": 120,
                "Role": {"Fn::GetAtt": [task + "Role", "Arn"]},
                "Environment": {"Variables": env},
            },
        }
        arn = {"Fn::GetAtt": [task, "Arn"]}
        resources[task + "Permission"] = {
            "Type": "AWS::Lambda::Permission",
            "Properties": {
                "Action": "lambda:InvokeFunction", "FunctionName": arn,
                "Principal": "s3.amazonaws.com", "SourceAccount": {"Ref": "AWS::AccountId"},
                "SourceArn": sub("arn:aws:s3:::" + bucket_name),
            },
        }
        resources[bucket_id]["DependsOn"] = task + "Permission"
        bucket["NotificationConfiguration"] = {"LambdaConfigurations": [{
            "Event": "s3:ObjectCreated:*", "Function": arn,
            "Filter": {"S3Key": {"Rules": [
                {"Name": "prefix", "Value": folder}, {"Name": "suffix", "Value": suffix},
            ]}},
        }]}
        outputs[task + "Function"] = {"Value": {"Ref": task}}
    return {
        "AWSTemplateFormatVersion": "2010-09-09",
        "Description": "Lesson 5 | Event-driven generation",
        "Resources": resources, "Outputs": outputs,
    }


if __name__ == "__main__":
    if sys.argv[1:] not in (["backend"], ["live"]):
        raise SystemExit("Usage: python infra/stack.py backend|live")
    template = json.dumps(build(sys.argv[1] == "live"), indent=2)
    if len(template.encode()) + 1 > 51200:
        raise SystemExit("Template exceeds the direct CloudFormation size limit.")
    print(template)
END_BACKEND_0
    write_file scripts/backend.sh <<'END_BACKEND_1'
#!/usr/bin/env bash
# Run at the project root after activating .venv. Only "create" writes to AWS.
set -euo pipefail
source scripts/env.sh
mkdir -p build
template=build/backend.json
validate() {
  aws cloudformation validate-template --template-body "file://$template" \
    --query '{Description:Description,Capabilities:Capabilities}' --output json
}
case "${1:-plan}" in
  plan)
    python infra/stack.py backend > "$template"
    python - <<'PY'
import json
from collections import Counter
with open("build/backend.json") as stream:
    resources = json.load(stream)["Resources"]
expected = {"AWS::S3::Bucket": 2, "AWS::IAM::Role": 2, "AWS::Logs::LogGroup": 2}
if Counter(r["Type"] for r in resources.values()) != expected:
    raise SystemExit("Unexpected resource set. Stop before creating the stack.")
for name, item in resources.items():
    print(f"{name:20} {item['Type']}")
PY
    validate
    printf 'Review %s before creating %s in %s.\n' "$template" "$STACK" "$AWS_REGION"
    ;;
  create)
    test -s "$template" && python infra/stack.py backend | cmp -s - "$template" ||
      { echo "Run the plan again and review build/backend.json."; exit 1; }
    validate
    # Create only. Never replace or roll back a working stack to a previous phase.
    aws cloudformation create-stack --stack-name "$STACK" \
      --template-body "file://$template" --capabilities CAPABILITY_IAM \
      --tags Key=Project,Value=Lesson5EventGeneration
    echo "Waiting for CloudFormation..."
    aws cloudformation wait stack-create-complete --stack-name "$STACK"
    echo 'CloudFormation reported CREATE_COMPLETE. Run the verification next.'
    ;;
  verify)
    aws cloudformation list-stack-resources --stack-name "$STACK" \
      --query 'StackResourceSummaries[].[LogicalResourceId,ResourceType,ResourceStatus]' --output table
    python -m scripts.verify_backend
    ;;
  events)
    aws cloudformation describe-stack-events --stack-name "$STACK" \
      --query "StackEvents[?contains(ResourceStatus,'FAILED')].[LogicalResourceId,ResourceStatusReason]" \
      --output table
    ;;
  *) echo "Usage: bash scripts/backend.sh plan|create|verify|events"; exit 2 ;;
esac
END_BACKEND_1
    write_file scripts/verify_backend.py <<'END_BACKEND_2'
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
END_BACKEND_2
    write_file scripts/cleanup.py <<'END_BACKEND_3'
"""Optional. Inventory the lab, request confirmation, then remove only recognized lab data."""
import os
import re
import boto3


def cleanup():
    stack = os.environ["STACK"]
    owner = os.environ["LAB_ACCOUNT"]
    if not re.fullmatch("lesson5-[a-f0-9]{12}", stack):
        raise SystemExit("Unexpected stack name.")
    if boto3.client("sts").get_caller_identity()["Account"] != owner:
        raise SystemExit("Wrong AWS account.")
    cf, s3 = boto3.client("cloudformation"), boto3.client("s3")
    details = cf.describe_stacks(StackName=stack)["Stacks"][0]
    names = {o["OutputKey"]: o["OutputValue"] for o in details["Outputs"]}
    if details["Description"] != "Lesson 5 | Event-driven generation":
        raise SystemExit("Unexpected stack. No changes.")
    if details["StackStatus"] not in ("CREATE_COMPLETE", "UPDATE_COMPLETE", "UPDATE_ROLLBACK_COMPLETE"):
        raise SystemExit("Check stack state first.")
    print("Stack to delete:", details["StackId"])
    objects = []
    for label, kind, pattern in [
        ("AudioBucket", "audio", r"staging/dialog\.mp3|incoming/[a-f0-9-]{36}/dialog\.mp3"),
        ("TextBucket", "text", r"results\.txt|summaries/transcription-job-[a-f0-9-]{36}\.txt|"
         r"transcripts/transcription-job-[a-f0-9-]{36}-transcript\.json|"
         r"(transcripts/)?\.write_access_check_file\.tmp"),
    ]:
        bucket = names[label]
        if bucket != stack + "-" + kind:
            raise SystemExit("Unexpected bucket. No changes.")
        args = {"Bucket": bucket, "ExpectedBucketOwner": owner}
        if s3.get_bucket_versioning(**args).get("Status"):
            raise SystemExit("Versioning detected. Review this bucket manually.")
        for page in s3.get_paginator("list_objects_v2").paginate(**args):
            for item in page.get("Contents", []):
                key = item["Key"]
                print(bucket, key, item["Size"], "bytes")
                if not re.fullmatch(pattern, key):
                    raise SystemExit("Unrecognized object. No changes.")
                objects.append((args, key))
    print("Also deletes the stack's functions, triggers, roles and CloudWatch log groups.")
    if input(f"Type DELETE {stack} to delete these lab resources: ") != "DELETE " + stack:
        raise SystemExit("Cancelled. No changes.")
    for args, key in objects:
        s3.delete_object(**args, Key=key)
    cf.delete_stack(StackName=details["StackId"])
    cf.get_waiter("stack_delete_complete").wait(StackName=details["StackId"])
    print("Stack deleted. GitHub and local files are unchanged.")


if __name__ == "__main__":
    cleanup()
END_BACKEND_3
    ;;
  *) echo "Usage: bash lesson5-files.sh repair|environment|backend"; exit 2 ;;
esac
