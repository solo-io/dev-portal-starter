#!/usr/bin/env bash
# Runs release-branch.sh against a throwaway origin. Usage: test.sh
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/release-branch.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

failures=0
fail() { echo "FAIL: $*"; failures=$((failures + 1)); }
check() { local name=$1; shift; if "$@"; then echo "ok: $name"; else fail "$name"; fi; }

git init -q --bare -b main "$tmp/origin.git"
git init -q -b main "$tmp/dev"
dev() { git -C "$tmp/dev" "$@"; }
dev remote add origin "$tmp/origin.git"
mkdir -p "$tmp/dev/.github/workflows" "$tmp/dev/app"
echo release-v1 >"$tmp/dev/.github/workflows/release.yaml"
echo e2e-v1 >"$tmp/dev/.github/workflows/e2e.yaml"
echo app-v1 >"$tmp/dev/app/file"
echo extra-v1 >"$tmp/dev/app/extra"
dev add -A
dev commit -q -m init
dev push -q origin main

# Runs the script for tag $1 in a fresh clone of main; sets rc, out, gh_output, summary.
release() {
  local clone="$tmp/run-$1"
  git clone -q "$tmp/origin.git" "$clone"
  : >"$tmp/output" && : >"$tmp/summary"
  rc=0
  out=$(cd "$clone" && env RELEASE_TAG="$1" GITHUB_OUTPUT="$tmp/output" \
    GITHUB_STEP_SUMMARY="$tmp/summary" "$script" 2>&1) || rc=$?
  gh_output=$(cat "$tmp/output")
  summary=$(cat "$tmp/summary")
}
remote_file() { git -C "$tmp/origin.git" show "$1:$2" 2>/dev/null; }
no_remote_file() { ! git -C "$tmp/origin.git" cat-file -e "$1:$2" 2>/dev/null; }
no_notice() { [ -z "$summary" ] && ! grep -q '::error' <<<"$out" && ! grep -q '^left-out=' <<<"$gh_output"; }

echo "# new branch"
release v1.0.0
check "exit 0" [ "$rc" -eq 0 ]
check "branch output" grep -qx 'branch=v1.0.x' <<<"$gh_output"
check "branch at main" [ "$(git -C "$tmp/origin.git" rev-parse v1.0.x)" = "$(git -C "$tmp/origin.git" rev-parse main)" ]
check "no notice" no_notice

echo "# update, no workflow change"
echo app-v2 >"$tmp/dev/app/file"
dev commit -q -am app-v2
dev push -q origin main
release v1.0.1
check "exit 0" [ "$rc" -eq 0 ]
check "branch has main's app change" [ "$(remote_file v1.0.x app/file)" = app-v2 ]
check "no notice" no_notice

echo "# update, main changed, added and deleted workflow files"
before=$(git -C "$tmp/origin.git" rev-parse v1.0.x)
echo app-v3 >"$tmp/dev/app/file"
echo release-v2 >"$tmp/dev/.github/workflows/release.yaml"
echo new >"$tmp/dev/.github/workflows/new.yaml"
dev rm -q .github/workflows/e2e.yaml
dev add -A
dev commit -q -m "app-v3 and workflow changes"
dev push -q origin main
release v1.0.2
check "exit 3" [ "$rc" -eq 3 ]
check "branch has main's app change" [ "$(remote_file v1.0.x app/file)" = app-v3 ]
check "branch keeps changed workflow" [ "$(remote_file v1.0.x .github/workflows/release.yaml)" = release-v1 ]
check "branch keeps deleted workflow" [ "$(remote_file v1.0.x .github/workflows/e2e.yaml)" = e2e-v1 ]
check "branch drops added workflow" no_remote_file v1.0.x .github/workflows/new.yaml
check "tip merges main" git -C "$tmp/origin.git" merge-base --is-ancestor main v1.0.x
check "no pushed commit changes workflows" \
  [ -z "$(git -C "$tmp/origin.git" log --first-parent --format=%H --diff-merges=first-parent --name-only "$before..v1.0.x" -- .github/workflows)" ]
check "error annotation" grep -q '^::error title=Workflow changes left out of v1.0.x::.*\.github/workflows/new\.yaml' <<<"$out"
for f in e2e.yaml new.yaml release.yaml; do
  check "summary lists $f" grep -qF -- "- \`.github/workflows/$f\`" <<<"$summary"
done
check "summary gives both ways out" grep -qF "apply these changes to \`v1.0.x\` by hand" <<<"$summary"
check "left-out output" grep -qx 'left-out=.github/workflows/e2e.yaml .github/workflows/new.yaml .github/workflows/release.yaml' <<<"$gh_output"

echo "# update after a left-out release, no new workflow change on main"
echo app-v4 >"$tmp/dev/app/file"
dev commit -q -am app-v4
dev push -q origin main
release v1.0.3
check "exit 0" [ "$rc" -eq 0 ]
check "branch has main's app change" [ "$(remote_file v1.0.x app/file)" = app-v4 ]
check "branch still keeps its workflow" [ "$(remote_file v1.0.x .github/workflows/release.yaml)" = release-v1 ]
check "no notice" no_notice

echo "# main edits a workflow the branch left out (modify/delete conflict)"
echo new-v2 >"$tmp/dev/.github/workflows/new.yaml"
echo app-v5 >"$tmp/dev/app/file"
dev commit -q -am "app-v5, edit new.yaml"
dev push -q origin main
release v1.0.4
check "exit 3" [ "$rc" -eq 3 ]
check "branch has main's app change" [ "$(remote_file v1.0.x app/file)" = app-v5 ]
check "branch still drops added workflow" no_remote_file v1.0.x .github/workflows/new.yaml
check "branch still keeps its workflow" [ "$(remote_file v1.0.x .github/workflows/release.yaml)" = release-v1 ]
check "left-out output" grep -qx 'left-out=.github/workflows/new.yaml' <<<"$gh_output"
check "summary lists new.yaml" grep -qF -- "- \`.github/workflows/new.yaml\`" <<<"$summary"

echo "# main deletes a workflow whose update the branch left out (modify/delete conflict)"
dev rm -q .github/workflows/release.yaml
echo app-v6 >"$tmp/dev/app/file"
dev commit -q -am "app-v6, delete release.yaml"
dev push -q origin main
release v1.0.5
check "exit 3" [ "$rc" -eq 3 ]
check "branch has main's app change" [ "$(remote_file v1.0.x app/file)" = app-v6 ]
check "branch keeps workflow main deleted" [ "$(remote_file v1.0.x .github/workflows/release.yaml)" = release-v1 ]
check "left-out output" grep -qx 'left-out=.github/workflows/release.yaml' <<<"$gh_output"
check "summary lists release.yaml" grep -qF -- "- \`.github/workflows/release.yaml\`" <<<"$summary"

echo "# conflict outside .github/workflows fails"
dev fetch -q origin
dev checkout -q -b hotfix origin/v1.0.x
echo extra-hotfix >"$tmp/dev/app/extra"
dev commit -q -am "hotfix on the release branch"
dev push -q origin HEAD:v1.0.x
dev checkout -q main
dev rm -q app/extra
dev commit -q -m "delete app/extra"
dev push -q origin main
before=$(git -C "$tmp/origin.git" rev-parse v1.0.x)
release v1.0.6
check "exit 1" [ "$rc" -eq 1 ]
check "conflict annotation" grep -q '^::error title=Merge conflict in v1.0.x::.*app/extra' <<<"$out"
check "branch not pushed" [ "$(git -C "$tmp/origin.git" rev-parse v1.0.x)" = "$before" ]

if [ "$failures" -ne 0 ]; then
  echo "$failures failure(s)"
  exit 1
fi
echo "all passed"
