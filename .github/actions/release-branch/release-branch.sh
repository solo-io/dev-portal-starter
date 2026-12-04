#!/usr/bin/env bash
# Creates or updates the release branch for RELEASE_TAG (v1.2.3 -> v1.2.x) and
# pushes it. An update merges main but keeps the branch's own .github/workflows/,
# since the job token can't push workflow changes.
#
# Run from the repo root, with origin set.
# Writes to GITHUB_OUTPUT: branch, and left-out (space-separated workflow files
# whose changes on main were not taken). Writes a notice to GITHUB_STEP_SUMMARY.
# Exit codes: 0 pushed; 3 pushed, but workflow changes were left out; else failed
# (including a merge conflict outside .github/workflows/).
set -euo pipefail

readonly workflows=.github/workflows
readonly left_out_rc=3

output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
  fi
}

notice() {
  local branch=$1 files=$2 msg
  msg="$branch kept its own workflow files; main's changes to $(printf '%s\n' "$files" | paste -sd, - | sed 's/,/, /g') were left out. Apply them to $branch by hand, or move what the release needs bumped out of $workflows/."
  msg=${msg//%/%25}
  echo "::error title=Workflow changes left out of $branch::$msg"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "### Workflow changes left out of \`$branch\`"
      echo
      echo "The job token can't push changes to \`$workflows/\`, so \`$branch\` kept its own copies of these files instead of main's:"
      echo
      printf '%s\n' "$files" | sed "s/.*/- \`&\`/"
      echo
      echo "The branch was pushed. The image is built and pushed next, then the run fails so you're notified. To finish the release, either:"
      echo
      echo "1. apply these changes to \`$branch\` by hand, or"
      echo "2. move whatever the release needs bumped out of \`$workflows/\`."
    } >>"$GITHUB_STEP_SUMMARY"
  fi
}

main() {
  local tag=${RELEASE_TAG:?RELEASE_TAG is required}
  local branch pre rc left_out msg
  branch=$(printf '%s\n' "$tag" | sed 's|\.[0-9]*$|.x|')
  output branch "$branch"

  if [ -z "$(git ls-remote --heads origin "$branch")" ]; then
    echo "Branch $branch does not exist, so it will be created."
    git checkout -b "$branch"
    git push --set-upstream origin "$branch"
    return 0
  fi

  echo "Branch $branch exists, so it will be updated."
  git fetch origin main "$branch"
  git checkout -B "$branch" "origin/$branch"
  pre=$(git rev-parse HEAD)
  rc=0
  git merge --no-ff --no-commit -X theirs --allow-unrelated-histories origin/main || rc=$?
  if ! git rev-parse -q --verify MERGE_HEAD >/dev/null; then
    [ "$rc" -eq 0 ] || return "$rc"
    git push origin "$branch"
    return 0
  fi

  # What the merge took or conflicted on from main's workflows.
  left_out=$({
    git diff --name-only "$pre" -- "$workflows"
    git ls-files -u -- "$workflows" | cut -f2
  } | sort -u)

  # Keep the branch's workflows; this also resolves conflicts there.
  git rm -r -q -f --ignore-unmatch -- "$workflows"
  if git cat-file -e "$pre:$workflows" 2>/dev/null; then
    git checkout "$pre" -- "$workflows"
  fi
  if [ -n "$(git ls-files -u)" ]; then
    echo "::error title=Merge conflict in $branch::main doesn't merge into $branch cleanly: $(git ls-files -u | cut -f2 | sort -u | paste -sd' ' -)"
    return 1
  fi

  msg=$(cat "$(git rev-parse --git-path MERGE_MSG)")
  if [ -z "$left_out" ]; then
    git commit -q --cleanup=strip -m "$msg"
    git push origin "$branch"
    return 0
  fi
  git commit -q --cleanup=strip -m "$msg" \
    -m "Kept $branch's workflow files; left out main's changes to:" \
    -m "$left_out"
  git push origin "$branch"

  notice "$branch" "$left_out"
  output left-out "$(printf '%s\n' "$left_out" | paste -sd' ' -)"
  return "$left_out_rc"
}

# One line: git replaces this file mid-run.
main "$@"; exit
