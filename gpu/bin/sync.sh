#!/usr/bin/env bash
# 서버 브랜치(srv/<서버>)를 최신 main 위로 다시 얹고(rebase), 필요하면 확인 실행을 합니다.
# main 서버의 ops/sync.sh 가 main을 이 저장소로 보낸 뒤 호출합니다. 이 서버에서 직접 실행해도 됩니다.
# 사용법: sync.sh [--smoke auto|always|never] [--gpus <확인 실행에 쓸 GPU>|none]
#   auto: main이 바뀌어 rebase했을 때만 확인 실행. GPU 를 안 주면 확인 실행은 GPU 없이(none) 합니다.
# 마지막 줄 (main 서버가 읽음):
#   OK <srv 커밋> <main 커밋> <rebased|uptodate> <smoke 결과>
#   DIRTY | REBASE_IN_PROGRESS | WRONG_BRANCH | CONFLICT | SMOKE_FAIL  (+ 설명은 그 위 줄들)
source "$(dirname "$0")/common.sh"
mode=auto; sgpus=none
while [ $# -gt 0 ]; do
  case "$1" in --smoke) mode="$2"; shift 2 ;; --gpus) sgpus="$2"; shift 2 ;; *) shift ;; esac
done
cd "$REPO" || { echo "저장소 없음: $REPO"; echo "NO_REPO"; exit 2; }
git rev-parse -q --verify "refs/heads/$MAIN_BRANCH" >/dev/null || { echo "main 브랜치($MAIN_BRANCH) 없음"; echo "NO_MAIN"; exit 2; }

if [ -d "$(git rev-parse --git-path rebase-merge)" ] || [ -d "$(git rev-parse --git-path rebase-apply)" ]; then
  echo "진행 중인 rebase가 있습니다 (이 서버의 Claude가 충돌을 해결하는 중일 수 있음)."
  echo "REBASE_IN_PROGRESS"; exit 2
fi
cur=$(git rev-parse --abbrev-ref HEAD)
[ "$cur" = "$SRV_BRANCH" ] || { echo "현재 브랜치가 $cur 입니다 ($SRV_BRANCH 이어야 함)"; echo "WRONG_BRANCH"; exit 2; }
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "커밋되지 않은 변경이 있습니다 (작업 중이거나 커밋을 잊었을 수 있음):"
  git status --short --untracked-files=no | head -n 20
  echo "DIRTY"; exit 2
fi

changed=0
if git merge-base --is-ancestor "$MAIN_BRANCH" HEAD; then
  how=uptodate
else
  log="$HUB/state/rebase.log"
  git -c rerere.enabled=true -c rerere.autoUpdate=true rebase "$MAIN_BRANCH" > "$log" 2>&1
  # rerere가 예전 해결 방법으로 충돌을 모두 풀었으면 계속 진행합니다.
  for i in $(seq 1 100); do
    [ -d "$(git rev-parse --git-path rebase-merge)" ] || [ -d "$(git rev-parse --git-path rebase-apply)" ] || break
    unmerged=$(git diff --name-only --diff-filter=U)
    if [ -n "$unmerged" ]; then
      subj=$(git log -1 --format=%s REBASE_HEAD 2>/dev/null)
      git rebase --abort >/dev/null 2>&1
      echo "충돌: 커밋 '$subj' 을 새 main 위에 적용하다 아래 파일에서 충돌 (rebase는 취소, 브랜치는 원래 상태)"
      echo "$unmerged" | sed 's/^/  /'
      echo "CONFLICT"; exit 3
    fi
    GIT_EDITOR=true git -c rerere.enabled=true -c rerere.autoUpdate=true rebase --continue >> "$log" 2>&1 \
      || GIT_EDITOR=true git rebase --skip >> "$log" 2>&1 || true
  done
  how=rebased; changed=1
fi

smoke=skipped
if [ "$mode" = always ] || { [ "$mode" = auto ] && [ "$changed" = 1 ]; }; then
  if [ -f "$REPO/.server/smoke.sh" ]; then
    if out=$(bash "$HUB/bin/smoke.sh" --gpus "$sgpus" 2>&1); then smoke=passed
    else
      echo "확인 실행(.server/smoke.sh) 실패:"; echo "$out" | tail -n 40
      echo "SMOKE_FAIL"; exit 4
    fi
  else
    smoke=none
  fi
fi
echo "OK $(git rev-parse --short HEAD) $(git rev-parse --short "$MAIN_BRANCH") $how $smoke"
