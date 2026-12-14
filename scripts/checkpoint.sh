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
