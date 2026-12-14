(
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
file=scripts/configure.sh
[[ ! -L "$file" ]] || exit 1
if [[ -s "$file" ]]; then echo "Keeping $file. Review before continuing."; exit 0; fi
cat > "$file" <<'LESSON5_ENVIRONMENT_1'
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
LESSON5_ENVIRONMENT_1
echo "Prepared $file"
)