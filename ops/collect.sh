#!/usr/bin/env bash
# 실행 결과 중 작은 파일만 main 서버의 results/<서버>/<실행>/ 으로 가져옵니다. 체크포인트와 코드 사본은 가져오지 않습니다.
# 기본: 기록(meta, status, events, review), 지표(metrics.json/jsonl), 로그, 정기 점검 전문,
#       그리고 실행 디렉터리 안의 그림·표·설정 파일(*.png *.pdf *.svg *.csv *.tsv *.json *.yaml *.yml *.txt *.md)
# 사용법: ops/collect.sh <서버> <실행 이름> [--with '<패턴>']... [--max-size 50M]
#   --with  추가로 가져올 파일 패턴 (rsync 형식, 예: --with 'samples/***' --with '*.npy')
source "$(dirname "$0")/lib.sh"
[ $# -ge 2 ] || { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
load_server "$1"; run="$2"; shift 2
valid_run_name "$run" || die "잘못된 실행 이름: $run"
maxs=50M; extra=()
while [ $# -gt 0 ]; do
  case "$1" in
    --with) extra+=(--include="$2"); shift 2 ;;
    --max-size) maxs="$2"; shift 2 ;;
    *) die "알 수 없는 옵션: $1" ;;
  esac
done
dst="$ROOT/results/$SERVER/$run"; mkdir -p "$dst"
rsync -a -s -m -e "$RSYNC_RSH" --max-size="$maxs" \
  --exclude='/code/' --exclude='checkpoints/' --exclude='ckpt*/' --exclude='*.pt' --exclude='*.pth' --exclude='*.ckpt' --exclude='*.safetensors' --exclude='*.bin' \
  "${extra[@]}" \
  --include='*/' \
  --include='*.png' --include='*.pdf' --include='*.svg' --include='*.csv' --include='*.tsv' \
  --include='*.json' --include='*.jsonl' --include='*.yaml' --include='*.yml' --include='*.txt' --include='*.md' \
  --include='/status' --include='/events.log' --include='/review.log' --include='/stdout.log' --include='/stderr.log' \
  --include='/launch.env' --include='/monitor.conf' \
  --exclude='*' \
  "$SSH_HOST:$RUNS_ROOT/$run/" "$dst/" || die "가져오기 실패 (실행 이름과 접속 확인)"
echo "가져옴: $dst"
( cd "$dst" && find . -type f -printf '%s\t%P\n' | sort -k2 | awk -F'\t' '{s=$1; u="B"; if(s>1048576){s/=1048576;u="M"}else if(s>1024){s/=1024;u="K"}; printf "  %6.1f%s  %s\n", s, u, $2}' | head -n 60 )
echo "(${maxs} 넘는 파일은 제외됨. 체크포인트는 필요하면 사용자 확인 후 따로 가져옵니다)"
