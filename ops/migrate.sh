#!/usr/bin/env bash
# 실행 하나의 중간 결과(체크포인트, 지표, 로그)를 다른 GPU 서버로 옮깁니다. 원래 서버의 결과는 그대로 둡니다.
#   옮겨지는 곳: <새 서버>의 RUNS_ROOT/_imports/<원래 서버>__<실행>/   (ORIGIN 파일에 출처 기록)
#   경로: 원래 서버 → main 서버(TRANSFER_DIR, 임시) → 새 서버. 끝나면 main 의 임시 사본은 지웁니다.
#   그다음: ops/run.sh <새 서버> <원래 이름>-m1 --gpus .. --from <원래 서버>:<실행> -- <이어서 실행하는 명령>
#           실험 코드에는 RESUME_DIR=<옮겨 온 디렉터리> 가 전달됩니다 (거기서 체크포인트를 찾아 재개).
# 사용법: ops/migrate.sh <원래 서버> <실행 이름> <새 서버> [--only '<패턴>']... [--dry-run]
#   --only    옮길 파일 패턴 (rsync 형식, 예: --only 'checkpoints/last.pt' --only 'checkpoints/step_9000/***').
#             생략하면 code/ 를 뺀 전부. 기록 파일(meta.json, status, launch.env, metrics*, events.log)은 항상 옮김.
#   --dry-run 옮길 크기와 디스크 여유만 확인
source "$(dirname "$0")/lib.sh"
[ $# -ge 3 ] || { sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
src="$1"; run="$2"; dst="$3"; shift 3
only=(); dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --only) only+=("$2"); shift 2 ;;
    --dry-run) dry=1; shift ;;
    *) die "알 수 없는 옵션: $1" ;;
  esac
done
valid_run_name "$run" || die "잘못된 실행 이름: $run"
[ "$src" != "$dst" ] || die "원래 서버와 새 서버가 같습니다"
: "${TRANSFER_DIR:=$STATE/transfer}" "${TRANSFER_MIN_FREE_GB:=50}"
gb() { awk -v b="$1" 'BEGIN{ if (b>=1073741824) printf "%.1fGB", b/1073741824; else if (b>=1048576) printf "%.1fMB", b/1048576; else printf "%.0fKB", b/1024 }'; }

# 새 서버 확인
load_server "$dst"
DST_HOST="$SSH_HOST"; DST_RUNS="$RUNS_ROOT"
imp="$DST_RUNS/_imports/${src}__${run}"
dinfo=$(rbash 'imp=$1; R=$2; mkdir -p "$R/_imports" || exit 1
  [ -f "$imp/ORIGIN" ] && { echo "EXISTS"; exit 0; }
  echo "FREE $(df -B1 --output=avail "$R" | tail -n1 | tr -d " ")"' "$imp" "$DST_RUNS") || die "[$dst] 접속 또는 디렉터리 준비 실패"
[ "$dinfo" = EXISTS ] && die "[$dst] 이미 옮겨 온 결과가 있습니다: $imp (다시 옮기려면 사용자 확인 후 그 디렉터리를 지우세요)"
dst_free=${dinfo#FREE }

# 원래 서버 확인
load_server "$src"
SRC_DIR="$RUNS_ROOT/$run"
sinfo=$(rbash 'd=$1; [ -d "$d" ] || { echo "NONE"; exit 0; }; echo "ST $(head -n1 "$d/status" 2>/dev/null)"' "$SRC_DIR") \
  || die "[$src] 접속 실패. 원래 서버에 접속할 수 없으면 옮길 수 없습니다 (main 에 미리 가져온 결과가 있으면 results/$src/$run 참고)"
[ "$sinfo" = NONE ] && die "[$src] 실행이 없습니다: $SRC_DIR"
st="${sinfo#ST }"
case "$st" in RUNNING*) info "주의: 원래 실행이 아직 RUNNING 입니다. 체크포인트가 쓰이는 중일 수 있습니다 (먼저 ops/kill_run.sh 권장)";; esac

filt=(--exclude='/code/')
if [ ${#only[@]} -gt 0 ]; then
  filt+=(-m --include='/meta.json' --include='/status' --include='/launch.env' --include='/metrics.json' \
         --include='/metrics.jsonl' --include='/events.log' --include='/review.log')
  for p in "${only[@]}"; do filt+=(--include="$p"); done
  filt+=(--include='*/' --exclude='*')
fi

# 크기 계산 (rsync 시험 실행)
mkdir -p "$TRANSFER_DIR"
size=$(rsync -a -s -n --stats -e "$RSYNC_RSH" "${filt[@]}" "$SSH_HOST:$SRC_DIR/" "$TRANSFER_DIR/.probe/" 2>/dev/null \
  | sed -n 's/^Total file size: \([0-9,]*\).*/\1/p' | tr -d ,)
rmdir "$TRANSFER_DIR/.probe" 2>/dev/null
[ -n "$size" ] || die "크기 계산 실패"
main_free=$(df -B1 --output=avail "$TRANSFER_DIR" | tail -n1 | tr -d ' ')
need_main=$(( size + TRANSFER_MIN_FREE_GB * 1073741824 ))
echo "옮길 크기: $(gb "$size")   main 여유: $(gb "$main_free") (최소 ${TRANSFER_MIN_FREE_GB}GB 는 남김)   [$dst] 여유: $(gb "$dst_free")"
(( main_free > need_main )) || die "main 서버 디스크가 부족합니다 (공용 서버이므로 ${TRANSFER_MIN_FREE_GB}GB 는 남깁니다). --only 로 필요한 체크포인트만 고르세요"
(( dst_free > size )) || die "[$dst] 디스크가 부족합니다"
[ "$dry" = 1 ] && { echo "(--dry-run: 옮기지 않음)"; exit 0; }

tmp="$TRANSFER_DIR/${src}__${run}"
trap 'case "$tmp" in "$TRANSFER_DIR"/*) rm -rf -- "$tmp";; esac' EXIT
info "[1/2] $src → main ($tmp)"
rsync -a -s --partial -e "$RSYNC_RSH" "${filt[@]}" "$SSH_HOST:$SRC_DIR/" "$tmp/" || die "원래 서버에서 가져오기 실패 (다시 실행하면 이어서 받습니다)"
trap - EXIT          # 실패 시 재시도할 수 있게, 성공하기 전까지는 임시 사본을 남김
{
  echo "from_server=$src"; echo "from_run=$run"; echo "from_path=$SRC_DIR"
  echo "from_status=$st"; echo "migrated_at=$(date -Is)"
  [ ${#only[@]} -gt 0 ] && echo "only=${only[*]}"
} > "$TRANSFER_DIR/.origin.${src}__${run}"

load_server "$dst"
info "[2/2] main → $dst ($imp)"
rsync -a -s --partial -e "$RSYNC_RSH" "$tmp/" "$SSH_HOST:$imp/" || die "새 서버로 보내기 실패 (다시 실행하면 이어서 보냅니다)"
rsync -a -s -e "$RSYNC_RSH" "$TRANSFER_DIR/.origin.${src}__${run}" "$SSH_HOST:$imp/ORIGIN" || die "ORIGIN 기록 실패"
cmd=$(jq -r '.command // empty' "$tmp/meta.json" 2>/dev/null)
ckpts=$( cd "$tmp" && find . -path ./code -prune -o -type f \( -name '*.pt' -o -name '*.pth' -o -name '*.ckpt' -o -name '*.safetensors' -o -name '*.bin' \) -printf '%P\n' 2>/dev/null | head -n 10)
case "$tmp" in "$TRANSFER_DIR"/*) rm -rf -- "$tmp" "$TRANSFER_DIR/.origin.${src}__${run}" ;; esac

echo "옮김: [$src] $run → [$dst] $imp ($(gb "$size"))"
[ -n "$ckpts" ] && { echo "체크포인트:"; sed 's/^/  /' <<<"$ckpts"; }
[ -n "$cmd" ] && echo "원래 명령: $cmd"
echo "다음: ops/run.sh $dst ${run}-m1 --gpus <허가 GPU> --from $src:$run -- <재개 명령 (예: 원래 명령 + --resume \$RESUME_DIR/...)>"
echo "      (코드가 재개를 지원해야 합니다. 원래 서버와 GPU 종류·개수가 다르면 배치 크기 등을 맞추는 일은 $dst 의 작업 세션에 맡기세요)"
