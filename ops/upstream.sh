#!/usr/bin/env bash
# 서버 브랜치에서 아직 main 에 들어가지 않은 [upstream] 커밋(모든 서버에 해당하는 수정 후보)을 보여줍니다.
# main Claude 는 내용을 검토한 뒤 main 에 반영합니다:
#   그대로:      git -C repo cherry-pick <해시>      (반영 후 다음 동기화 때 서버 브랜치에서 자동으로 빠짐)
#   다듬어서:    main 에서 직접 고쳐 커밋             (다음 동기화 때 충돌이 나면 그 서버 Claude 가 main 쪽으로 정리)
# 사용법: ops/upstream.sh <서버> [--diff]     --diff: 커밋별 전체 diff 표시 (기본: 파일 목록)
source "$(dirname "$0")/lib.sh"
load_server "$1"; full=0; [ "$2" = "--diff" ] && full=1
fetch_branch || info "(가져오기 실패: 마지막으로 가져온 브랜치 기준으로 표시)"
ref="refs/remotes/$SERVER/$SRV_BRANCH"
hgit rev-parse -q --verify "$ref" >/dev/null || die "srv/$SERVER 브랜치를 아직 가져오지 못했습니다 (ops/setup.sh $SERVER)"
echo "== srv/$SERVER vs $MAIN_BRANCH: $(hgit diff --shortstat "$MAIN_BRANCH...$ref" | sed 's/^ *//')"
echo "서버 커밋 (main 에 같은 내용이 없는 것):"
found=0
while read -r mark h; do
  [ "$mark" = "+" ] || continue
  s=$(hgit log -1 --format=%s "$h")
  echo "  $(hgit log -1 --format='%h %s (%cr)' "$h")"
  case "$s" in \[upstream\]*) found=1; ups+=("$h") ;; esac
done < <(hgit cherry "$MAIN_BRANCH" "$ref")
[ "$found" = 1 ] || { echo "main 에 반영할 [upstream] 커밋이 없습니다."; exit 0; }
for h in "${ups[@]}"; do
  echo
  echo "################ $(hgit log -1 --format='%h %s' "$h")"
  hgit log -1 --format='%b' "$h" | sed '/^$/d'
  if [ "$full" = 1 ]; then hgit show --format= "$h"; else hgit show --stat --format= "$h"; fi
done
