#!/usr/bin/env bash
# 실행 하나를 종료합니다. 그 실행 디렉터리에 기록된 프로세스 그룹만 건드립니다.
# 프로세스의 환경 변수 RUN_DIR 가 그 실행 디렉터리와 같은지 확인한 뒤에만 종료합니다 (다른 사람 프로세스 보호).
# 래퍼가 종료 코드를 받아 status 에 FAILED (kill_run으로 종료)를 기록하고 Discord 로 알립니다.
# 사용법: ops/kill_run.sh <서버> <실행 이름>
source "$(dirname "$0")/lib.sh"
[ $# -eq 2 ] || { sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
load_server "$1"; run="$2"
rbash '
d=$1
[ -f "$d/pid" ] || { echo "pid 파일 없음: $d"; exit 1; }
st=$(awk "{print \$1; exit}" "$d/status" 2>/dev/null)
[ "$st" = RUNNING ] || { echo "실행 중이 아닙니다 (status: $(head -n1 "$d/status" 2>/dev/null))"; exit 1; }
pg=$(cat "$d/pid")
pids=$(pgrep -g "$pg" 2>/dev/null)
[ -n "$pids" ] || { echo "프로세스 그룹 $pg 에 프로세스가 없습니다"; exit 1; }
match=0
for p in $pids; do
  { tr "\0" "\n" < /proc/$p/environ; } 2>/dev/null | grep -qx "RUN_DIR=$d" && { match=1; break; }
done
[ $match = 1 ] || { echo "프로세스 그룹 $pg 이 이 실행($d)의 것인지 확인되지 않아 종료하지 않습니다"; exit 1; }
touch "$d/killed_by_user"
kill -TERM -- "-$pg"
for i in $(seq 1 30); do kill -0 -- "-$pg" 2>/dev/null || break; sleep 1; done
if kill -0 -- "-$pg" 2>/dev/null; then kill -KILL -- "-$pg"; echo "30초 안에 끝나지 않아 KILL 보냄"; fi
sleep 2
echo "종료함: PGID $pg"; echo "status: $(head -n1 "$d/status")"
' "$RUNS_ROOT/$run"
