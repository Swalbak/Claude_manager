#!/usr/bin/env bash
# 정기 점검: 이 서버의 Claude(가벼운 모델, 읽기 전용)가 실행 하나를 보고 정상/주의/문제를 판정합니다.
# watch.py 가 REVIEW_EVERY_MIN 마다 호출합니다. 직접 실행해도 됩니다.
# 사용법: review.sh <실행 디렉터리>
# 결과: RUN_DIR/reviews/<시각>.md (전문), RUN_DIR/review.log (한 줄),
#       주의·문제이면 RUN_DIR/events.log 에 REVIEW_WARN / REVIEW_BAD 추가 + Discord
# 종료 코드 75: 다른 Claude 작업(ask)이 실행 중이라 미룸
source "$(dirname "$0")/common.sh"
d="$1"; [ -d "$d" ] || { echo "실행 디렉터리 없음: $d"; exit 2; }
name=$(basename "$d")
exec 9>"$HUB/state/claude.lock"
flock -n 9 || { echo "다른 Claude 작업이 실행 중이라 미룹니다"; exit 75; }

ts=$(date +%Y%m%d-%H%M%S)
mkdir -p "$d/reviews"
pf="$HUB/state/review-$ts.prompt"
{
  echo "[정기 점검] 서버: $SERVER   실행: $name   실행 디렉터리: $d"
  echo "CLAUDE.md 의 '정기 점검' 절을 따른다. 응답 첫 줄은 반드시 '판정: 정상', '판정: 주의', '판정: 문제' 중 하나."
  echo "아래 자료로 부족하면 실행 디렉터리의 파일을 직접 읽어도 된다 (checkpoints/ 제외)."
  echo
  echo "## status";            head -n1 "$d/status" 2>/dev/null
  echo "## 경과";              s=$(cat "$d/start_time" 2>/dev/null || date +%s); echo "$(( ($(date +%s) - s) / 60 ))분"
  echo "## meta.json";         head -c 1500 "$d/meta.json" 2>/dev/null; echo
  echo "## 감시 설정(monitor.conf)"; cat "$d/monitor.conf" 2>/dev/null
  echo "## 감시 이벤트(최근 10)"; tail -n 10 "$d/events.log" 2>/dev/null || echo "(없음)"
  echo "## 직전 점검(최근 3)";  tail -n 3 "$d/review.log" 2>/dev/null || echo "(처음)"
  echo "## metrics.jsonl 요약"; python3 "$HUB/bin/metrics_summary.py" "$d/metrics.jsonl" 20 2>/dev/null
  echo "## stdout.log 마지막 40줄"; clean_tail "$d/stdout.log" 40
  echo "## stderr.log 마지막 40줄"; clean_tail "$d/stderr.log" 40
} > "$pf"

cd "$HUB" || exit 1
eval "timeout -k 30 ${REVIEW_TIMEOUT_MIN:-10}m env $CLAUDE_CMD -p \"\$(cat \"\$pf\")\" --model \"\$REVIEW_MODEL\" --output-format json --settings \"\$HUB/.claude/review_settings.json\" --add-dir \"\$RUNS_ROOT\"" \
  < /dev/null > "$pf.json" 2> "$pf.err"
rc=$?
read -r -d '' PY <<'EOF'
import json, sys
try:
    j = json.load(open(sys.argv[1]))
except Exception:
    print("PARSE_FAIL"); sys.exit()
print(j.get("total_cost_usd", j.get("cost_usd", "?")))
print(j.get("result") or "")
EOF
out=$(python3 -c "$PY" "$pf.json")
cost=$(head -n1 <<<"$out"); text=$(tail -n +2 <<<"$out")
if [ "$cost" = PARSE_FAIL ] || [ -z "$text" ]; then
  text="판정: 주의"$'\n'"정기 점검 실행 실패 (exit=$rc): $(tail -n 3 "$pf.err" 2>/dev/null | tr '\n' ' ')"
  cost="?"
fi
verdict=$(head -n 5 <<<"$text" | grep -o '판정: *\(정상\|주의\|문제\)' | head -n1 | sed 's/판정: *//')
[ -n "$verdict" ] || verdict=주의
summary=$(grep -v '^[[:space:]]*$' <<<"$text" | grep -v '판정:' | head -n1 | cut -c1-200)

printf '%s\n' "$text" > "$d/reviews/$ts.md"
printf '%s\t%s\t%s\t$%s\n' "$(date +%s)" "$verdict" "$summary" "$cost" >> "$d/review.log"
case "$verdict" in
  주의) typ=REVIEW_WARN ;;
  문제) typ=REVIEW_BAD ;;
  *) typ="" ;;
esac
if [ -n "$typ" ]; then
  printf '%s\t%s\t%s\n' "$(date +%s)" "$typ" "$summary (전문: reviews/$ts.md)" >> "$d/events.log"
  notify "🔎 [$SERVER] $name 정기 점검 $verdict: $summary"
fi
rm -f "$pf" "$pf.json" "$pf.err"
echo "$verdict $summary"
