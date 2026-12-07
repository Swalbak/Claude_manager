#!/usr/bin/env bash
# 실행 중인 실험의 감시 설정을 보거나 바꿉니다 (RUN_DIR/monitor.conf). 실험 자체에는 영향이 없습니다.
# 사용법: ops/monitor.sh <서버> <실행 이름>                 현재 설정 보기
#         ops/monitor.sh <서버> <실행 이름> review=60       정기 점검 60분마다 (review=off 로 끔)
#         ops/monitor.sh <서버> <실행 이름> KEY=VALUE ...  감시 기준 변경 (키 목록: gpu/monitor.defaults)
#         ops/monitor.sh <서버> <실행 이름> review=now      지금 한 번 정기 점검 (백그라운드, 결과는 events/review.log)
source "$(dirname "$0")/lib.sh"
[ $# -ge 2 ] || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
load_server "$1"; run="$2"; shift 2
RUN_DIR="$RUNS_ROOT/$run"
sets=()
for kv in "$@"; do
  case "$kv" in
    review=now) rbash 'cd "$1" && nohup bash bin/review.sh "$2" > state/review_manual.out 2>&1 < /dev/null &' "$REMOTE_BASE" "$RUN_DIR"
                echo "정기 점검을 시작했습니다. 결과는 1~3분 뒤 ops/peek.sh $SERVER $run 또는 wait_run 이벤트로 확인"; continue ;;
    review=off) sets+=("REVIEW_EVERY_MIN=0") ;;
    review=*)   v="${kv#review=}"; [[ "$v" =~ ^[0-9]+$ ]] || die "review 는 분 단위 숫자, off, now"; sets+=("REVIEW_EVERY_MIN=$v") ;;
    [A-Z_]*=*)  sets+=("$kv") ;;
    *) die "형식: KEY=VALUE 또는 review=분|off|now ($kv)" ;;
  esac
done
rbash '
d=$1; shift
[ -f "$d/launch.env" ] || { echo "실행 없음: $d"; exit 1; }
f="$d/monitor.conf"; touch "$f"
for kv in "$@"; do
  k=${kv%%=*}; v=${kv#*=}
  grep -v "^$k=" "$f" > "$f.tmp"; printf "%s=%q\n" "$k" "$v" >> "$f.tmp"; mv -f "$f.tmp" "$f"
done
echo "감시 설정 ($f, 나머지는 기본값):"; [ -s "$f" ] && sed "s/^/  /" "$f" || echo "  (모두 기본값)"
' "$RUN_DIR" "${sets[@]}"
