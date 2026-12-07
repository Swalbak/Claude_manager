#!/usr/bin/env bash
# 서버별 현황 (읽기 전용, ssh 로 직접 조회):
#   감시 상태, GPU·디스크, 최근 실행 목록, 코드 상태(main 대비 서버 브랜치 차이, upstream 후보 수)
# 사용법: ops/status.sh [-a] [서버...]     -a: 서버별 최근 10개가 아니라 전부
source "$(dirname "$0")/lib.sh"
n=10; [ "$1" = "-a" ] && { n=0; shift; }
servers=("$@"); [ ${#servers[@]} -gt 0 ] || mapfile -t servers < <(server_list)
[ ${#servers[@]} -gt 0 ] || { echo "등록된 GPU 서버가 없습니다 (config/servers/*.conf)"; exit 0; }

script=$(cat <<'EOF'
B=$1; R=$2; N=$3; M=$4
now=$(date +%s)
dur() { local s=$1; ((s<0)) && s=0; if ((s>=86400)); then printf '%dd%dh' $((s/86400)) $((s%86400/3600)); elif ((s>=3600)); then printf '%dh%02dm' $((s/3600)) $((s%3600/60)); elif ((s>=60)); then printf '%dm' $((s/60)); else printf '%ds' $s; fi; }
hb=$(cat "$B/state/watch_heartbeat" 2>/dev/null || echo 0); age=$((now - ${hb%.*}))
if [ "$hb" = 0 ]; then echo "   감시: 없음 (ops/setup.sh)"; elif [ $age -gt 300 ]; then echo "   감시: ⚠ $(dur $age) 동안 갱신 없음"; else echo "   감시: 정상"; fi
printf '   디스크 %s 남음' "$(df -hP "$R" 2>/dev/null | awk 'NR==2{print $4}')"
nvidia-smi --query-gpu=index,memory.used,memory.total,utilization.gpu --format=csv,noheader,nounits 2>/dev/null \
  | awk -F', *' '{printf "  GPU%s %d/%dMiB %d%%", $1, $2, $3, $4}'
echo
if [ -d "$B/repo/.git" ]; then
  cd "$B/repo"
  echo "   코드: $(git rev-parse --abbrev-ref HEAD) $(git log -1 --format='%h %s' | cut -c1-60), main 보다 $(git rev-list --count HEAD.."$M") 뒤처짐, 커밋 안 된 변경 $(git status --porcelain --untracked-files=no | wc -l)"
  [ -f .server/env.sh ] || echo "   ⚠ .server/env.sh 없음 (SETUP.md 로 세팅 필요)"
fi
rows=$(for d in "$R"/*/; do
  d=${d%/}; x=${d##*/}; case "$x" in _*) continue ;; esac
  [ -f "$d/launch.env" ] || continue
  echo "$(cat "$d/start_time" 2>/dev/null || stat -c %Y "$d") $x"
done | sort -rn)
[ -n "$rows" ] || { echo "   (실행 없음)"; exit 0; }
[ "$N" -gt 0 ] && rows=$(head -n "$N" <<<"$rows")
printf '   %-28s %-8s %-11s %-5s %-6s %-7s %-7s %s\n' RUN STATUS 판정 이벤트 점검 GPU 경과 마지막활동
while read -r st0 x; do
  d="$R/$x"
  st=$(awk '{print $1; exit}' "$d/status" 2>/dev/null); st=${st:-?}
  w=$(awk '{print $1; exit}' "$d/.watch" 2>/dev/null); w=${w:--}
  ev=$(cat "$d/events.log" 2>/dev/null | wc -l)
  rv=$(sed -n 's/^REVIEW_EVERY_MIN=//p' "$d/monitor.conf" 2>/dev/null | tail -n1); rv=${rv:-0}; [ "$rv" = 0 ] && rv=- || rv="${rv}m"
  g=$( . "$d/launch.env" >/dev/null 2>&1; echo "${GPUS:--}")
  if [ "$st" = RUNNING ]; then el=$(dur $((now - st0)))
  else el=$(sed -n 's/.*duration=\([0-9]*\)s.*/\1/p' "$d/status" 2>/dev/null); el=$([ -n "$el" ] && dur "$el" || echo -); fi
  act=0; for f in metrics.jsonl heartbeat stdout.log stderr.log; do t=$(stat -c %Y "$d/$f" 2>/dev/null || echo 0); ((t > act)) && act=$t; done
  la=$( ((act > 0)) && echo "$(dur $((now - act))) 전" || echo -)
  printf '   %-28s %-8s %-11s %-5s %-6s %-7s %-7s %s\n' "${x:0:28}" "$st" "$w" "$ev" "$rv" "$g" "$el" "$la"
done <<<"$rows"
EOF
)

for s in "${servers[@]}"; do
  load_server "$s"
  echo "== $s ($SSH_HOST)"
  if ! rbash_t 40 "$script" "$REMOTE_BASE" "$RUNS_ROOT" "$n" "$MAIN_BRANCH" 2>/dev/null; then
    echo "   (접속 실패: ssh -F config/ssh_config $SSH_HOST true 로 확인)"; continue
  fi
  fetch_branch
  ref="refs/remotes/$SERVER/$SRV_BRANCH"
  if hgit rev-parse -q --verify "$ref" >/dev/null; then
    stat=$(hgit diff --shortstat "$MAIN_BRANCH...$ref" | sed 's/^ *//')
    nloc=$(hgit log --format=%s "$MAIN_BRANCH..$ref" | grep -c '^\[local\]')
    nup=$(hgit cherry "$MAIN_BRANCH" "$ref" 2>/dev/null | grep '^+' | while read -r _ h; do hgit log -1 --format=%s "$h"; done | grep -c '^\[upstream\]')
    echo "   서버 차이(main 대비): ${stat:-없음}  [local] ${nloc}개, main 에 안 들어간 [upstream] ${nup}개$( ((nup > 0)) && echo "  → ops/upstream.sh $s")"
  fi
done
