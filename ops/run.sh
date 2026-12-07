#!/usr/bin/env bash
# 정식 실험 실행. 동기화(sync.sh) → 서버 브랜치 HEAD 의 코드 사본 생성 → 그 서버의 tmux 에서 run_wrapper 로 실행.
# 실행을 시작하면 바로 돌아옵니다. 이어서 ops/wait_run.sh 를 백그라운드로 실행해 기다립니다.
# 사용법: ops/run.sh <서버> <실행 이름> --gpus <허가받은 GPU>|none [옵션] -- <명령>
#   GPU 는 자동으로 고르지 않습니다. 사용자가 허가한 GPU 중에서 main Claude 가 정해 넘깁니다.
#   --review <분>      정기 점검 간격 (기본 끔). 실행 중 변경: ops/monitor.sh
#   --mon KEY=VALUE    감시 기준 변경 (예: --mon STALE_MIN=30 --mon LOSS_SPIKE_X=5). 기본값: gpu/monitor.defaults
#   --smoke auto|always|never   동기화 후 확인 실행 (기본 auto: main 이 바뀌었을 때만)
#   --no-sync          동기화 생략 (지금 서버 브랜치 그대로 실행)
#   --from <서버>:<실행>  다른 서버에서 ops/migrate.sh 로 옮겨 온 중간 결과로 이어서 실행.
#                      실험 코드에는 RESUME_DIR (옮겨 온 디렉터리) 이 전달됩니다. 이름은 <원래 이름>-m1 처럼 짓기를 권장
# 재실행: 이름을 <원래 이름>-r1, -r2 로 지으면 재실행으로 처리 (한도 MAX_RETRIES, 원래 서버·GPU 에서만).
source "$(dirname "$0")/lib.sh"
usage() { sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
[ $# -ge 2 ] || usage
srv="$1"; run="$2"; shift 2
gpus=""; review=""; mon=(); smoke=auto; dosync=1; from=""
while [ $# -gt 0 ]; do
  case "$1" in
    --gpus) gpus="$2"; shift 2 ;;
    --review) review="$2"; shift 2 ;;
    --mon) [[ "$2" =~ ^[A-Z_]+=.*$ ]] || die "--mon 은 KEY=VALUE 형식: $2"; mon+=("$2"); shift 2 ;;
    --smoke) smoke="$2"; shift 2 ;;
    --no-sync) dosync=0; shift ;;
    --from) from="$2"; shift 2 ;;
    --) shift; break ;;
    *) die "알 수 없는 옵션: $1 (명령 앞에 -- 를 넣으세요)" ;;
  esac
done
[ $# -gt 0 ] || die "실행할 명령이 없습니다 (-- 뒤에 명령)"
if [ $# -eq 1 ]; then CMD="$1"; else CMD="$(printf '%q ' "$@")"; CMD="${CMD% }"; fi
load_server "$srv"
valid_run_name "$run" || die "실행 이름은 영문·숫자로 시작하고 영문, 숫자, . _ - 만 씁니다: $run"
[ -n "$review" ] && { [[ "$review" =~ ^[0-9]+$ ]] || die "--review 는 분 단위 숫자"; }
RUN_DIR="$RUNS_ROOT/$run"

# 재실행 규칙
retry_of=""
if [[ "$run" =~ ^(.+)-r([0-9]+)$ ]]; then
  base="${BASH_REMATCH[1]}"; n="${BASH_REMATCH[2]}"
  (( n >= 1 && n <= MAX_RETRIES )) || die "재실행 한도 초과: $run (같은 실험의 재실행은 ${MAX_RETRIES}회까지). NOTES.md 에 기록하고 사용자에게 알리세요."
  prev=""; (( n > 1 )) && prev="$base-r$((n-1))"
  og=$(rbash 'R=$1; b=$2; p=$3
    [ -f "$R/$b/launch.env" ] || { echo "ERR 원래 실행 $b 이 이 서버에 없습니다 (재실행은 원래 서버에서만)"; exit 1; }
    [ -z "$p" ] || [ -d "$R/$p" ] || { echo "ERR 이전 재실행 $p 이 없습니다"; exit 1; }
    ( source "$R/$b/launch.env"; echo "OK $GPUS" )' "$RUNS_ROOT" "$base" "$prev") || die "${og#ERR }"
  og="${og#OK }"
  [ -z "$gpus" ] || [ "$gpus" = "$og" ] || die "재실행은 원래 GPU($og)에서만 합니다 (요청: $gpus)"
  gpus="$og"; retry_of="$base"
fi
[ -n "$gpus" ] || die "--gpus 가 필요합니다 (예: --gpus 0,1 또는 none). NOTES.md 의 GPU 사용 허가 표에 있는 GPU 만 씁니다. 표에 없으면 사용자에게 물어보세요. 현재 사용량: ops/status.sh $srv"
[[ "$gpus" =~ ^(none|[0-9]+(,[0-9]+)*)$ ]] || die "--gpus 형식: 0,1 또는 none (all 은 쓰지 않음: 허가받은 GPU 만 지정)"
resume_dir=""
if [ -n "$from" ]; then
  [[ "$from" =~ ^([A-Za-z0-9_-]+):([A-Za-z0-9][A-Za-z0-9._-]*)$ ]] || die "--from 형식: <서버>:<실행 이름>"
  resume_dir="$RUNS_ROOT/_imports/${BASH_REMATCH[1]}__${BASH_REMATCH[2]}"
  rbash '[ -f "$1/ORIGIN" ]' "$resume_dir" || die "옮겨 온 결과가 없습니다: $resume_dir (먼저 ops/migrate.sh ${BASH_REMATCH[1]} ${BASH_REMATCH[2]} $srv)"
fi

rbash '[ ! -e "$1" ]' "$RUN_DIR" || die "이미 있는 실행 이름: $RUN_DIR (결과를 덮어쓰지 않습니다. 새 이름을 쓰세요)"

# 동기화
if [ "$dosync" = 1 ]; then
  bash "$ROOT/ops/sync.sh" "$srv" --smoke "$smoke" --gpus "$gpus" || exit $?
fi

# 코드 사본과 버전 정보 (서버 브랜치 HEAD 의 커밋된 코드만)
prep=$(cat <<'EOF'
B=$1; D=$2; M=$3
cd "$B/repo" || { echo "ERR 저장소 없음"; exit 1; }
mkdir "$D" 2>/dev/null || { echo "ERR 실행 디렉터리 생성 실패(이미 있음?): $D"; exit 1; }
mkdir "$D/code" && git archive HEAD | tar -x -C "$D/code" || { rm -rf "$D"; echo "ERR 코드 사본 생성 실패"; exit 1; }
echo "SRV=$(git rev-parse HEAD)"
echo "MAIN=$(git rev-parse "$M")"
echo "DELTA=$(git diff --shortstat "$M" HEAD | sed 's/^ *//')"
echo "AHEAD=$(git rev-list --count "$M"..HEAD)"
echo "BEHIND=$(git rev-list --count HEAD.."$M")"
echo "DIRTY=$(git status --porcelain | wc -l)"
echo "HASENV=$([ -f .server/env.sh ] && echo 1 || echo 0)"
EOF
)
info_out=$(rbash "$prep" "$REMOTE_BASE" "$RUN_DIR" "$MAIN_BRANCH" 2>&1) || die "[$srv] ${info_out#ERR }"
get() { sed -n "s/^$1=//p" <<<"$info_out"; }
cleanup_remote() { rbash 'd=$1; [ -e "$d/status" ] || rm -rf -- "$d"' "$RUN_DIR" >/dev/null 2>&1; }

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
jq -n --arg run "$run" --arg server "$srv" --arg gpus "$gpus" --arg cmd "$CMD" \
  --arg srv_commit "$(get SRV)" --arg main_commit "$(get MAIN)" --arg delta "$(get DELTA)" \
  --arg ahead "$(get AHEAD)" --arg behind "$(get BEHIND)" --arg retry "$retry_of" --arg ts "$(date -Is)" --arg from "$from" --arg rdir "$resume_dir" \
  '{run:$run, server:$server, gpus:$gpus, command:$cmd,
    srv_branch:("srv/"+$server), srv_commit:$srv_commit, main_commit:$main_commit,
    server_delta:{commits_ahead_of_main:($ahead|tonumber), commits_behind_main:($behind|tonumber), diff:$delta},
    retry_of:(if $retry=="" then null else $retry end), migrated_from:(if $from=="" then null else {from:$from, resume_dir:$rdir} end), launched_at:$ts}' > "$tmp/meta.json" || { cleanup_remote; die "meta.json 생성 실패"; }
{ printf 'RUN_NAME=%q\n' "$run"; printf 'CMD=%q\n' "$CMD"; printf 'GPUS=%q\n' "$gpus"; printf 'RESUME_DIR=%q\n' "$resume_dir"; } > "$tmp/launch.env"
: > "$tmp/monitor.conf"
[ -n "$review" ] && echo "REVIEW_EVERY_MIN=$review" >> "$tmp/monitor.conf"
for kv in "${mon[@]}"; do printf '%s=%q\n' "${kv%%=*}" "${kv#*=}" >> "$tmp/monitor.conf"; done
rsync -a -s -e "$RSYNC_RSH" "$tmp/meta.json" "$tmp/launch.env" "$tmp/monitor.conf" "$SSH_HOST:$RUN_DIR/" \
  || { cleanup_remote; die "실행 정보 전송 실패"; }

sess="run-${run//./_}"
st=$(rbash 'D=$1; B=$2; S=$3; SESS=$4
tmux -L "$S" new-session -d -s "$SESS" "bash $B/bin/run_wrapper.sh $D" || { echo "ERR tmux 세션 생성 실패 ($SESS)"; exit 1; }
for i in 1 2 3 4 5; do [ -f "$D/status" ] && break; sleep 1; done
head -n1 "$D/status" 2>/dev/null || echo "(status 아직 없음)"' "$RUN_DIR" "$REMOTE_BASE" "$TMUX_SOCKET" "$sess" 2>&1) \
  || { cleanup_remote; die "[$srv] 실행 실패: $st"; }

echo "실행됨: [$srv] $run"
echo "  상태: $st"
echo "  GPU: $gpus   tmux: $sess (그 서버에서 tmux -L $TMUX_SOCKET attach -t $sess)"
echo "  코드: srv/$srv $(get SRV | cut -c1-8) = main $(get MAIN | cut -c1-8) + 서버 커밋 $(get AHEAD)개 ($(get DELTA))"
[ "$(get HASENV)" = 1 ] || echo "  주의: .server/env.sh 가 없어 환경 설정 없이 실행됩니다 (SETUP.md)"
[ "$(get DIRTY)" = 0 ] || echo "  참고: 그 서버 작업본에 커밋 안 된 파일 $(get DIRTY)개 (실행 사본에는 들어가지 않음)"
[ -n "$retry_of" ] && echo "  재실행: $retry_of 의 재실행"
[ -n "$from" ] && echo "  이어서 실행: $from 에서 옮겨 온 결과 (RESUME_DIR=$resume_dir)"
[ -n "$review" ] && echo "  정기 점검: ${review}분마다"
echo "  결과: $SSH_HOST:$RUN_DIR"
echo "다음: ops/wait_run.sh $srv $run  (백그라운드로 실행)"
