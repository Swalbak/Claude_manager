#!/usr/bin/env bash
# 실험 하나를 조용히 기다렸다가, 끝나거나 감시 이벤트가 생기면 요약을 출력하고 종료합니다.
# main Claude 는 run.sh 직후 이 스크립트를 백그라운드로 실행합니다. 기다리는 동안 출력이 없고 토큰도 들지 않습니다.
# 1분마다 ssh 로 그 실행의 status 와 events.log(감시·정기 점검이 기록)를 확인합니다.
# 끝나는 경우: DONE, FAILED, 새 감시 이벤트(EVENTS), 그 서버 감시 중단(WATCHER_DOWN),
#              10분 동안 시작 안 됨(NOT_STARTED), 30분 넘게 접속 불가(UNREACHABLE), 대기 시간 초과(TIMEOUT)
# 사용법: ops/wait_run.sh <서버> <실행 이름> [--since N] [--max-hours H]
#   --since N   events.log 의 N번째 줄까지는 이미 본 것으로 침 (계속 기다릴 때 직전 요약이 알려준 값). 기본: 지금까지 전부
source "$(dirname "$0")/lib.sh"
[ $# -ge 2 ] || { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
srv="$1"; run="$2"; shift 2
since=""; maxh=72
while [ $# -gt 0 ]; do
  case "$1" in
    --since) since="$2"; shift 2 ;;
    --max-hours) maxh="$2"; shift 2 ;;
    *) die "알 수 없는 옵션: $1" ;;
  esac
done
load_server "$srv"
RUN_DIR="$RUNS_ROOT/$run"
POLL=60; DOWN_LIMIT=1800
t0=$(now); down_since=0; watcher_warned=0

probe_script=$(cat <<'EOF'
d=$1; since=$2; H=$3
echo "S:$(head -n1 "$d/status" 2>/dev/null)"
echo "W:$(head -n1 "$d/.watch" 2>/dev/null)"
hb=$(cat "$H/state/watch_heartbeat" 2>/dev/null || echo 0); echo "H:$(( $(date +%s) - ${hb%.*} ))"
n=$(cat "$d/events.log" 2>/dev/null | wc -l); echo "N:$n"
[ -n "$since" ] && [ "$n" -gt "$since" ] && tail -n +"$((since + 1))" "$d/events.log" | tail -n 20 | sed 's/^/E:/'
echo "END"
EOF
)
probe() {
  local o
  o=$(rbash_t 25 "$probe_script" "$RUN_DIR" "$since" "$REMOTE_BASE" 2>/dev/null) || return 1
  grep -q '^END$' <<<"$o" || return 1
  st=$(sed -n 's/^S://p' <<<"$o"); wv=$(sed -n 's/^W://p' <<<"$o")
  hb_age=$(sed -n 's/^H://p' <<<"$o"); nev=$(sed -n 's/^N://p' <<<"$o")
  evs=$(sed -n 's/^E://p' <<<"$o")
}

details_script=$(cat <<'EOF'
d=$1; H=$2
clean() { tail -c 300000 "$1" 2>/dev/null | tr '\r' '\n' | grep -v '^[[:space:]]*$' | tail -n "$2" | cut -c1-300; }
st=$(awk '{print $1; exit}' "$d/status" 2>/dev/null)
if [ -f "$d/metrics.jsonl" ]; then echo "--- metrics.jsonl 요약 ---"; python3 "$H/bin/metrics_summary.py" "$d/metrics.jsonl" 5 2>/dev/null | head -n 20; fi
if [ "$st" = DONE ]; then
  echo "--- metrics.json ---"; head -c 2000 "$d/metrics.json" 2>/dev/null || echo "(없음)"; echo
  echo "--- stdout.log 마지막 10줄 ---"; clean "$d/stdout.log" 10
else
  echo "--- stderr.log 마지막 30줄 ---"; clean "$d/stderr.log" 30
  echo "--- stdout.log 마지막 10줄 ---"; clean "$d/stdout.log" 10
fi
[ -f "$d/review.log" ] && { echo "--- 정기 점검 최근 3회 ---"; tail -n 3 "$d/review.log" | while IFS=$'\t' read -r t v s c; do echo "$(date -d "@$t" '+%m-%d %H:%M') $v $s ($c)"; done; }
true
EOF
)

final() {
  local kind="$1"
  echo "== [$srv] $run: $kind =="
  [ -n "$st" ] && echo "status: $st"
  [ -n "$wv" ] && [ "${wv%% *}" != OK ] && echo "현재 감시 판정: ${wv%% *} $(cut -d' ' -f3- <<<"$wv")"
  if [ -n "$evs" ]; then
    echo "새 감시 이벤트:"
    while IFS=$'\t' read -r ts typ detail; do
      [ -n "$typ" ] && echo "  $(date -d @"$ts" '+%m-%d %H:%M' 2>/dev/null) $typ: $detail"
    done <<<"$evs"
  fi
  echo "기다린 시간: $(fmt_dur $(( $(now) - t0 )))"
  case "$kind" in
    TIMEOUT)      echo "대기 시간(${maxh}h)이 지났습니다. 실험은 계속 진행 중일 수 있습니다." ;;
    UNREACHABLE)  echo "$(fmt_dur $DOWN_LIMIT) 넘게 ssh 접속이 안 됩니다. 실험과 그 서버의 감시·Discord 알림은 계속될 수 있습니다." ;;
    NOT_STARTED)  echo "10분이 지나도 status 가 생기지 않았습니다. run_wrapper 가 시작되지 않았을 수 있습니다 (ops/peek.sh)." ;;
    WATCHER_DOWN) echo "그 서버의 감시(watch.py)가 ${hb_age}초 동안 갱신되지 않았습니다. 멈춤·NaN 감지가 안 됩니다. ops/setup.sh $srv 로 다시 띄우세요." ;;
  esac
  case "$kind" in
    TIMEOUT|UNREACHABLE) ;;
    *) rbash_t 30 "$details_script" "$RUN_DIR" "$REMOTE_BASE" 2>/dev/null || echo "(ssh 실패로 로그를 가져오지 못했습니다)" ;;
  esac
  echo "원격 경로: $SSH_HOST:$RUN_DIR"
  case "${st%% *}" in
    DONE|FAILED) ;;
    *) echo "계속 기다리려면: ops/wait_run.sh $srv $run --since ${nev:-0}  (백그라운드)" ;;
  esac
  echo "더 조사하려면: ops/peek.sh $srv $run, 또는 ops/ask.sh $srv \"...\""
  exit 0
}

while :; do
  el=$(( $(now) - t0 ))
  if probe; then
    down_since=0
    if [ -z "$since" ]; then since="$nev"; evs=""; fi
    case "${st%% *}" in DONE|FAILED) final "${st%% *}" ;; esac
    if [ -n "$evs" ]; then final EVENTS; fi
    if [ "${hb_age:-0}" -gt 300 ] && [ "$watcher_warned" = 0 ] && [ -n "$st" ]; then watcher_warned=1; final WATCHER_DOWN; fi
    if [ -z "$st" ] && (( el > 600 )); then final NOT_STARTED; fi
  else
    (( down_since == 0 )) && down_since=$(now)
    if (( $(now) - down_since > DOWN_LIMIT )); then st=""; wv=""; evs=""; final UNREACHABLE; fi
  fi
  if (( el > maxh * 3600 )); then final TIMEOUT; fi
  sleep "$POLL"
done
