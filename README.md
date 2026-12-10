# gitlab-ci-local #2014 작업 기록

`gitlab-ci-local`에서 `artifacts:untracked: true`를 설정하면 `build`가 만든 파일이 다음 잡으로 전달되지 않는 문제를 재현하고 수정안을 제출했다. 핵심 검증은 `build`가 만든 두 파일이 아티팩트 보관 디렉터리에 저장되고, `needs: [build]`를 선언한 `test`가 두 파일의 내용을 읽는지 확인하는 것이다. [이슈 #2014](https://github.com/firecow/gitlab-ci-local/issues/2014) · [Draft PR #2025](https://github.com/firecow/gitlab-ci-local/pull/2025)

## 작업 내역

1. **재현.** 일반 미추적 파일인 `generated.txt`와 `.gitignore` 규칙에 걸리는 `out/binary`를 만드는 최소 파이프라인을 구성했다. Shell 격리와 Docker에서 `untracked`와 명시적 `paths`를 비교했다.
2. **원인 분석.** 설정은 스키마를 통과했다. 잡 종료 후 `copyArtifactsOut`은 `paths`와 dotenv 보고서가 비어 있으면 반환해, 미추적 파일이 보관 단계로 넘어가지 않았다.
3. **수정.** 잡의 작업 디렉터리에서 `git ls-files --others -z`로 미추적 파일을 찾고 `paths`와 합친 뒤 `exclude`를 적용했다. 격리 복사본에 Git 메타데이터가 없을 때는 원본 추적 경로로 임시 Git 인덱스를 구성했다. Docker 수집 헬퍼 이미지에는 Git을 추가했다.
4. **검증 및 PR.** 회귀 테스트 두 건의 수정 전 실패와 수정 후 통과를 확인했다. 관련 통합 테스트 19개, 타입 검사, 린트, Node·Bun 빌드를 검증한 뒤 업스트림에 수정안을 올렸다. [기준 수집 코드](https://github.com/firecow/gitlab-ci-local/blob/ee59143a698245ac96614579ddafd8c96da9c618/src/job.ts#L1502-L1556) · [PR 변경 파일](https://github.com/firecow/gitlab-ci-local/pull/2025/files)

## 실행 결과

| 실행 환경 | 설정 | 수정 전 | 수정 후 |
| --- | --- | --- | --- |
| Shell 격리 | `untracked: true` | `build` 성공, `test` 실패 · 보관 파일 0개 | 두 잡 성공 · 보관 파일 2개 |
| Shell 격리 | `paths` | 두 잡 성공 · 보관 파일 2개 | 두 잡 성공 · 보관 파일 2개 |
| Docker | `untracked: true` | `build` 성공, `test` 실패 · 보관 파일 0개 | 두 잡 성공 · 보관 파일 2개 |
| Docker | `paths` | 두 잡 성공 · 보관 파일 2개 | 두 잡 성공 · 보관 파일 2개 |

수정 후 Docker는 Git을 포함해 재빌드한 헬퍼를 `--helper-image`로 지정해 확인했다. 기본 Docker 실행에 적용하려면 업데이트된 헬퍼 이미지를 배포해야 한다. [PR의 Docker 배포 항목](https://github.com/firecow/gitlab-ci-local/pull/2025)

## 빠르게 재현하기

검증 환경은 **WSL2 Ubuntu 24.04.2 LTS · Node v24.14.0 · Bun 1.4.5 · Docker Engine 28.0.1**이다. Bash에서 Git, rsync, GNU time, Node, Bun을 실행할 수 있고 Docker 데몬에 연결되어 있어야 한다.

```bash
git clone https://github.com/oct28-yjkim/infograp_interview.git
cd infograp_interview
bash reproduce-2014.sh
```

스크립트는 고정한 업스트림 커밋을 받아 빌드하고 네 조합을 실행한다. 출력의 `Run directory`에서 재현용 Git 저장소와 조합별 로그를 확인할 수 있다. [환경·실행 명령·수정 후 검증](REPRODUCTION.md) · [재현용 CI 설정](fixtures/issue-2014/.gitlab-ci.yml)
