#!/usr/bin/env bash
# GPU 서버 등록·갱신 (여러 번 실행해도 안전). gpu/ 아래 파일을 고친 뒤에도 다시 실행하면 반영됩니다.
#   1) ssh 확인  2) 원격 디렉터리  3) 스크립트·규칙·권한·설정 전송
#   4) 코드 저장소 (main 전송, srv/<서버> 브랜치)  5) 감시(watch.py) 재시작  6) 점검
#   GPU 서버에서는 REMOTE_BASE/<PROJECT>, RUNS_ROOT/<PROJECT> 아래만 씁니다 (프로젝트끼리 독립).
# 사용법: ops/setup.sh <서버>
source "$(dirname "$0")/lib.sh"
load_server "$1"
B="$REMOTE_BASE"; R="$RUNS_ROOT"

info "[프로젝트 $PROJECT] 서버 $SERVER"
info "[1/6] SSH 접속 확인: $SSH_HOST"
rsh true 2>/dev/null || die "SSH 접속 실패. config/ssh_config 의 Host $SSH_HOST 블록과 키를 확인하세요.
  직접 시험: ssh -F $CONF/ssh_config $SSH_HOST true"

info "[2/6] 원격 디렉터리: $B, $R"
rbash 'set -e; B=$1; R=$2
mkdir -p "$B/bin" "$B/state" "$B/secrets" "$B/.claude" "$B/templates" "$R"
chmod 700 "$B/secrets"
command -v git >/dev/null || { echo "git 없음"; exit 1; }
command -v python3 >/dev/null || { echo "python3 없음"; exit 1; }
command -v tmux >/dev/null || { echo "tmux 없음"; exit 1; }' "$B" "$R" || die "원격 준비 실패 (위 메시지 확인)"

info "[3/6] 스크립트, 규칙, 권한, 설정 전송"
r() { rsync -a -s -e "$RSYNC_RSH" "$@"; }
r --delete "$ROOT/gpu/bin/" "$SSH_HOST:$B/bin/" || die "bin 전송 실패"
r --delete "$ROOT/gpu/templates/" "$SSH_HOST:$B/templates/" || die "templates 전송 실패"
r "$ROOT/gpu/CLAUDE.md" "$ROOT/gpu/SETUP.md" "$ROOT/gpu/monitor.defaults" "$SSH_HOST:$B/" || die "규칙 전송 실패"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for f in worker_settings review_settings; do
  sed -e "s|__HUB__|$B|g" -e "s|__RUNS__|$R|g" "$ROOT/gpu/$f.json" > "$tmp/$f.json"
  jq -e . "$tmp/$f.json" >/dev/null || die "$f.json 생성 실패"
done
cp "$tmp/worker_settings.json" "$tmp/settings.json"
r "$tmp/settings.json" "$tmp/review_settings.json" "$SSH_HOST:$B/.claude/" || die "권한 설정 전송 실패"
{
  printf 'PROJECT=%q\n' "$PROJECT"; printf 'SERVER=%q\n' "$SERVER"; printf 'REMOTE_BASE=%q\n' "$B"; printf 'RUNS_ROOT=%q\n' "$R"
  printf 'CLAUDE_CMD=%q\n' "$CLAUDE_CMD"; printf 'REVIEW_MODEL=%q\n' "$REVIEW_MODEL"
  printf 'TMUX_SOCKET=%q\n' "$TMUX_SOCKET"; printf 'MAIN_BRANCH=%q\n' "$MAIN_BRANCH"
  printf 'SMOKE_TIMEOUT=%q\n' "$SMOKE_TIMEOUT"; printf 'WATCH_INTERVAL=60\n'
} > "$tmp/hub.env"
r "$tmp/hub.env" "$SSH_HOST:$B/hub.env" || die "hub.env 전송 실패"
if [ -s "$CONF/secrets/webhook" ]; then
  r --chmod=F600 "$CONF/secrets/webhook" "$SSH_HOST:$B/secrets/webhook" || die "웹훅 전송 실패"
else
  info "  (config/secrets/webhook 없음: Discord 알림 없이 진행)"
fi
rbash 'chmod +x "$1"/bin/*' "$B"

info "[4/6] 코드 저장소: $B/repo (브랜치 srv/$SERVER)"
[ -d "$REPO_DIR" ] || die "main 저장소가 없습니다: $REPO_DIR (ops/init_repo.sh 먼저)"
hgit rev-parse -q --verify "refs/heads/$MAIN_BRANCH" >/dev/null || die "main 저장소에 $MAIN_BRANCH 브랜치가 없습니다 (ops/init_repo.sh)"
rbash 'set -e; B=$1; SRV=$2
if [ ! -d "$B/repo/.git" ]; then
  git init -q -b "srv/$SRV" "$B/repo"
  echo "  새 저장소 생성"
fi
cd "$B/repo"
git config user.name  "$SRV-claude"
git config user.email "claude@$SRV.hub.local"
git config rerere.enabled true
git config rerere.autoUpdate true' "$B" "$SERVER" || die "원격 저장소 준비 실패"
url="$SSH_HOST:$B/repo"
if hgit remote get-url "$SERVER" >/dev/null 2>&1; then hgit remote set-url "$SERVER" "$url"; else hgit remote add "$SERVER" "$url"; fi
hgit push -q "$SERVER" "refs/heads/$MAIN_BRANCH:refs/heads/$MAIN_BRANCH" \
  || die "main 전송 실패 (GPU 서버의 main 이 main 서버와 다르게 바뀌었을 수 있음)"
rbash 'set -e; cd "$1/repo"; SRV=$2; M=$3
if ! git rev-parse -q --verify HEAD >/dev/null; then
  git checkout -q -B "srv/$SRV" "$M"; echo "  srv/$SRV 브랜치를 main 에서 시작"
else
  echo "  srv/$SRV: $(git log -1 --format="%h %s") (main 보다 $(git rev-list --count HEAD.."$M") 커밋 뒤처짐)"
fi' "$B" "$SERVER" "$MAIN_BRANCH" || die "srv 브랜치 준비 실패"
fetch_branch

info "[5/6] 감시(watch.py) 재시작 (tmux -L $TMUX_SOCKET, 세션 hub-watch-$SERVER)"
rbash 'B=$1; S=$2; W=hub-watch-$3
tmux -L "$S" kill-session -t "$W" 2>/dev/null; sleep 1
tmux -L "$S" new-session -d -s "$W" "python3 $B/bin/watch.py 2>>$B/state/watch.err"
sleep 2
tmux -L "$S" has-session -t "$W" 2>/dev/null && echo "  실행 중" || { echo "  시작 실패: $(tail -n 3 $B/state/watch.err)"; exit 1; }' "$B" "$TMUX_SOCKET" "$SERVER"

info "[6/6] 점검"
rbash 'bash "$1/bin/doctor.sh"' "$B"
cat <<EOF

다음 단계: 이 서버에서 코드가 돌아가게 세팅 (.server/env.sh, smoke.sh)
  방법 1 (권장, 처음 한 번): 사용자가 그 서버에 로그인해서
      cd $B && $CLAUDE_CMD        (alias 가 있으면 그것으로 실행해도 됨)
      → 로그인이 안 되어 있으면 로그인, 폴더 신뢰 확인을 승인하고 "SETUP.md 대로 세팅해줘"
  방법 2: main 에서 맡기기 (로그인·폴더 신뢰가 이미 되어 있어야 함)
      ops/ask.sh $SERVER --setup
EOF
