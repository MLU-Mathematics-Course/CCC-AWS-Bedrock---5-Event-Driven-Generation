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
