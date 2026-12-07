#!/usr/bin/env bash
# Discord 웹훅으로 메시지 한 건을 보냅니다. 실패해도 조용히 넘어갑니다. (main 서버와 GPU 서버가 같이 씀)
# 사용법: notify.sh <웹훅 파일> <메시지...>
wf="$1"; shift
msg="$*"
if [ ! -r "$wf" ]; then echo "[notify] 웹훅 없음, 출력만 함: $msg" >&2; exit 0; fi
url=$(head -n1 "$wf" | tr -d '[:space:]')
[ -n "$url" ] || exit 0
msg="${msg:0:1900}"
if command -v python3 >/dev/null 2>&1; then
  payload=$(python3 -c 'import json,sys; print(json.dumps({"content": sys.argv[1], "allowed_mentions": {"parse": []}}))' "$msg")
elif command -v jq >/dev/null 2>&1; then
  payload=$(jq -nc --arg c "$msg" '{content:$c, allowed_mentions:{parse:[]}}')
else
  esc=$(printf '%s' "$msg" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' -e 's/\t/ /g' | awk 'BEGIN{ORS="\\n"}{print}')
  payload="{\"content\":\"$esc\",\"allowed_mentions\":{\"parse\":[]}}"
fi
curl -sS --max-time 10 -H 'Content-Type: application/json' -d "$payload" "$url" >/dev/null 2>&1 || true
exit 0
