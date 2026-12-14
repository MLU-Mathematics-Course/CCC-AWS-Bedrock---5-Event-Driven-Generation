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
