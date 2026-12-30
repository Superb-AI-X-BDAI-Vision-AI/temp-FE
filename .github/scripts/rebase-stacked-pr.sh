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

rebase_commands() {
  printf 'git switch %q\ngit pull --rebase\ngit rebase --onto %q %s\ngit push --force-with-lease\n' "$1" "origin/$2" "$3"
}

# 하위 PR은 부모의 이전 커밋을 기준으로 옮겨야 부모 커밋이 중복되지 않는다.
child_commands() {
  local parent=$1 old_tip=$2 rows ref tip
  rows=$(list_prs "$parent")

  while IFS=$'\t' read -r _ ref _ <&3; do
    [ -n "$ref" ] || continue
    tip=$(git rev-parse "refs/remotes/origin/$ref")
    echo
    rebase_commands "$ref" "$parent" "$(git merge-base "$old_tip" "$tip")"
    child_commands "$ref" "$tip"
  done 3<<<"$rows"
}

report_failure() {
  local number=$1 ref=$2 tip=$3 cutoff=$4 new_base=$5 commands children
  commands=$(rebase_commands "$ref" "$new_base" "$cutoff")
  children=$(child_commands "$ref" "$tip")
  [ -z "$children" ] || children="

이 PR을 **머지하기 전에** 위에 쌓인 PR도 순서대로 옮겨 주세요.

\`\`\`
$children
\`\`\`"

  gh pr comment "$number" -R "$REPO" --body "⚠️ 아래 PR이 머지됐지만 이 브랜치를 자동으로 rebase하지 못했습니다. 충돌을 직접 풀어 주세요.

\`\`\`
git fetch origin
$commands
\`\`\`$children"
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
      gh workflow run ci-pull-request.yml -R "$REPO" --ref "$ref" || {
        echo "::error::#$number $ref: CI 실행 요청 실패"
        failed=1
      }
      restack "$tip" "$ref" "$ref"
    else
      echo "::warning::#$number $ref: 자동 rebase 실패"
      retarget "$number" "$current" "$new_base"
      report_failure "$number" "$ref" "$tip" "$cutoff" "$new_base"
    fi
  done 3<<<"$rows"
}

failed=0
git fetch -q origin '+refs/heads/*:refs/remotes/origin/*' "refs/pull/$PR_NUMBER/head"
restack "$HEAD_SHA" "$BASE_REF" "$HEAD_REF" "$BASE_REF"
exit "$failed"
