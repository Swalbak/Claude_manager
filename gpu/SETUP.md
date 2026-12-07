# GPU 서버 세팅 절차 (작업 세션이 따라 하는 문서)

main 서버에서 `ops/setup.sh <서버>` 를 실행하면 이 디렉터리(`REMOTE_BASE`)에 다음이 준비된다.
- 스크립트, 규칙
- 코드 저장소(`repo/`, 브랜치 `srv/<서버>`)
- 감시(`watch.py`)

이 문서는 그다음 단계, 즉 **이 서버에서 코드가 돌아가게 만드는 일**이다. 사용자가 이 서버에 로그인해 이 디렉터리에서 `claude` 를 실행하고 "SETUP.md 대로 세팅해줘" 라고 하거나, main 이 `ops/ask.sh <서버> --setup` 으로 맡긴다.

목표는 아래 세 파일을 만들어 `[local]` 로 커밋하고, `bin/doctor.sh` 에 FAIL 이 없게 하는 것이다.

| 파일 | 내용 |
| --- | --- |
| `repo/.server/env.sh` | 이 서버에서 코드를 실행하기 전에 적용할 환경 |
| `repo/.server/smoke.sh` | 1~2분 안에 끝나는 확인 실행 |
| `repo/.server/NOTES.md` | 이 서버에 대해 알아낸 것 |

## 1. 현재 상태 확인

```
bin/doctor.sh
bin/envinfo.sh
```

- FAIL 이 도구 부족(git, python3, tmux 등)이면 설치가 필요하다. 설치는 직접 하지 않는다. 대화형이면 사용자에게 묻고, 맡김이면 보고한다.
- `repo/README*`, `requirements*.txt`, `environment*.yml`, `pyproject.toml`, `setup.py` 를 읽고 이 코드가 무엇을 필요로 하는지 파악한다. 확인할 것:
  - python 버전, torch, CUDA
  - 데이터 경로
  - 환경 변수

## 2. 실행 환경 정하기

먼저 **이 서버에서 써도 되는 GPU** 를 확인한다. 지시문에 있으면 그것만 쓴다. 대화형이면 사용자에게 묻는다. 비어 보이는 GPU 라도 허가 없이 쓰지 않는다.


1. `bin/envinfo.sh` 의 conda 환경 목록과 각 환경의 python, torch, CUDA 를 확인한다.
2. 이 코드에 맞는 환경을 고른다.
   - 후보가 여럿이거나 맞는 게 없으면 대화형은 사용자에게 묻고, 맡김은 후보와 이유를 보고한다.
3. 새 환경을 만들거나 패키지를 설치해야 하면 정확한 명령을 제시하고 승인을 받는다 (직접 설치하지 않음).
4. 데이터, 모델 가중치, 캐시(`HF_HOME` 등)의 위치를 찾는다. 공용 디스크와 개인 디렉터리 규칙을 존중한다. 모르면 묻는다.

## 3. `.server/env.sh` 만들기

`templates/env.sh` 를 복사해 채운다.

```
mkdir -p repo/.server && cp templates/env.sh repo/.server/env.sh
```

- **비대화형 셸에서 동작해야 한다.** `run_wrapper.sh`, `dbg.sh`, `smoke.sh` 가 `source` 한다. 그래서 conda 는 `source <conda 경로>/etc/profile.d/conda.sh && conda activate <환경>` 형식으로 쓴다.
- **공통 코드가 읽는 환경 변수의 실제 값을 여기에 둔다.** 예: `DATA_DIR`, `HF_HOME`, `NCCL_*`.
- **출력 위치는 `$RUN_DIR` 이다.** `run_wrapper` 가 넣어 주므로 여기서 정하지 않는다.

## 4. `.server/smoke.sh` 만들기

`templates/smoke.sh` 를 참고해, **1~2분 안에 끝나는 가장 작은 실행**을 만든다.
- 예: 학습 스크립트를 2~5 step 만, 작은 배치로, 체크포인트 저장 없이 돌린다.
- 코드에 그런 옵션이 없으면 짧게 돌리는 별도 스크립트를 만든다. 공통으로 쓸 만하면 `[upstream]` 후보다.
- 출력은 `$RUN_DIR` 아래에만 쓴다. 성공하면 exit 0.
- 목적: main 이 바뀐 뒤 이 서버에서 여전히 돌아가는지 확인하는 것이다. 정확도를 보는 것이 아니다.

실행해서 통과할 때까지 고친다.

```
bin/smoke.sh --gpus <허가 GPU>      # GPU 없이 확인할 수 있는 코드면 --gpus none
```

## 5. 코드를 고쳐야 할 때

이 서버에서 돌리려면 코드 수정이 필요한 경우가 있다 (라이브러리 버전 차이, 하드웨어 차이 등). `CLAUDE.md` 의 "코드 관리 규칙"을 따른다.

1. 먼저 `.server/env.sh` 로 해결할 수 있는지 본다.
2. 코드 수정이 이 서버에만 필요하면 `[local]` 로 커밋한다.
3. 모든 서버에 해당하는 버그면 `[upstream]` 으로 따로 커밋한다.

## 6. 학습 코드의 감시 연동 확인

감시가 loss 급등, NaN, 멈춤을 잡으려면 학습 코드가 다음을 해야 한다.
- `$RUN_DIR/metrics.jsonl` 에 step 마다 한 줄을 남긴다. 예: `{"step":10,"time":...,"loss":...,"grad_norm":...,"lr":...}`
- 끝날 때 `$RUN_DIR/metrics.json` 을 남긴다.

이미 그렇게 하는지 확인한다. 안 하면 그 사실을 보고한다. `templates/hub_metrics.py` 를 공통 코드에 넣는 것이 방법이고, 이는 `[upstream]` 후보다. 학습 코드의 로직이나 지표 계산은 바꾸지 않는다.

## 7. 마무리

1. `repo/.server/NOTES.md` 를 채운다 (`templates/NOTES.md` 형식).
2. 커밋한다: `git -C repo add .server && git -C repo commit -m "[local] .server 초기 설정"`
3. 다시 점검한다: `bin/doctor.sh`
4. 보고한다. 형식은 다음과 같다.

```
서버: <서버>
환경: <conda 환경, python, torch, CUDA, GPU 종류·개수>
사용한 GPU: <확인 실행에 쓴 허가 GPU>
.server/env.sh: <핵심 내용 요약>
확인 실행: 통과 / 실패 (+ 마지막 출력 몇 줄)
커밋: <해시 [local|upstream] 제목 목록>
감시 연동: metrics.jsonl 기록 여부
사용자 승인이 필요한 일: <설치 명령 등, 없으면 "없음">
```
