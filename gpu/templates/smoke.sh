# 확인 실행: 1~2분 안에 끝나는 가장 작은 실행. 성공하면 exit 0.
# repo/ 에서 .server/env.sh 가 적용된 상태로 실행되고, 출력은 $RUN_DIR 아래에만 씁니다.
# 목적은 "main 이 바뀐 뒤에도 이 서버에서 돌아가는가" 확인이지 정확도가 아닙니다.
set -e
python train.py --max_steps 3 --batch_size 2 --save_ckpt false --out "$RUN_DIR"
