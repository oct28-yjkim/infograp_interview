#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
fixture_source="$repo_root/fixtures/issue-2014"
work_root="${REPRO_2014_WORK_DIR:-$HOME/workspace/gcl-2014-reproduction}"
upstream=https://github.com/firecow/gitlab-ci-local.git
baseline=ee59143a698245ac96614579ddafd8c96da9c618
helper_image=firecow/gitlab-ci-local-util@sha256:1dc43cf4d8a4637a7da45eb95e14a97c750fbc9f1d45099bbd9f8ad6f0830778
state=.gitlab-ci-local

if (( $# > 1 )); then
  printf 'Usage: bash reproduce-2014.sh [upstream-checkout]\n' >&2
  exit 2
fi
for tool in git node bun docker rsync; do
  if ! command -v "$tool" >/dev/null; then
    printf '%s is required on PATH. See README.md for the environment.\n' "$tool" >&2
    exit 2
  fi
done
if [[ ! -x /usr/bin/time ]]; then
  printf '/usr/bin/time is required. On Ubuntu, install the time package.\n' >&2
  exit 2
fi

printf 'Run date (KST): %s\n' "$(TZ=Asia/Seoul date -Iseconds)"
awk -F '"' '/^PRETTY_NAME=/{print $2}' /etc/os-release
uname -m
printf 'Node: %s\nBun: %s\n' "$(node --version)" "$(bun --version)"
printf 'Docker context: %s\n' "$(docker context show)"
docker version --format 'Docker server: {{.Server.Version}}'

mkdir -p "$work_root"
run_dir=$(mktemp -d "$(cd -- "$work_root" && pwd -P)/run.XXXXXXXX")
printf '\nRun directory: %s\n' "$run_dir"
if (( $# == 1 )); then
  checkout=$(cd -- "$1" && pwd -P)
else
  checkout="$run_dir/upstream"
  git init -q "$checkout"
  git -C "$checkout" fetch --depth=1 "$upstream" "$baseline"
  git -C "$checkout" switch --detach -q FETCH_HEAD
fi

head=$(git -C "$checkout" rev-parse HEAD)
if [[ "$head" != "$baseline" || -n "$(git -C "$checkout" status --porcelain)" ]]; then
  printf 'A clean checkout at %s is required (current HEAD: %s).\n' "$baseline" "$head" >&2
  exit 2
fi

job_image=$(awk '$1 == "image:" {print $2; exit}' "$fixture_source/.gitlab-ci.yml")
printf 'Commit: %s\n' "$head"
printf 'Job image: %s\nHelper image: %s\n' "$job_image" "$helper_image"
(cd "$checkout" && bun install --frozen-lockfile && bun run build:node)

failed=0

make_fixture() {
  local fixture=$1 artifacts=$2
  mkdir "$fixture"
  cp "$fixture_source/.gitignore" "$fixture/.gitignore"
  sed "s|^    untracked: true$|    $artifacts|" "$fixture_source/.gitlab-ci.yml" > "$fixture/.gitlab-ci.yml"
  git -C "$fixture" init -q --initial-branch=main
  git -C "$fixture" add .gitignore .gitlab-ci.yml
  git -C "$fixture" -c user.name='Issue 2014 Repro' -c user.email='repro@example.invalid' \
    -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -qm 'Add issue 2014 fixture'
}

run_case() {
  local executor=$1 mode=$2 fixture=$3 expected_exit=$4 expected_files=$5
  shift 5
  local archive="$fixture/$state/artifacts/build" log="$run_dir/$executor-$mode.log"
  local rc=0 files=
  local -a command=(node "$checkout/dist/index.js" "$@" --state-dir "$state"
    --no-artifacts-to-source --no-color --needs test)

  printf '\n=== %s / %s ===\nCommand:' "$executor" "$mode"
  printf ' %q' "${command[@]}"
  printf '\n'
  (cd "$fixture" && /usr/bin/time -p "${command[@]}") 2>&1 | tee "$log" || rc=$?
  printf 'Pipeline exit: %s\nArchived files:\n' "$rc"
  if [[ -d "$archive" ]]; then
    files=$(find "$archive" -type f -printf '%P\n' | LC_ALL=C sort)
  fi
  printf '%s\n' "${files:-(none)}"

  if [[ "$executor" == shell ]]; then
    local build_dir="$fixture/$state/builds/build"
    printf 'Untracked files in the build directory:\n'
    git -C "$build_dir" ls-files --others -- generated.txt out/binary
    printf 'Ignore rule for out/binary:\n'
    git -C "$build_dir" check-ignore -v -- out/binary
  fi
  if [[ "$rc" != "$expected_exit" || "$files" != "$expected_files" ]]; then
    printf 'Unexpected result for %s / %s.\n' "$executor" "$mode" >&2
    failed=1
  fi
  if ! grep -Fq '> build verified generated.txt and out/binary' "$log"; then
    printf 'Missing build confirmation for %s / %s.\n' "$executor" "$mode" >&2
    failed=1
  fi
  if [[ "$mode" == untracked ]] && ! grep -Fq 'artifacts from build was empty' "$log"; then
    printf 'Missing empty artifact warning for %s.\n' "$executor" >&2
    failed=1
  fi
}

for executor in shell docker; do
  bad="$run_dir/$executor-untracked"
  control="$run_dir/$executor-paths"
  make_fixture "$bad" 'untracked: true'
  make_fixture "$control" 'paths: [generated.txt, out/binary]'
  diff -u --label untracked --label paths "$bad/.gitlab-ci.yml" "$control/.gitlab-ci.yml" || [[ $? == 1 ]]
  if [[ "$executor" == shell ]]; then
    options=(--force-shell-executor --shell-isolation)
  else
    options=(--helper-image "$helper_image")
  fi
  run_case "$executor" untracked "$bad" 1 '' "${options[@]}"
  run_case "$executor" paths "$control" 0 $'generated.txt\nout/binary' "${options[@]}"
done

exit "$failed"
