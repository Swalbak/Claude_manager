#!/usr/bin/env bash
# 디버그 실행 (작업 세션용). 작업본(repo/)에서 .server/env.sh 를 적용하고 시간 제한을 걸어 짧게 실행합니다.
# 사용법: dbg.sh --gpus 2|2,3|none [--timeout 초] [--tail 줄수] -- <명령>
#   명령은 python, python3, torchrun, accelerate, deepspeed, pytest, bash .server/ 로 시작해야 합니다. python -c 는 안 됩니다.
#   --gpus 는 필수: main 이 지시문에 적어 준 사용 가능 GPU 중에서 고름 (자동 선택 없음). 출력: RUNS_ROOT/_debug/<시각>/output.log
source "$(dirname "$0")/common.sh"
timeout_s=600; gpus=""; tailn=150
while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) timeout_s="$2"; shift 2 ;;
    --gpus) gpus="$2"; shift 2 ;;
    --tail) tailn="$2"; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
[ $# -gt 0 ] || { sed -n '3,5p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
if [ $# -eq 1 ]; then CMD="$1"; else CMD="$(printf '%q ' "$@")"; fi
read -r first second _ <<< "$CMD"
case "$first" in
  python|python3|torchrun|accelerate|deepspeed|pytest) ;;
  bash) [[ "$second" == .server/* ]] || { echo "bash 는 .server/ 안의 스크립트만 실행할 수 있습니다"; exit 2; } ;;
  *) echo "허용되지 않은 명령: $first"; exit 2 ;;
esac
if [[ "$first" == python* && "$second" == "-c" ]]; then
  echo "python -c 는 쓰지 않습니다. 재현 스크립트를 파일로 만들어 실행하세요."; exit 2
fi
exec 8>"$HUB/state/dbg.lock"
flock -n 8 || { echo "다른 디버그 실행이 진행 중입니다. 끝난 뒤 다시 실행하세요."; exit 2; }

check_gpus_arg "$gpus"
[ "$gpus" = none ] && export CUDA_VISIBLE_DEVICES="" || export CUDA_VISIBLE_DEVICES="$gpus"
out="$RUNS_ROOT/_debug/$(date +%Y%m%d-%H%M%S)"; mkdir -p "$out"
export RUN_DIR="$out" HUB_RUN_NAME="_debug" CMD
echo "[dbg] gpus=$gpus timeout=${timeout_s}s 전체 로그=$out/output.log (마지막 ${tailn}줄만 표시)"
cd "$REPO" || exit 2
setsid timeout -k 10 "$timeout_s" bash -c '
  if [ -f .server/env.sh ]; then source .server/env.sh || { echo "[dbg] .server/env.sh 실패"; exit 98; }; fi
  exec bash -c "$CMD"' > "$out/output.log" 2>&1 < /dev/null
rc=$?
clean_tail "$out/output.log" "$tailn"
[ "$rc" -eq 124 ] && echo "[dbg] 시간 제한(${timeout_s}s) 초과로 종료"
echo "[dbg] exit=$rc"
exit "$rc"
