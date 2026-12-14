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
file=scripts/env.sh
[[ ! -L "$file" ]] || exit 1
if [[ -s "$file" ]]; then echo "Keeping $file. Review before continuing."; exit 0; fi
cat > "$file" <<'LESSON5_ENVIRONMENT_2'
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
LESSON5_ENVIRONMENT_2
echo "Prepared $file"
)