#!/usr/bin/env bash
# GPU 서버의 작업 세션(Claude)에게 일을 한 번 맡기고 보고를 받습니다. 오래 걸릴 수 있으니 백그라운드로 실행합니다.
# 그 Claude 프로세스가 끝나면 이 스크립트도 끝나고, 그것이 완료 신호입니다.
# 사용법: ops/ask.sh <서버> [옵션] [--] "<지시>"      (지시를 생략하면 stdin 에서 읽음)
#   --setup         SETUP.md 절차로 서버 세팅을 맡김 (지시는 덧붙일 말, 생략 가능)
#   --last          이 서버의 마지막 작업 세션 대화를 이어감 (같은 문제를 이어서 다룰 때)
#   --resume <ID>   특정 작업 세션 대화를 이어감
#   --gpus <목록>   이번 작업에서 쓸 수 있는 GPU (사용자 허가 범위). 지시문에 들어가며, 없으면 GPU 없이 작업하라고 적음
#   --model <모델>  모델 지정 (기본: 그 서버의 Claude 기본값)
#   --timeout <분>  시간 제한 (기본: 서버 설정 ASK_TIMEOUT_MIN)
# 끝나면 서버 브랜치를 가져와 새 커밋 목록을 보여줍니다. 원문 JSON 은 state/ask/<서버>/ 에 저장됩니다.
source "$(dirname "$0")/lib.sh"
[ $# -ge 1 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
load_server "$1"; shift
resume=""; tmin="$ASK_TIMEOUT_MIN"; model=""; setup=0; agpus=""
d="$STATE/ask/$SERVER"; mkdir -p "$d"
while [ $# -gt 0 ]; do
  case "$1" in
    --setup) setup=1; shift ;;
    --resume) resume="$2"; shift 2 ;;
    --last) resume=$(cat "$d/last_session" 2>/dev/null) || die "이 서버의 이전 작업 세션 기록이 없습니다"; shift ;;
    --model) model="$2"; shift 2 ;;
    --gpus) agpus="$2"; shift 2 ;;
    --timeout) tmin="$2"; shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
task="$*"
[ -n "$task" ] || [ "$setup" = 1 ] || task=$(cat)
if [ "$setup" = 1 ]; then
  task="SETUP.md 의 절차대로 이 서버를 세팅하라. 설치처럼 승인이 필요한 일은 하지 말고 보고에 명령을 적는다. GPU 는 위에 적힌 허가 GPU 만 쓴다.${task:+
추가 지시: $task}"
fi
[ -n "$task" ] || die "지시가 비어 있습니다"
[ -z "$resume" ] || [[ "$resume" =~ ^[A-Za-z0-9-]+$ ]] || die "잘못된 세션 ID: $resume"
[ -z "$model" ] || [[ "$model" =~ ^[A-Za-z0-9._-]+$ ]] || die "잘못된 모델 이름: $model"
[ -z "$agpus" ] || [[ "$agpus" =~ ^(none|[0-9]+(,[0-9]+)*)$ ]] || die "--gpus 형식: 2,3 또는 none"
if [ -n "$agpus" ] && [ "$agpus" != none ]; then
  gline="이번 작업에서 쓸 수 있는 GPU: $agpus (사용자가 허가한 것. 다른 GPU 는 비어 보여도 쓰지 않는다. dbg.sh/smoke.sh 에 --gpus 로 지정)"
else
  gline="이번 작업에서 쓸 수 있는 GPU: 없음 (GPU 가 필요한 실행은 하지 말고, 필요하면 보고에 적는다. dbg.sh/smoke.sh 는 --gpus none)"
fi

ts=$(date +%Y%m%d-%H%M%S)
pf="$d/$ts.prompt"
cat > "$pf" <<EOF
[main 세션이 맡긴 작업]  서버: $SERVER   RUNS_ROOT: $RUNS_ROOT
$gline
규칙과 보고 형식은 CLAUDE.md 를 따른다. repo/.server/NOTES.md 가 있으면 먼저 읽는다.

요청:
$task
EOF
rpf="$REMOTE_BASE/state/ask-$ts.prompt"
rbash 'cat > "$1"' "$rpf" < "$pf" || die "지시 전송 실패"

run=$(cat <<'EOF'
B=$1; T=$2; CC=$3; RES=$4; PF=$5; R=$6; MODEL=$7
cd "$B" || exit 1
exec 9>"$B/state/claude.lock"
flock -w 900 9 || { echo "__BUSY__"; rm -f "$PF"; exit 75; }    # 정기 점검이 돌고 있으면 최대 15분 기다림
echo "__HEAD__ $(git -C "$B/repo" rev-parse HEAD 2>/dev/null)" >&2
r=""; [ -n "$RES" ] && r="--resume $RES"
m=""; [ -n "$MODEL" ] && m="--model $MODEL"
eval "timeout -k 30 ${T}m env $CC -p \"\$(cat \"\$PF\")\" --output-format json --settings \"\$B/.claude/settings.json\" --add-dir \"\$R\" $r $m" < /dev/null 2>"$PF.err"
rc=$?; cat "$PF.err" >&2; rm -f "$PF" "$PF.err"; exit $rc
EOF
)
info "[$SERVER] 작업 세션 실행 중 (최대 ${tmin}분)..."
out=$(rbash "$run" "$REMOTE_BASE" "$tmin" "$CLAUDE_CMD" "$resume" "$rpf" "$RUNS_ROOT" "$model" 2>"$d/$ts.err"); rc=$?
printf '%s\n' "$out" > "$d/$ts.json"
before=$(sed -n 's/^__HEAD__ //p' "$d/$ts.err" | tail -n1)
sed -i '/^__HEAD__ /d' "$d/$ts.err"; [ -s "$d/$ts.err" ] || rm -f "$d/$ts.err"
[ "$out" = "__BUSY__" ] && die "[$SERVER] 다른 Claude 작업이 15분 넘게 실행 중입니다. 잠시 뒤 다시 맡기세요."

echo "== [$SERVER] 작업 세션 보고 =="
if jq -e . >/dev/null 2>&1 <<<"$out"; then
  jq -r '.result // "(보고 없음)"' <<<"$out"
  sid=$(jq -r '.session_id // empty' <<<"$out")
  [ -n "$sid" ] && echo "$sid" > "$d/last_session"
  echo "--"
  jq -r '"턴 \(.num_turns // "?"), \((.duration_ms // 0) / 1000 | floor)초, 비용 $\(.total_cost_usd // .cost_usd // "?")" + (if .is_error then ", 오류로 끝남" else "" end)' <<<"$out"
  [ -n "$sid" ] && echo "이어서 맡기려면: ops/ask.sh $SERVER --last \"...\""
else
  (( rc == 124 )) && echo "시간 제한(${tmin}분) 초과로 중단되었습니다."
  echo "(JSON 보고가 아님, 출력 마지막 부분)"; tail -n 30 <<<"$out"; [ -f "$d/$ts.err" ] && tail -n 10 "$d/$ts.err"
fi

fetch_branch
ref="refs/remotes/$SERVER/$SRV_BRANCH"
if [ -n "$before" ] && hgit rev-parse -q --verify "$ref" >/dev/null; then
  new=$(hgit log --format='  %h %s' "$before..$ref" 2>/dev/null)
  [ -n "$new" ] && { echo "srv/$SERVER 새 커밋:"; echo "$new"; }
  echo "$new" | grep -q '\[upstream\]' && echo "→ [upstream] 커밋은 검토 후 main 에 반영: ops/upstream.sh $SERVER"
fi
dirty=$(rbash 'git -C "$1/repo" status --porcelain --untracked-files=no 2>/dev/null | wc -l' "$REMOTE_BASE" 2>/dev/null)
[ "${dirty:-0}" -gt 0 ] && echo "주의: 그 서버 작업본에 커밋 안 된 변경 ${dirty}개 (이대로는 동기화가 멈춥니다)"
echo "원문: $d/$ts.json"
