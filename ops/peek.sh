#!/usr/bin/env bash
# 실행 하나의 지금 상태를 ssh 로 직접 봅니다 (읽기 전용).
# status, 감시 판정, 최근 이벤트, 정기 점검, 지표 요약, 로그 마지막 부분, GPU 상태
# 사용법: ops/peek.sh <서버> <실행 이름> [로그 줄 수, 기본 30]
source "$(dirname "$0")/lib.sh"
[ $# -ge 2 ] || { sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
load_server "$1"; run="$2"; n="${3:-30}"
rbash_t 60 '
d=$1; n=$2; H=$3
[ -d "$d" ] || { echo "실행 디렉터리 없음: $d"; exit 1; }
clean() { tail -c 300000 "$1" 2>/dev/null | tr "\r" "\n" | grep -v "^[[:space:]]*$" | tail -n "$2" | cut -c1-300; }
now=$(date +%s)
echo "status: $(head -n1 "$d/status" 2>/dev/null || echo 없음)"
[ -f "$d/.watch" ] && echo "감시 판정: $(head -n1 "$d/.watch" | cut -d" " -f1,3-)"
act=0; for f in metrics.jsonl heartbeat stdout.log stderr.log; do t=$(stat -c %Y "$d/$f" 2>/dev/null || echo 0); [ $t -gt $act ] && act=$t; done
[ $act -gt 0 ] && echo "마지막 활동: $(( (now - act) / 60 ))분 전"
[ -f "$d/monitor.conf" ] && [ -s "$d/monitor.conf" ] && echo "감시 설정: $(paste -sd" " "$d/monitor.conf")"
[ -f "$d/events.log" ] && { echo "--- 감시 이벤트 (최근 5, 전체 $(wc -l < "$d/events.log")) ---"; tail -n 5 "$d/events.log" | while IFS=$'"'"'\t'"'"' read -r t ty de; do echo "$(date -d "@$t" "+%m-%d %H:%M") $ty: $de"; done; }
[ -f "$d/review.log" ] && { echo "--- 정기 점검 (최근 3) ---"; tail -n 3 "$d/review.log" | while IFS=$'"'"'\t'"'"' read -r t v s c; do echo "$(date -d "@$t" "+%m-%d %H:%M") $v $s ($c)"; done; }
[ -f "$d/metrics.jsonl" ] && { echo "--- metrics.jsonl ---"; python3 "$H/bin/metrics_summary.py" "$d/metrics.jsonl" 5 2>/dev/null | head -n 20; }
echo "--- stdout.log 마지막 ${n}줄 ---"; clean "$d/stdout.log" "$n"
echo "--- stderr.log 마지막 ${n}줄 ---"; clean "$d/stderr.log" "$n"
g=$( . "$d/launch.env" >/dev/null 2>&1; echo "$GPUS")
echo "--- GPU (이 실행: ${g:-?}) ---"
nvidia-smi --query-gpu=index,memory.used,memory.total,utilization.gpu --format=csv,noheader 2>/dev/null || echo "nvidia-smi 없음"
' "$RUNS_ROOT/$run" "$n" "$REMOTE_BASE"
