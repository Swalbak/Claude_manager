#!/usr/bin/env bash
# 정식 실험을 감싸서 실행합니다. main 서버의 ops/run.sh 가 이 서버의 tmux 안에서 띄웁니다.
# 사용법: run_wrapper.sh <실행 디렉터리>
# 기록: status, pid(프로세스 그룹), wrapper_pid, start_time, runtime_env.txt, stdout.log, stderr.log
# 실험 프로세스에는 RUN_DIR, HUB_RUN_NAME, CUDA_VISIBLE_DEVICES (이전한 실행이면 RESUME_DIR) 가 전달되고, code/.server/env.sh 가 먼저 적용됩니다.
source "$(dirname "$0")/common.sh"
RUN_DIR="$1"
cd "$RUN_DIR" || exit 1
source "$RUN_DIR/launch.env" || exit 1     # RUN_NAME CMD GPUS

setstatus() { printf '%s\n' "$*" > "$RUN_DIR/.status.tmp" && mv -f "$RUN_DIR/.status.tmp" "$RUN_DIR/status"; }
fmt() { local s=$1; if ((s>=3600)); then printf '%dh%02dm' $((s/3600)) $((s%3600/60)); elif ((s>=60)); then printf '%dm' $((s/60)); else printf '%ds' "$s"; fi; }

echo $$ > wrapper_pid
start=$(date +%s); echo "$start" > start_time
setstatus "RUNNING start=$(date -Is)"

case "$GPUS" in
  none) export CUDA_VISIBLE_DEVICES="" ;;
  ""|all) unset CUDA_VISIBLE_DEVICES ;;
  *) export CUDA_VISIBLE_DEVICES="$GPUS" ;;
esac
export RUN_DIR CMD HUB_RUN_NAME="$RUN_NAME"
# 다른 서버에서 옮겨 온 중간 결과로 이어서 실행할 때 (ops/migrate.sh → run.sh --from)
[ -n "$RESUME_DIR" ] && export RESUME_DIR

{
  echo "host=$(hostname)"; echo "start=$(date -Is)"; echo "gpus=$GPUS"
  nvidia-smi --query-gpu=index,name,driver_version,memory.total --format=csv,noheader 2>/dev/null | sed 's/^/gpu: /'
} > runtime_env.txt

child=""
on_signal() {
  echo "[run_wrapper] 신호 $1 수신, 실험 프로세스 그룹 종료" >> "$RUN_DIR/stderr.log"
  [ -n "$child" ] && kill -TERM -- "-$child" 2>/dev/null
}
trap 'on_signal HUP' HUP; trap 'on_signal TERM' TERM; trap 'on_signal INT' INT

# 실험은 새 세션(프로세스 그룹)에서 실행합니다. pid 파일의 값이 곧 프로세스 그룹 ID입니다.
setsid bash -c '
  cd "$RUN_DIR/code" || exit 97
  if [ -f .server/env.sh ]; then source .server/env.sh || { echo "[run_wrapper] .server/env.sh 실패" >&2; exit 98; }; fi
  {
    py=$(command -v python || command -v python3)
    echo "python=$py $($py -V 2>&1)"
    $py -c "import torch; print(\"torch=\" + torch.__version__ + \" cuda=\" + str(torch.version.cuda))" 2>/dev/null
  } >> "$RUN_DIR/runtime_env.txt"
  exec bash -c "$CMD"
' > stdout.log 2> stderr.log &
child=$!
echo "$child" > pid

rc=0
while kill -0 "$child" 2>/dev/null; do wait "$child"; rc=$?; done

end=$(date +%s); dur=$((end - start))
if [ "$rc" -eq 0 ]; then state=DONE; else state=FAILED; fi
note=""
[ -f "$RUN_DIR/killed_by_user" ] && note=" (kill_run으로 종료)"
setstatus "$state exit=$rc duration=${dur}s end=$(date -Is)$note"

if [ "$state" = DONE ]; then
  msg="✅ [$SERVER] $RUN_NAME 완료 ($(fmt $dur))"
else
  last=$(clean_tail stderr.log 1)
  msg="❌ [$SERVER] $RUN_NAME 실패 exit=$rc ($(fmt $dur))$note"$'\n'"${last}"
fi
notify "$msg"
exit "$rc"
