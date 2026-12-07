#!/usr/bin/env bash
# main 저장소 준비. config/hub.conf 의 REPO_DIR 이 없으면 새로 만들고, 있으면 상태만 확인합니다.
# 이미 쓰는 저장소가 있으면 REPO_DIR 에 그 경로를 적고 이 스크립트로 확인하세요.
# 사용법: ops/init_repo.sh
source "$(dirname "$0")/lib.sh"
if [ ! -e "$REPO_DIR" ]; then
  mkdir -p "$REPO_DIR"
  git -C "$REPO_DIR" init -q -b "$MAIN_BRANCH"
  printf '# 공통 코드\n\n서버별 차이는 각 GPU 서버의 srv/<서버> 브랜치에 있습니다 (.server/ 등).\n' > "$REPO_DIR/README.md"
  printf '__pycache__/\n*.pyc\n.venv/\nwandb/\noutputs/\ncheckpoints/\n*.pt\n*.pth\n*.ckpt\n*.safetensors\n' > "$REPO_DIR/.gitignore"
  echo "새 저장소를 만들었습니다: $REPO_DIR (브랜치 $MAIN_BRANCH)"
fi
git -C "$REPO_DIR" rev-parse --git-dir >/dev/null 2>&1 || die "$REPO_DIR 은 git 저장소가 아닙니다"
# 커밋 작성자: 이 저장소에만 적용 (전역 git 설정은 건드리지 않음)
git -C "$REPO_DIR" config user.name  >/dev/null || git -C "$REPO_DIR" config user.name  "main-claude"
git -C "$REPO_DIR" config user.email >/dev/null || git -C "$REPO_DIR" config user.email "main-claude@hub.local"
if ! git -C "$REPO_DIR" rev-parse -q --verify "refs/heads/$MAIN_BRANCH" >/dev/null; then
  if [ -z "$(git -C "$REPO_DIR" rev-parse -q --verify HEAD)" ]; then
    git -C "$REPO_DIR" checkout -q -B "$MAIN_BRANCH"
    git -C "$REPO_DIR" add -A && git -C "$REPO_DIR" commit -q -m "초기 커밋" && echo "초기 커밋을 만들었습니다"
  else
    die "브랜치 $MAIN_BRANCH 이 없습니다. config/hub.conf 의 MAIN_BRANCH 를 실제 브랜치 이름으로 고치세요."
  fi
fi
cur=$(git -C "$REPO_DIR" rev-parse --abbrev-ref HEAD)
echo "저장소: $REPO_DIR"
echo "  현재 브랜치: $cur$( [ "$cur" = "$MAIN_BRANCH" ] || echo "  (주의: main 세션은 $MAIN_BRANCH 에서 작업합니다)")"
echo "  최근 커밋: $(git -C "$REPO_DIR" log -1 --format='%h %s (%cr)')"
echo "  커밋 안 된 변경: $(git -C "$REPO_DIR" status --porcelain | wc -l)개"
echo "  서버 원격: $(git -C "$REPO_DIR" remote | paste -sd' ')"
