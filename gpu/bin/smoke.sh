#!/usr/bin/env bash
# 확인 실행: 작업본(repo/)에서 .server/env.sh 를 적용하고 .server/smoke.sh 를 시간 제한 안에서 실행합니다.
# sync.sh 가 rebase 뒤에 호출하고, 작업 세션이 .server/ 를 만든 뒤 시험할 때도 씁니다.
# 사용법: smoke.sh --gpus <허가받은 GPU>|none     (자동 선택 없음)
# 출력은 RUNS_ROOT/_smoke/<시각>/output.log 에 저장되고 마지막 40줄을 보여줍니다.
source "$(dirname "$0")/common.sh"
gpus=""; [ "$1" = "--gpus" ] && gpus="$2"
[ -f "$REPO/.server/smoke.sh" ] || { echo "$REPO/.server/smoke.sh 없음"; exit 2; }
check_gpus_arg "$gpus"
[ "$gpus" = none ] && export CUDA_VISIBLE_DEVICES="" || export CUDA_VISIBLE_DEVICES="$gpus"
out="$RUNS_ROOT/_smoke/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$out"
export RUN_DIR="$out" HUB_RUN_NAME="_smoke"
t="${SMOKE_TIMEOUT:-600}"
echo "[smoke] gpus=$gpus timeout=${t}s log=$out/output.log"
cd "$REPO" || exit 2
setsid timeout -k 10 "$t" bash -c '
  if [ -f .server/env.sh ]; then source .server/env.sh || { echo "[smoke] .server/env.sh 실패"; exit 98; }; fi
  bash .server/smoke.sh' > "$out/output.log" 2>&1 < /dev/null
rc=$?
clean_tail "$out/output.log" 40
[ "$rc" -eq 124 ] && echo "[smoke] 시간 제한(${t}s) 초과"
echo "[smoke] exit=$rc"
exit "$rc"
