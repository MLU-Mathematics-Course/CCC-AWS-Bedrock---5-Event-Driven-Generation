#!/usr/bin/env bash
# Run from the repository root with .venv active.
# bash scripts/deploy.sh plan | apply     (only "apply" writes to AWS)
set -euo pipefail
source scripts/env.sh

MODE="${1:-plan}"
REGION=us-west-2
STACK="${STACK_NAME:-${STACK:-lesson5-074f1ffaa0f2}}"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)

res() {
  aws cloudformation describe-stack-resource --region "$REGION" --stack-name "$STACK" \
    --logical-resource-id "$1" --query StackResourceDetail.PhysicalResourceId --output text
}

AUDIO=$(res AudioBucket)
TEXT=$(res TextBucket)
T_ROLE=$(aws iam get-role --role-name "$(res TranscribeRole)" --query Role.Arn --output text)
S_ROLE=$(aws iam get-role --role-name "$(res SummarizeRole)" --query Role.Arn --output text)
T_LOG=$(res TranscribeLogs)
S_LOG=$(res SummarizeLogs)

# The stack pre-created /aws/lambda/<name> log groups, so the function names must match.
[[ "$T_LOG" == /aws/lambda/* && "$S_LOG" == /aws/lambda/* ]] || { echo "Unexpected log group names"; exit 1; }
T_FN="${T_LOG#/aws/lambda/}"
S_FN="${S_LOG#/aws/lambda/}"

# Environment variables. Edit SUMMARIZE_ENV if summarize.py expects different names.
TRANSCRIBE_ENV="INPUT_BUCKET=$AUDIO,OUTPUT_BUCKET=$TEXT"
MODEL_ID=$(PYTHONPATH=. python -c "import infra.stack as s; print('us.' + s.MODEL)")
SUMMARIZE_ENV="BEDROCK_MODEL_ID=$MODEL_ID"

echo "Stack:      $STACK ($REGION)"
echo "Audio:      $AUDIO"
echo "Text:       $TEXT"
echo "Transcribe: $T_FN  <- s3://$AUDIO/incoming/*.mp3"
echo "Summarize:  $S_FN  <- s3://$TEXT/transcripts/*.json"
if [[ "$MODE" != apply ]]; then
  echo "Plan only. Run: bash scripts/deploy.sh apply"
  exit 0
fi

package() {  # $1 = module name in src/
  mkdir -p build
  rm -f "build/$1.zip"
  (cd src && python -m zipfile -c "../build/$1.zip" "$1.py")
}

deploy_fn() {  # fn module role timeout memory env
  local fn=$1 mod=$2 role=$3 timeout=$4 mem=$5 env=$6
  package "$mod"
  if aws lambda get-function --region "$REGION" --function-name "$fn" >/dev/null 2>&1; then
    aws lambda update-function-code --region "$REGION" --function-name "$fn" \
      --zip-file "fileb://build/$mod.zip" >/dev/null
    aws lambda wait function-updated-v2 --region "$REGION" --function-name "$fn"
    aws lambda update-function-configuration --region "$REGION" --function-name "$fn" \
      --timeout "$timeout" --memory-size "$mem" --environment "Variables={$env}" >/dev/null
    aws lambda wait function-updated-v2 --region "$REGION" --function-name "$fn"
  else
    aws lambda create-function --region "$REGION" --function-name "$fn" \
      --runtime python3.13 --role "$role" --handler "$mod.lambda_handler" \
      --zip-file "fileb://build/$mod.zip" --timeout "$timeout" --memory-size "$mem" \
      --environment "Variables={$env}" >/dev/null
    aws lambda wait function-active-v2 --region "$REGION" --function-name "$fn"
  fi
  echo "Deployed $fn"
}

allow_s3() {  # fn bucket statement-id
  local out
  out=$(aws lambda add-permission --region "$REGION" --function-name "$1" \
    --statement-id "$3" --action lambda:InvokeFunction --principal s3.amazonaws.com \
    --source-arn "arn:aws:s3:::$2" --source-account "$ACCOUNT" 2>&1) \
    || grep -q ResourceConflictException <<<"$out" || { echo "$out"; exit 1; }
}

notify() {  # bucket fn prefix suffix
  local arn
  arn=$(aws lambda get-function-configuration --region "$REGION" --function-name "$2" \
    --query FunctionArn --output text)
  aws s3api put-bucket-notification-configuration --bucket "$1" --notification-configuration \
    "{\"LambdaFunctionConfigurations\":[{\"LambdaFunctionArn\":\"$arn\",\"Events\":[\"s3:ObjectCreated:*\"],\"Filter\":{\"Key\":{\"FilterRules\":[{\"Name\":\"prefix\",\"Value\":\"$3\"},{\"Name\":\"suffix\",\"Value\":\"$4\"}]}}}]}"
  echo "Trigger: s3://$1/$3*$4 -> $2"
}

deploy_fn "$T_FN" transcribe "$T_ROLE" 60  256 "$TRANSCRIBE_ENV"
deploy_fn "$S_FN" summarize  "$S_ROLE" 300 512 "$SUMMARIZE_ENV"

allow_s3 "$T_FN" "$AUDIO" s3-audio-invoke
allow_s3 "$S_FN" "$TEXT"  s3-text-invoke

notify "$AUDIO" "$T_FN" incoming/    .mp3
notify "$TEXT"  "$S_FN" transcripts/ .json
echo "DEPLOY COMPLETE"