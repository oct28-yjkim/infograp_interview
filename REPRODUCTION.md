# gitlab-ci-local #2014 재현 및 검증

다음 절차는 같은 CI 입력에서 수정 전의 누락과 수정 후의 전달을 비교한다. 수정 전은 업스트림 `ee59143a698245ac96614579ddafd8c96da9c618`, 수정 후는 Draft PR #2025의 검증 커밋 `883f05e99c9568e7a3f7640a1c5898c21d1addb4`를 사용한다. [이슈 #2014](https://github.com/firecow/gitlab-ci-local/issues/2014) · [수정 PR #2025](https://github.com/firecow/gitlab-ci-local/pull/2025)

## 실행 환경

| 항목 | 검증한 조건 |
| --- | --- |
| Linux | WSL2 Ubuntu 24.04.2 LTS, x86_64, Bash |
| 도구 | Git, rsync, GNU time. Ubuntu에서는 `sudo apt install git rsync time`으로 설치한다. |
| 런타임 | Node v24.14.0과 Bun 1.4.5가 `PATH`에 있다. |
| Docker | Docker Engine 28.0.1. WSL에서 `docker info`로 데몬 연결을 확인한다. |
| 이미지 | 잡은 고정 digest의 Alpine을 사용한다. 수정 전은 고정 digest의 기존 헬퍼, 수정 후는 PR의 `Dockerfile`로 빌드한 후보 헬퍼를 사용한다. |

GitHub의 업스트림과 패키지·Docker 이미지 레지스트리에 접근할 수 있어야 한다. 새 실행 폴더는 기본으로 `~/workspace/gcl-2014-reproduction/`에 만든다.

## 테스트 입력과 파일 이동

```text
fixtures/issue-2014/
├── .gitignore       # out/ 한 줄
└── .gitlab-ci.yml   # build, test, Docker 잡 이미지
```

스크립트는 네 조합을 위한 독립 Git 저장소를 만든다. 처음에는 위 두 파일만 커밋한다. `build`가 `generated.txt`에 `generated`를, `out/binary`에 `built`를 써서 두 파일은 모두 미추적 상태가 된다. 두 번째 파일은 `out/` 규칙에도 걸린다.

```diff
   artifacts:
-    untracked: true
+    paths: [generated.txt, out/binary]
```

`test`는 `needs: [build]`로 아티팩트를 받아 두 파일의 내용을 읽는다. Shell 격리에서는 잡마다 별도 작업 디렉터리에서 실행한다. Docker에서는 수집 헬퍼가 `build`의 작업 볼륨을 읽고, `gitlab-ci-local`이 결과물을 호스트의 `.gitlab-ci-local/artifacts/build/`에 보관한다. 이 보관 폴더에서 `test`의 작업 공간으로 파일을 복사한다. [고정 테스트 YAML](fixtures/issue-2014/.gitlab-ci.yml) · [수집 코드](https://github.com/firecow/gitlab-ci-local/blob/ee59143a698245ac96614579ddafd8c96da9c618/src/job.ts#L1582-L1602)

## 수정 전 재현

이 저장소 루트에서 아래 명령을 실행한다. 수정 후 확인까지 이어갈 경우 같은 Bash 세션을 사용한다.

```bash
baseline_log=$(mktemp)
set -o pipefail
bash reproduce-2014.sh 2>&1 | tee "$baseline_log"
baseline_run=$(sed -n 's/^Run directory: //p' "$baseline_log")
```

Shell 격리와 Docker의 `untracked` 케이스는 `PASS build`, 빈 아티팩트 경고, `FAIL test`와 종료 코드 `1`을 출력한다. `paths` 대조군은 종료 코드 `0`으로 끝나고 보관 폴더에 두 파일이 있다. 재현 스크립트 자체는 이 네 결과가 예상과 일치하면 `0`을 반환한다.

```text
build > build verified generated.txt and out/binary
test  artifacts from build was empty
test  > cat: generated.txt: No such file or directory
 PASS  build
 FAIL  test
Pipeline exit: 1
Archived files:
(none)
```

## 수정 후 검증

PR의 검증 커밋을 가져와 같은 잡 이미지로 실행한다. Docker는 수집 헬퍼를 새로 빌드해 지정한다.

```bash
pr_sha=883f05e99c9568e7a3f7640a1c5898c21d1addb4
verify_dir=$(mktemp -d "$baseline_run/pr-2025.XXXXXXXX")
pr_checkout="$verify_dir/upstream"
helper_image=local/gcl-helper:issue-2014

git init --quiet "$pr_checkout" &&
git -C "$pr_checkout" fetch --depth=1 https://github.com/firecow/gitlab-ci-local.git "$pr_sha" &&
git -C "$pr_checkout" switch --quiet --detach FETCH_HEAD &&
test "$(git -C "$pr_checkout" rev-parse HEAD)" = "$pr_sha" &&
(cd "$pr_checkout" && bun install --frozen-lockfile && bun run build:node) &&
docker build --tag "$helper_image" - < "$pr_checkout/Dockerfile"
```

기준선 실행 때 만들었던 Git 저장소를 새 작업 폴더에 복제한다. 동일 YAML로 실행하고, 보관한 두 파일의 내용을 확인한다.

```bash
run_check() {
  local fixture=$1
  shift
  local case_dir="$verify_dir/$fixture"
  local archive="$case_dir/.gitlab-ci-local/artifacts/build"
  local generated binary

  git clone --quiet --local "$baseline_run/$fixture" "$case_dir" || return
  (cd "$case_dir" && node "$pr_checkout/dist/index.js" "$@" \
    --no-artifacts-to-source --no-color --needs test) || return
  generated=$(cat "$archive/generated.txt") || return
  binary=$(cat "$archive/out/binary") || return
  [[ "$generated" == generated && "$binary" == built ]] || return 1
  printf '%s: archived generated.txt=%s, out/binary=%s\n' "$fixture" "$generated" "$binary"
}

run_check shell-untracked --force-shell-executor --shell-isolation &&
run_check shell-paths --force-shell-executor --shell-isolation &&
run_check docker-untracked --helper-image "$helper_image" &&
run_check docker-paths --helper-image "$helper_image"
```

네 조합에서 `PASS test`와 `generated.txt=generated, out/binary=built`를 확인했다. PR의 두 회귀 테스트는 `untracked`만 설정한 경우와 `paths` 병합 및 `exclude` 적용을 검사한다. 수정 전에는 두 테스트가 보관 파일 누락으로 실패했고, 수정 후 관련 통합 테스트 19개와 타입 검사, 린트가 통과했다. [회귀 테스트 코드](https://github.com/oct28-yjkim/gitlab-ci-local/blob/883f05e99c9568e7a3f7640a1c5898c21d1addb4/tests/test-cases/artifacts-untracked/integration.test.ts)
