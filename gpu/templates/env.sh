# 이 서버 전용 실행 환경. 정식 실행(run_wrapper), 디버그(dbg.sh), 확인 실행(smoke.sh) 전에 source 됩니다.
# 비대화형 셸에서 동작해야 합니다 (alias, .bashrc 에 의존하지 않기).
# 출력 위치는 run_wrapper 가 RUN_DIR 로 넘겨주므로 여기서 정하지 않습니다.

# conda 환경
source $HOME/miniconda3/etc/profile.d/conda.sh
conda activate myenv

# 공통 코드가 읽는 경로들의 이 서버 값
export DATA_DIR=/data/shared/dataset
export HF_HOME=/data/<계정>/hf_cache

# 분산 학습 (필요할 때만)
# export NCCL_SOCKET_IFNAME=ib0
# export NCCL_IB_DISABLE=0

