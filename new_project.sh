#!/usr/bin/env bash
# 새 프로젝트 폴더를 만듭니다. 프로젝트끼리는 완전히 독립입니다 (코드 저장소, 서버 등록, GPU 허가, 기록, 실행 결과).
# 공통 도구(ops/, gpu/, main 규칙)는 이 폴더(gpu_hub)에 한 벌만 있고, 프로젝트 폴더는 링크로 씁니다.
# 그래서 도구를 고치면 모든 프로젝트에 바로 반영됩니다 (GPU 서버에는 각 프로젝트에서 ops/setup.sh 를 다시 실행해야 반영).
#
# 사용법: gpu_hub/new_project.sh <이름> [--dir <만들 위치>] [--from <기존 프로젝트 폴더>] [--repo <기존 git 저장소>]
#   --dir   기본: gpu_hub 옆의 projects/<이름>   (예: ~/projects/<이름>)
#   --from  그 프로젝트의 서버 접속 정보(config/servers, ssh_config, keys, secrets)를 복사. GPU 허가와 기록은 복사하지 않음
#   --repo  이미 쓰는 실험 코드 저장소를 복제해서 repo/ 로 사용 (없으면 빈 저장소를 만듦)
set -e
HUB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
die() { echo "오류: $*" >&2; exit 1; }
[ $# -ge 1 ] || { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
name="$1"; shift
[[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || die "프로젝트 이름은 영문, 숫자, _ - 만 씁니다: $name"
dir=""; from=""; repo=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dir) dir="$2"; shift 2 ;;
    --from) from="$2"; shift 2 ;;
    --repo) repo="$2"; shift 2 ;;
    *) die "알 수 없는 옵션: $1" ;;
  esac
done
: "${dir:=$(dirname "$HUB")/projects/$name}"
case "$dir" in /*) ;; *) dir="$PWD/$dir" ;; esac
[ -e "$dir" ] && die "이미 있습니다: $dir"
if [ -n "$from" ]; then
  [ -f "$from/config/hub.conf" ] || die "--from 이 프로젝트 폴더가 아닙니다: $from"
fi

T="$HUB/project_template"
mkdir -p "$dir"
# 프로젝트를 도구 폴더(gpu_hub) 안에 만들면, 도구 저장소에 올라가지 않도록 이 머신의 제외 목록(.git/info/exclude, 업로드 안 됨)에 추가
real="$(cd "$dir" && pwd -P)"
case "$real/" in
  "$HUB"/*)
    if [ -d "$HUB/.git" ]; then
      rel="/${real#"$HUB"/}/"
      grep -qxF "$rel" "$HUB/.git/info/exclude" 2>/dev/null || echo "$rel" >> "$HUB/.git/info/exclude"
      echo "주의: 도구 폴더 안에 만들었습니다. 도구 저장소에서 제외했습니다 ($rel). 보통은 바깥(기본 위치)에 만드세요."
    fi ;;
esac
# 공통 도구는 링크 (한 벌만 관리)
ln -s "$HUB/ops" "$dir/ops"
ln -s "$HUB/gpu" "$dir/gpu"
ln -s "$HUB/project_template/CLAUDE.md" "$dir/CLAUDE.md"
ln -s "$HUB/README.md" "$dir/README.md"
mkdir -p "$dir/.claude"
ln -s "$T/.claude/settings.json" "$dir/.claude/settings.json"
# 프로젝트마다 따로 가지는 것
cp "$T/NOTES.md" "$T/.gitignore" "$dir/"
mkdir -p "$dir/config/servers" "$dir/config/keys" "$dir/config/secrets" "$dir/results" "$dir/state"
chmod 700 "$dir/config/keys" "$dir/config/secrets"
sed "s/^PROJECT=.*/PROJECT=$name/" "$T/config/hub.conf" > "$dir/config/hub.conf"
cp "$T/config/servers/example.conf.sample" "$dir/config/servers/"
if [ -n "$from" ]; then
  cp "$from/config/ssh_config" "$dir/config/ssh_config"
  cp "$from"/config/servers/*.conf "$dir/config/servers/" 2>/dev/null || true
  cp -a "$from/config/keys/." "$dir/config/keys/" 2>/dev/null || true
  cp -a "$from/config/secrets/." "$dir/config/secrets/" 2>/dev/null || true
  echo "서버 접속 정보 복사: $from ($(ls "$dir/config/servers" | grep -c '\.conf$') 개 서버). GPU 허가는 이 프로젝트 NOTES.md 에 새로 적어야 합니다."
else
  cp "$T/config/ssh_config" "$dir/config/ssh_config"
fi
if [ -n "$repo" ]; then
  git clone -q "$repo" "$dir/repo" || die "저장소 복제 실패: $repo"
  echo "코드 저장소 복제: $repo → $dir/repo"
fi
( cd "$dir" && ops/init_repo.sh )

cat <<EOF

프로젝트 '$name' 을 만들었습니다: $dir
  GPU 서버에서는 REMOTE_BASE/$name, RUNS_ROOT/$name 아래만 쓰고, tmux 소켓은 hub-$name 입니다.

다음:
  1) 실험 코드를 $dir/repo 에 넣고 커밋 (--repo 로 복제했다면 생략)
  2) 서버 등록: config/ssh_config 에 Host 블록, config/servers/<서버>.conf (example.conf.sample 참고)
  3) main 세션:  tmux -L hub new -s $name -c $dir   그리고  claude
     → "NOTES.md 읽고 시작하자. <서버>는 GPU 2,3번 사용 가능. <서버> 세팅해줘"
EOF
