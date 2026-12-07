#!/usr/bin/env bash
# 서버 동기화: main 을 GPU 서버 저장소로 보내고, 그 서버에서 srv/<서버> 를 새 main 위로 rebase, 확인 실행,
# 끝나면 서버 브랜치를 main 서버로 가져옵니다(백업·비교). run.sh 가 정식 실행 전에 자동으로 호출합니다.
# 사용법: ops/sync.sh <서버> [--smoke auto|always|never] [--gpus <확인 실행에 쓸 허가 GPU>|none]
#   GPU 를 안 주면 확인 실행은 GPU 없이 합니다 (run.sh 는 그 실행의 GPU 를 넘김).
# 종료 코드: 0 성공, 2 작업본 상태 문제(DIRTY 등), 3 충돌, 4 확인 실행 실패, 1 기타
# 2~4 는 그 서버의 Claude 에게 맡길 일입니다 (ops/ask.sh).
source "$(dirname "$0")/lib.sh"
load_server "$1"; shift
smoke=auto; sgpus=none
while [ $# -gt 0 ]; do
  case "$1" in --smoke) smoke="$2"; shift 2 ;; --gpus) sgpus="$2"; shift 2 ;; *) die "알 수 없는 옵션: $1" ;; esac
done
[[ "$sgpus" =~ ^(none|[0-9]+(,[0-9]+)*)$ ]] || die "--gpus 형식: 2,3 또는 none"
[ -n "$(hgit status --porcelain --untracked-files=no)" ] && info "(참고: main 저장소에 커밋 안 된 변경이 있습니다. 커밋된 것만 보냅니다)"
cur=$(hgit rev-parse --abbrev-ref HEAD)
[ "$cur" = "$MAIN_BRANCH" ] || info "(참고: main 저장소의 현재 브랜치가 $cur 입니다. 보내는 것은 $MAIN_BRANCH 브랜치입니다)"

hgit push -q "$SERVER" "refs/heads/$MAIN_BRANCH:refs/heads/$MAIN_BRANCH" \
  || die "[$SERVER] main 전송 실패 (ops/setup.sh $SERVER 를 먼저 실행했는지, GPU 서버의 main 이 바뀌지 않았는지 확인)"
out=$(rbash_t $(( SMOKE_TIMEOUT + 120 )) 'bash "$1/bin/sync.sh" --smoke "$2" --gpus "$3"' "$REMOTE_BASE" "$smoke" "$sgpus" 2>&1); rc=$?
fetch_branch
last=$(tail -n1 <<<"$out")
case "$last" in
  OK\ *)
    read -r _ srvh mainh how sm <<<"$last"
    echo "[$SERVER] 동기화 완료: srv/$SERVER=$srvh main=$mainh ($( [ "$how" = rebased ] && echo "새 main 위로 rebase" || echo "이미 최신"), 확인 실행: $sm)"
    [ "$sm" = none ] && echo "  (확인 실행 없음: 그 서버에 .server/smoke.sh 가 없습니다. SETUP.md 참고)"
    exit 0 ;;
esac
echo "[$SERVER] 동기화 멈춤: ${last:-응답 없음}"
sed '$d' <<<"$out" | sed 's/^/  /'
case "$last" in
  DIRTY|REBASE_IN_PROGRESS|WRONG_BRANCH)
    echo "→ 그 서버의 작업본 상태 문제입니다. 사용자가 그 서버에서 작업 중인지 먼저 확인하고, 아니면 ops/ask.sh $SERVER 로 정리(커밋 또는 원상복구)를 맡기세요."; exit 2 ;;
  CONFLICT)
    echo "→ ops/ask.sh $SERVER \"srv/$SERVER 를 main 위로 rebase 하다 위 파일에서 충돌. CLAUDE.md 의 충돌 해결 절차로 해결하고 bin/smoke.sh 로 확인\""; exit 3 ;;
  SMOKE_FAIL)
    echo "→ 새 main 에서 이 서버의 확인 실행이 실패했습니다. 공통 버그면 main 에서 고치고, 이 서버만의 문제면 ops/ask.sh $SERVER 로 맡기세요."; exit 4 ;;
esac
[ $rc -eq 124 ] && echo "(시간 제한 초과)"
exit 1
