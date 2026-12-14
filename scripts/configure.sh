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
