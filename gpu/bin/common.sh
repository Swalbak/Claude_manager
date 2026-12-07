#!/usr/bin/env bash
# GPU 서버 스크립트의 공통 부분. bin/*.sh 가 source 합니다.
HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ ! -f "$HUB/hub.env" ]; then
  echo "hub.env 없음: main 서버에서 ops/setup.sh <서버> 를 먼저 실행해야 합니다" >&2; exit 1
fi
source "$HUB/hub.env"     # PROJECT SERVER REMOTE_BASE RUNS_ROOT CLAUDE_CMD REVIEW_MODEL TMUX_SOCKET MAIN_BRANCH SMOKE_TIMEOUT
REPO="$HUB/repo"
WEBHOOK="$HUB/secrets/webhook"
SRV_BRANCH="srv/$SERVER"
mkdir -p "$HUB/state" 2>/dev/null

notify() { bash "$HUB/bin/notify.sh" "$WEBHOOK" "[$PROJECT] $*"; }

# GPU 는 자동으로 고르지 않습니다. 사용 허가는 사용자가 정하고, main 이 명령 인자나 지시문으로 넘깁니다.
check_gpus_arg() {
  [[ "$1" =~ ^(none|[0-9]+(,[0-9]+)*)$ ]] || { echo "--gpus 가 필요합니다: 허가받은 GPU 번호(예: 2 또는 2,3) 또는 none. 아무 GPU 나 쓰지 않습니다."; exit 2; }
}

# 출력 정리: 진행 표시줄(\r) 제거, 빈 줄 제거, 끝 n줄, 줄 길이 제한
clean_tail() { tail -c 300000 "$1" 2>/dev/null | tr '\r' '\n' | grep -v '^[[:space:]]*$' | tail -n "$2" | cut -c1-300; }
