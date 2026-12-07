#!/usr/bin/env bash
# 이 GPU 서버의 준비 상태 점검 (읽기 전용). OK / WARN / FAIL 로 표시합니다.
# main 의 ops/setup.sh 가 마지막에 실행하고, 작업 세션이 세팅 중에 수시로 실행합니다.
source "$(dirname "$0")/common.sh"
ok(){ echo "OK   $*"; }; warn(){ echo "WARN $*"; }; bad(){ echo "FAIL $*"; }
echo "== [$SERVER] 점검 ($(hostname))"
for t in git python3 tmux flock setsid timeout curl; do
  command -v $t >/dev/null 2>&1 && ok "도구 $t" || bad "도구 $t 없음"
done
command -v nvidia-smi >/dev/null 2>&1 && ok "nvidia-smi ($(nvidia-smi --query-gpu=name --format=csv,noheader 2>/dev/null | sort | uniq -c | sed 's/^ *//' | paste -sd' '))" || warn "nvidia-smi 없음"
[ -d "$RUNS_ROOT" ] && [ -w "$RUNS_ROOT" ] && ok "RUNS_ROOT 쓰기 가능: $RUNS_ROOT ($(df -hP "$RUNS_ROOT" | awk 'NR==2{print $4" 남음"}'))" || bad "RUNS_ROOT 쓰기 불가: $RUNS_ROOT"
[ -s "$WEBHOOK" ] && ok "Discord 웹훅 파일" || warn "Discord 웹훅 없음 (알림 없이 동작)"
if [ -s "$WEBHOOK" ]; then
  code=$(curl -s -o /dev/null -w "%{http_code}" --max-time 8 https://discord.com/api/v10/gateway 2>/dev/null)
  [ "$code" = 200 ] && ok "discord.com 연결" || warn "discord.com 연결 불가 (HTTP $code): 이 서버의 알림이 나가지 않습니다"
fi

# 저장소
if [ -d "$REPO/.git" ]; then
  cur=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null)
  [ "$cur" = "$SRV_BRANCH" ] && ok "저장소 브랜치 $cur" || bad "저장소 브랜치가 $cur ($SRV_BRANCH 이어야 함)"
  git -C "$REPO" rev-parse -q --verify "refs/heads/$MAIN_BRANCH" >/dev/null && ok "main 브랜치 있음" || bad "main 브랜치 없음 (main 에서 ops/setup.sh 다시 실행)"
  behind=$(git -C "$REPO" rev-list --count "HEAD..$MAIN_BRANCH" 2>/dev/null)
  [ "${behind:-0}" = 0 ] && ok "main 최신 반영됨" || warn "main 보다 ${behind}커밋 뒤처짐 (bin/sync.sh 필요)"
  dirty=$(git -C "$REPO" status --porcelain --untracked-files=no | wc -l)
  [ "$dirty" = 0 ] && ok "커밋 안 된 변경 없음" || warn "커밋 안 된 변경 ${dirty}개"
else
  bad "저장소 없음: $REPO (main 에서 ops/setup.sh 실행)"
fi

# 서버 전용 설정
if [ -f "$REPO/.server/env.sh" ]; then
  if ( cd "$REPO" && source .server/env.sh >/dev/null 2>&1 ) </dev/null; then
    pv=$(cd "$REPO" && bash -c 'source .server/env.sh >/dev/null 2>&1; python -V 2>&1; python -c "import torch;print(\"torch\",torch.__version__,\"cuda\",torch.cuda.is_available())" 2>/dev/null' </dev/null | paste -sd' ')
    ok ".server/env.sh 적용됨 ($pv)"
  else
    bad ".server/env.sh 적용 실패"
  fi
else
  warn ".server/env.sh 없음 (SETUP.md 의 절차로 만들어야 함)"
fi
[ -f "$REPO/.server/smoke.sh" ] && ok ".server/smoke.sh 있음" || warn ".server/smoke.sh 없음 (동기화 후 확인 실행을 못 함)"

# 감시
if tmux -L "$TMUX_SOCKET" has-session -t "hub-watch-$SERVER" 2>/dev/null; then
  hb=$(cat "$HUB/state/watch_heartbeat" 2>/dev/null || echo 0); age=$(( $(date +%s) - ${hb%.*} ))
  [ $age -lt 300 ] && ok "감시(watch.py) 실행 중 (${age}s 전 갱신)" || warn "감시 세션은 있으나 ${age}s 동안 갱신 없음"
else
  bad "감시(watch.py) 없음 (main 에서 ops/setup.sh 다시 실행)"
fi

# Claude Code
v=$(cd "$HUB" && eval "env $CLAUDE_CMD --version" 2>/dev/null </dev/null)
[ -n "$v" ] && ok "Claude Code: $v" || bad "Claude Code 실행 불가 (CLAUDE_CMD 확인: $CLAUDE_CMD)"
command -v py-spy >/dev/null 2>&1 || ( cd "$REPO" 2>/dev/null && source .server/env.sh >/dev/null 2>&1 && command -v py-spy >/dev/null ) </dev/null \
  && ok "py-spy" || warn "py-spy 없음 (멈춘 프로세스 조사용, 선택)"
