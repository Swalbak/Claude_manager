#!/usr/bin/env bash
# 공통 설정과 함수. ops/*.sh 가 source 합니다. 직접 실행하지 않습니다.
set -o pipefail

# ROOT = 프로젝트 폴더. 프로젝트 폴더의 ops/ 는 공통 도구(gpu_hub/ops)를 가리키는 링크이고,
# pwd 는 링크를 따라가지 않으므로 ROOT 는 도구 폴더가 아니라 그 프로젝트 폴더가 됩니다.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONF="$ROOT/config"
STATE="$ROOT/state"

[ -f "$CONF/hub.conf" ] || { echo "오류: $CONF/hub.conf 없음. 프로젝트 폴더에서 ops/... 로 실행하세요 (새 프로젝트: gpu_hub/new_project.sh <이름>)" >&2; exit 1; }
source "$CONF/hub.conf"
[[ "${PROJECT:-}" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || { echo "오류: $CONF/hub.conf 의 PROJECT 가 비었거나 잘못됨: ${PROJECT:-}" >&2; exit 1; }
: "${REPO_DIR:=repo}" "${MAIN_BRANCH:=main}" "${TMUX_SOCKET:=hub-$PROJECT}" "${MAX_RETRIES:=2}"
case "$REPO_DIR" in /*) ;; *) REPO_DIR="$ROOT/$REPO_DIR" ;; esac
: "${TRANSFER_DIR:=state/transfer}" "${TRANSFER_MIN_FREE_GB:=50}"
case "$TRANSFER_DIR" in /*) ;; *) TRANSFER_DIR="$ROOT/$TRANSFER_DIR" ;; esac

mkdir -p "$STATE/ssh" "$STATE/ask" 2>/dev/null
chmod 700 "$STATE/ssh" 2>/dev/null

# ssh 연결 재사용 소켓. Unix 소켓 경로는 108바이트 제한이 있어서, 프로젝트 폴더가 깊으면
# $STATE/ssh 아래에 둘 수 없습니다. 그래서 짧은 /tmp/hub-ssh-<UID>/<PROJECT>/ 에 둡니다.
# 공용 /tmp 이므로 폴더 주인이 나이고 권한이 700 일 때만 씁니다.
CM_BASE="/tmp/hub-ssh-$(id -u)"
CM_DIR="$CM_BASE/$PROJECT"
for d in "$CM_BASE" "$CM_DIR"; do
  [ -e "$d" ] || mkdir -m 700 "$d" 2>/dev/null
  if [ -L "$d" ] || [ ! -d "$d" ] || [ "$(stat -c '%u %a' "$d")" != "$(id -u) 700" ]; then
    echo "오류: ssh 소켓 폴더 $d 가 없거나, 주인이 내가 아니거나, 권한이 700 이 아닙니다. 확인 후 지우거나 고치세요." >&2; exit 1
  fi
done

# 전용 ssh 설정과 known_hosts를 씁니다 (~/.ssh 는 건드리지 않음). 연결은 10분간 재사용합니다.
SSH_OPTS=(-F "$CONF/ssh_config" -o BatchMode=yes -o ConnectTimeout=10
  -o ServerAliveInterval=15 -o ServerAliveCountMax=3
  -o ControlMaster=auto -o "ControlPath=$CM_DIR/cm-%C" -o ControlPersist=10m
  -o "UserKnownHostsFile=$STATE/ssh/known_hosts" -o StrictHostKeyChecking=accept-new)
RSYNC_RSH="ssh ${SSH_OPTS[*]}"

die()  { echo "오류: $*" >&2; exit 1; }
info() { echo "$*" >&2; }
now()  { date +%s; }

fmt_dur() {
  local s=${1:-0}
  (( s < 0 )) && s=0
  if (( s >= 86400 )); then printf '%dd%dh' $((s/86400)) $((s%86400/3600))
  elif (( s >= 3600 )); then printf '%dh%02dm' $((s/3600)) $((s%3600/60))
  elif (( s >= 60 )); then printf '%dm' $((s/60))
  else printf '%ds' "$s"; fi
}

server_list() {
  local f
  for f in "$CONF"/servers/*.conf; do [ -e "$f" ] && basename "$f" .conf; done
}

# 서버 설정을 읽어 SERVER, SSH_HOST, REMOTE_BASE, RUNS_ROOT ... 를 채웁니다.
load_server() {
  local name="$1" f
  [ -n "$name" ] || die "서버 이름이 필요합니다. 등록된 서버: $(server_list | paste -sd' ')"
  [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || die "서버 이름은 영문, 숫자, _ - 만 씁니다: $name"
  f="$CONF/servers/$name.conf"
  [ -f "$f" ] || die "등록되지 않은 서버: $name (config/servers/$name.conf 없음). 등록된 서버: $(server_list | paste -sd' ')"
  unset SSH_HOST REMOTE_BASE RUNS_ROOT CLAUDE_CMD REVIEW_MODEL ASK_TIMEOUT_MIN SMOKE_TIMEOUT
  source "$f"
  SERVER="$name"
  : "${SSH_HOST:=$name}" "${CLAUDE_CMD:=claude}" "${REVIEW_MODEL:=sonnet}"
  : "${ASK_TIMEOUT_MIN:=30}" "${SMOKE_TIMEOUT:=600}"
  [ -n "$REMOTE_BASE" ] || die "$f: REMOTE_BASE가 비어 있습니다"
  [ -n "$RUNS_ROOT" ]   || die "$f: RUNS_ROOT가 비어 있습니다"
  case "$REMOTE_BASE$RUNS_ROOT" in *" "*) die "$f: 경로에 공백이 있습니다";; esac
  # 프로젝트마다 하위 폴더를 씁니다. 같은 서버를 여러 프로젝트가 써도 코드, 결과, 감시가 섞이지 않습니다.
  REMOTE_BASE="${REMOTE_BASE%/}/$PROJECT"; RUNS_ROOT="${RUNS_ROOT%/}/$PROJECT"
  SRV_BRANCH="srv/$SERVER"
}

# 원격 명령 실행 (연결 재사용)
rsh() { ssh "${SSH_OPTS[@]}" "$SSH_HOST" "$@"; }

# 원격에서 bash 스크립트 실행: rbash "<스크립트>" 인자...
# 스크립트는 base64로 보내므로 원격 로그인 셸 종류와 따옴표 처리에 영향을 받지 않습니다. stdin은 그대로 전달됩니다.
rbash() {
  local script="$1"; shift
  local b64 args="" a
  b64=$(printf '%s' "$script" | base64 -w0)
  for a in "$@"; do args+=" $(printf '%q' "$a")"; done
  rsh "bash -c \"\$(echo $b64 | base64 -d)\" _$args"
}

# 시간 제한을 건 rbash: rbash_t <초> "<스크립트>" 인자...  (현재 load_server 된 서버 대상)
rbash_t() { local t="$1"; shift; timeout "$t" bash "$ROOT/ops/_rexec.sh" "$SERVER" "$@"; }

# main 저장소에서 git 실행 (GPU 서버 접속에 전용 ssh 설정 사용)
hgit() { git -C "$REPO_DIR" -c core.sshCommand="ssh ${SSH_OPTS[*]}" "$@"; }

# 서버 브랜치를 main 서버로 가져옴 (백업·비교용). 실패해도 진행에는 영향 없음.
fetch_branch() {
  hgit fetch -q "$SERVER" "+refs/heads/$SRV_BRANCH:refs/remotes/$SERVER/$SRV_BRANCH" 2>/dev/null
}

notify() { bash "$ROOT/gpu/bin/notify.sh" "$CONF/secrets/webhook" "[$PROJECT] $*"; }

valid_run_name() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$ ]]; }
