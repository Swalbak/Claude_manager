#!/usr/bin/env bash
# 서버 환경 정보 (읽기 전용): OS, GPU, 드라이버, 디스크, conda 환경 목록, (env.sh 가 있으면) python/torch
source "$(dirname "$0")/common.sh"
echo "host: $(hostname)  os: $(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")  cpu: $(nproc)코어  mem: $(free -g | awk '/Mem:/{print $2"G"}')"
nvidia-smi --query-gpu=index,name,driver_version,memory.used,memory.total,utilization.gpu --format=csv,noheader 2>/dev/null | sed 's/^/gpu: /' || echo "gpu: nvidia-smi 없음"
nvcc --version 2>/dev/null | tail -n1 | sed 's/^/nvcc: /'
df -hP "$RUNS_ROOT" 2>/dev/null | awk 'NR==2{print "disk(RUNS_ROOT): " $4 " 남음 / " $2}'
for c in conda mamba micromamba; do command -v $c >/dev/null 2>&1 && { echo "$c: $(command -v $c)"; $c env list 2>/dev/null | grep -v '^#' | sed '/^$/d; s/^/  env: /'; break; }; done
ls -d ~/miniconda3 ~/anaconda3 ~/miniforge3 /opt/conda 2>/dev/null | sed 's/^/conda 후보: /'
if [ -f "$REPO/.server/env.sh" ]; then
  ( cd "$REPO" && source .server/env.sh >/dev/null 2>&1
    echo "python: $(command -v python) $(python -V 2>&1)"
    python - <<'EOF' 2>/dev/null || echo "torch: 없음"
import torch
print("torch:", torch.__version__, "cuda:", torch.version.cuda, "available:", torch.cuda.is_available(), "devices:", torch.cuda.device_count())
EOF
  ) < /dev/null
fi
