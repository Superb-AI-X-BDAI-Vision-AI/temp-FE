#!/usr/bin/env bash
set -euo pipefail
shopt -s inherit_errexit

list_prs() {
  gh api --paginate -X GET "repos/$REPO/pulls" -f state=open -f base="$1" -f per_page=100 \
    --jq '.[] | select(.head.repo.full_name == .base.repo.full_name) | [.number, .head.ref, .base.ref] | @tsv'
}

retarget() {
  local number=$1 current=$2 new_base=$3
  [ "$current" = "$new_base" ] || gh api -X PATCH "repos/$REPO/pulls/$number" -f base="$new_base" --silent
}

report_failure() {
  local number=$1 ref=$2 cutoff=$3 new_base=$4
  gh pr comment "$number" -R "$REPO" --body "⚠️ 아래 PR이 머지됐지만 이 브랜치를 자동으로 rebase하지 못했습니다. 충돌을 직접 풀어 주세요.

\`\`\`
git fetch origin
git switch \"$ref\"
git pull --rebase
git rebase --onto \"origin/$new_base\" $cutoff
git push --force-with-lease
\`\`\`"
}


rebase_and_push() {
  local ref=$1 tip=$2 cutoff=$3 new_base=$4 expected
  expected=$(git merge-tree --write-tree --merge-base="$cutoff" "origin/$new_base" "$tip") || return 1
  git checkout -q --detach "$tip" || return 1
  git rebase -q --onto "origin/$new_base" "$cutoff" || { git rebase --abort; return 1; }
  [ "$(git rev-parse 'HEAD^{tree}')" = "$expected" ] || return 1
  git push -q --force-with-lease="refs/heads/$ref:$tip" origin "HEAD:refs/heads/$ref"
}

restack() {
  local old_sha=$1 new_base=$2 rows number ref current tip cutoff
  shift 2
  rows=$(for base in "$@"; do list_prs "$base"; done)

  while IFS=$'\t' read -r number ref current <&3; do
    [ -n "$number" ] || continue
    tip=$(git rev-parse "refs/remotes/origin/$ref")
    cutoff=$(git merge-base "$old_sha" "$tip")

    if git merge-base --is-ancestor "$cutoff" "origin/$new_base"; then
      retarget "$number" "$current" "$new_base"
      continue
    fi

    if rebase_and_push "$ref" "$tip" "$cutoff" "$new_base"; then
      echo "#$number $ref: $new_base 위로 rebase 완료"
      retarget "$number" "$current" "$new_base"
      gh workflow run ci-pull-request.yml -R "$REPO" --ref "$ref"
      restack "$tip" "$ref" "$ref"
    else
      echo "::warning::#$number $ref: 자동 rebase 실패"
      retarget "$number" "$current" "$new_base"
      report_failure "$number" "$ref" "$cutoff" "$new_base"
    fi
  done 3<<<"$rows"
}

git fetch -q origin '+refs/heads/*:refs/remotes/origin/*' "refs/pull/$PR_NUMBER/head"
restack "$HEAD_SHA" "$BASE_REF" "$HEAD_REF" "$BASE_REF"
