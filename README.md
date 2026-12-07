# gpu_hub 사용 안내

이 서버(main)에서 Claude 와 대화하면서 여러 GPU 서버의 실험을 실행하고 관리하는 구성입니다.

- **프로젝트:** 관계없는 프로젝트는 서로 완전히 독립입니다. 프로젝트마다 폴더, 코드 저장소, 서버 등록, GPU 허가, 기록, main Claude 세션이 따로 있습니다. 공통 도구만 이 폴더(`gpu_hub`)에 한 벌 있고 링크로 같이 씁니다.

- **코드:** 공통 코드는 main 브랜치 하나입니다. 각 GPU 서버는 그 위에 자기 서버용 수정을 얹은 브랜치(`srv/<서버>`)로 실행합니다.
- **결과:** 실행 결과와 체크포인트는 GPU 서버에만 쌓이고, 필요할 때 작은 파일만 main 으로 가져옵니다.
- **GPU 서버의 Claude:** 환경 세팅과 디버깅을 그 서버의 Claude 에게 맡깁니다.
- **감시:** 스크립트가 맡습니다. 1분마다 규칙을 검사하고, 원하면 그 서버의 Claude 가 정기 점검도 합니다.

## 0. 새 머신에서 시작하기

필요한 것: `git`, `python3`, `tmux`, `rsync`, `jq`, `ssh`, Claude Code (`claude`). GPU 서버에는 `git`, `python3`, `tmux`, `rsync` 와 Claude Code.

```bash
git clone <이 저장소 주소> ~/gpu_hub
cd ~/gpu_hub && claude
> 새 프로젝트 만들어줘. 이름은 prjA, 코드는 ~/code/prjA 에 있어
# → ~/projects/prjA 가 생김. 그 폴더에서 새 세션을 띄움
cd ~/projects/prjA && tmux -L hub new -s prjA claude
> gpu1 서버 추가해줘. 주소 …, 계정 …, GPU 2,3번 사용 가능
```

- 프로젝트 폴더(`projects/`)는 이 저장소에 들어가지 않습니다. 코드, 기록, 접속 정보, 키는 그 머신에만 있습니다.
- 도구를 고쳤으면 이 저장소에 커밋하고, 다른 머신에서는 `git pull` 하면 그 머신의 모든 프로젝트에 적용됩니다.

## 1. 구조

### 프로젝트 단위

```
main 서버                                       GPU 서버 gpu1 (여러 프로젝트가 같이 써도 나뉨)
~/gpu_hub/      공통 도구 한 벌   REMOTE_BASE/                (예: ~/hub)
  ops/  gpu/  project_template/                   prjA/  repo(srv/gpu1) bin/ CLAUDE.md ...
  new_project.sh  README.md                       prjB/  repo(srv/gpu1) bin/ CLAUDE.md ...
~/projects/                      RUNS_ROOT/                  (예: /data/<계정>/runs)
  prjA/  ← main Claude 세션 A                     prjA/<실행>/  결과, 체크포인트
    ops → gpu_hub/ops (링크)  gpu → (링크)        prjB/<실행>/
    CLAUDE.md → (링크)                          tmux: 소켓 hub-prjA, hub-prjB 따로
    config/  repo/  NOTES.md  results/  state/        (각각 hub-watch-gpu1, run-<실행>)
  prjB/  ← main Claude 세션 B
```

| 프로젝트마다 따로 | 모든 프로젝트가 같이 씀 |
| --- | --- |
| `repo/` (코드, main 브랜치), `NOTES.md` (GPU 허가, 기록) | `ops/` (명령), `gpu/` (GPU 서버 키트) |
| `config/` (서버 등록, ssh, 키, 웹훅), `state/`, `results/` | main 규칙 `CLAUDE.md`, 권한 설정, 이 안내 |
| GPU 서버의 `REMOTE_BASE/<프로젝트>`, `RUNS_ROOT/<프로젝트>`, tmux 소켓 `hub-<프로젝트>` | GPU 서버의 Claude 로그인 (`CLAUDE_CONFIG_DIR`) |
| main Claude 세션 (프로젝트 폴더에서 띄움) | |

- **독립성:** 한 프로젝트의 main Claude 는 자기 폴더와 GPU 서버의 자기 하위 폴더만 봅니다. 다른 프로젝트의 코드, 실행, 감시, 알림 기록과 섞이지 않습니다. Discord 알림에는 `[프로젝트]` 가 붙습니다.
- **같은 GPU 서버를 여러 프로젝트가 쓸 때:** GPU 허가는 프로젝트마다 따로 알려 주세요. 두 프로젝트에 같은 GPU 를 허가하면 서로 모르는 채로 겹칠 수 있습니다.
- **도구 갱신:** `gpu_hub/ops`, `gpu_hub/gpu` 를 고치면 모든 프로젝트에 바로 적용됩니다. GPU 서버 쪽은 각 프로젝트에서 `ops/setup.sh <서버>` 를 다시 실행해야 반영됩니다.

### 한 프로젝트 안

```
main 서버 (프로젝트 폴더)                         GPU 서버 (서버마다)
┌───────────────────────────────┐                ┌──────────────────────────────────────┐
│ main Claude  ← 사용자 대화    │  ssh(한 방향)  │ REMOTE_BASE/<프로젝트>/               │
│ repo/  (main 브랜치)          │ ─────────────▶ │   repo/  (srv/<서버> 브랜치)          │
│ ops/   명령 스크립트          │  git push main │     .server/env.sh, smoke.sh, NOTES.md│
│ gpu/   GPU 서버로 보내는 키트 │ ◀───────────── │   bin/   run_wrapper, watch.py ...    │
│ results/ 가져온 결과          │  git fetch srv │   CLAUDE.md, SETUP.md (작업 세션 규칙)│
└───────────────────────────────┘                │ RUNS_ROOT/<프로젝트>/<실행>/ 결과     │
                                                 │ tmux -L hub-<프로젝트>: 감시, 실행     │
                                                 └──────────────────────────────────────┘
```

- **실행:** `ops/run.sh`
  1. main 을 GPU 서버로 보냅니다.
  2. 서버 브랜치를 새 main 위로 rebase 합니다.
  3. 확인 실행을 합니다.
  4. 서버 브랜치 코드의 사본으로 정식 실행합니다.
- **감시:** GPU 서버의 `watch.py` 가 1분마다 검사합니다.
  - 이상이 생기면 `events.log` 에 기록하고 Discord 로 알립니다.
  - main 의 `wait_run.sh` 가 이 기록을 보고 main Claude 를 깨웁니다 (1~2분 안).
- **수정:** GPU 서버의 Claude 는 자기 브랜치에서만 고칩니다.
  - `[local]`: 그 서버 전용 수정입니다.
  - `[upstream]`: 공통 수정입니다. main Claude 가 검토해서 main 에 반영합니다.

## 2. 무엇을 어디에 넣나

| 넣을 것 | 위치 |
| --- | --- |
| GPU 서버 접속 정보 (주소, 계정, 키) | `config/ssh_config` 에 `Host` 블록 하나 |
| 서버별 경로와 설정 | `config/servers/<서버>.conf` (`example.conf.sample` 을 복사) |
| SSH 키 | 기존 `~/.ssh/id_ed25519` 를 등록해서 사용. `.pem` 을 받았다면 `config/keys/` (chmod 600) |
| Discord 웹훅 URL | `config/secrets/webhook` (한 줄) |
| 공통 코드 | `repo/` (`config/hub.conf` 의 `REPO_DIR` 로 기존 저장소 지정 가능) |
| 서버 전용 환경 | GPU 서버의 `repo/.server/` (그 서버의 Claude 가 만듦, main 에는 없음) |
| 감시 기준 기본값 | `gpu/monitor.defaults` |

모두 프로젝트 폴더 기준입니다. `~/.ssh/config`, crontab, 공용 `~/.claude` 는 건드리지 않습니다. tmux 는 프로젝트 전용 소켓(`-L hub-<프로젝트>`)을 씁니다. 그래서 공용 서버의 다른 사용자에게 영향이 없습니다.

### .pem 이 필요한가

- **보통은 필요 없습니다.** 다만 비밀번호 없이 키로 접속할 수 있어야 합니다.
- **비밀번호로 쓰던 서버:** 공개키를 한 번 등록합니다.
  ```bash
  ssh-copy-id -i ~/.ssh/id_ed25519.pub 계정@서버주소
  ```
- **관리자나 클라우드에서 `.pem` 을 받은 경우:** `config/keys/` 에 두고 `IdentityFile` 로 지정합니다.
- **게이트웨이를 거쳐야 하는 서버:** `ProxyJump` 를 씁니다 (`config/ssh_config` 예시 참고).

## 3. 새 프로젝트 만들기 (main 서버, 프로젝트마다 한 번)

```bash
~/gpu_hub/new_project.sh prjA                 # → ~/projects/prjA
#   --repo <기존 git 저장소>   이미 쓰는 실험 코드를 복제해서 시작
#   --from <다른 프로젝트 폴더>  서버 접속 정보(ssh, 서버 conf, 키, 웹훅)만 복사. GPU 허가·기록은 복사 안 함
#   --dir <위치>               다른 곳에 만들기
cd ~/projects/prjA
# 코드를 repo/ 에 넣고 커밋 (main 브랜치). --repo 로 만들었으면 생략
echo 'https://discord.com/api/webhooks/...' > config/secrets/webhook   # 선택
```

프로젝트를 끝내면 그 폴더와 GPU 서버의 `REMOTE_BASE/<프로젝트>`, `RUNS_ROOT/<프로젝트>` 만 정리하면 됩니다. 다른 프로젝트에는 영향이 없습니다.

## 4. GPU 서버 추가 (프로젝트 폴더에서)

같은 서버를 다른 프로젝트에서 이미 쓰고 있어도, 이 프로젝트에 따로 등록합니다 (`new_project.sh --from` 이면 접속 정보는 복사됨). 서버 쪽 폴더는 프로젝트 이름으로 나뉩니다.

1. `config/ssh_config` 에 Host 블록을 추가하고 접속을 확인합니다.
   ```bash
   ssh -F config/ssh_config gpu1 hostname
   ```
2. 서버 설정 파일을 만들고 `REMOTE_BASE`, `RUNS_ROOT`, `CLAUDE_CMD` 를 채웁니다.
   ```bash
   cp config/servers/example.conf.sample config/servers/gpu1.conf
   ```
3. 등록을 실행합니다. 디렉터리, 스크립트, 저장소, 감시를 준비하고 점검까지 합니다.
   ```bash
   bash ops/setup.sh gpu1
   ```
4. **그 서버에 로그인해서 Claude 로 세팅합니다. 사용자가 할 일은 이것뿐입니다.**
   ```bash
   ssh gpu1
   cd <REMOTE_BASE>/<프로젝트>   # 예: ~/hub/prjA  (setup.sh 끝에 정확한 경로가 나옴)
   claude                    # 또는 그 서버의 alias. 처음이면 로그인과 폴더 신뢰 승인
   > SETUP.md 대로 세팅해줘
   ```
   그 서버의 Claude 가 `SETUP.md` 를 따라 다음을 합니다.
   - 환경을 확인합니다 (conda, torch, CUDA, 데이터 경로). 모르는 것은 묻습니다.
   - `.server/env.sh`, `smoke.sh` 를 만들고 확인 실행이 통과할 때까지 맞춥니다.
   - `[local]` 로 커밋합니다.

   설치가 필요하면 명령을 보여주고 승인을 받습니다.
5. main 에서 확인합니다.
   ```bash
   bash ops/status.sh gpu1
   ```

로그인과 폴더 신뢰가 이미 된 서버라면 4번을 main 에서 `ops/ask.sh gpu1 --setup` 으로 맡길 수도 있습니다.

## 5. 평소 사용

프로젝트마다 main Claude 하나를 그 프로젝트 폴더에서 tmux 안에 띄워 둡니다. 터미널을 닫아도 세션이 유지됩니다.

```bash
tmux -L hub new -s prjA -c ~/projects/prjA     # 다시 붙기: tmux -L hub attach -t prjA
claude
```

- 한 프로젝트에는 main 세션을 하나만 둡니다 (둘이면 같은 저장소와 실험을 동시에 다룸).
- 세션을 새로 띄우면 "NOTES.md 읽고 이어서 해줘"라고 하면 됩니다. 이전 세션이 걸어 둔 대기(`wait_run`)는 사라지므로 새 세션이 `ops/status.sh` 로 확인하고 다시 겁니다. 실험과 GPU 서버의 감시는 그대로 돕니다.

### GPU 사용 허가와 배치

어느 서버의 몇 번 GPU 를 써도 되는지는 main Claude 에게 말로 알려 주세요. 예: "gpu1은 2,3번, gpu2는 0~3번 이번 주까지".

- **기록:** main Claude 가 `NOTES.md` 의 "GPU 사용 허가" 표에 기록하고, **그 표에 있는 GPU 만** 씁니다. 다른 GPU 는 비어 보여도 쓰지 않습니다. 확인 실행과 디버그 실행도 자동으로 GPU 를 고르지 않습니다.
- **배치:** 실험 여러 개를 주면 main Claude 가 판단해서 서버와 GPU 에 나눕니다. 허가 표, 지금 사용량, 실험별 GPU 수와 메모리, GPU 종류를 보고, 배치표를 보여준 뒤 실행합니다.
- **대기:** 자리가 모자라면 `NOTES.md` 의 "대기 중인 실험"에 넣어 두었다가, 실험이 끝날 때마다 다음 것을 실행합니다.
- **GPU 서버 Claude 에게 맡길 때:** 쓸 수 있는 GPU 를 지시문에 넣어 보냅니다 (`ops/ask.sh --gpus`).

### 다른 서버로 옮기기

서버를 반납해야 하거나 장애·자리 부족으로 다른 서버에서 이어 가야 하면 "exp-a를 gpu2로 옮겨서 이어서 돌려줘"라고 하면 됩니다.

1. **옮기기:** `ops/migrate.sh gpu1 exp-a gpu2 [--only 'checkpoints/last.pt']`
   - 중간 결과(체크포인트, 지표, 로그)를 main 을 거쳐 gpu2 의 `RUNS_ROOT/_imports/gpu1__exp-a/` 로 복사합니다.
   - gpu1 의 원본은 그대로 남습니다.
   - main 을 거칠 때 `TRANSFER_DIR` 에 임시로 두었다가 지웁니다. 공용 디스크라 여유 50GB 는 항상 남기고, 부족하면 거부합니다.
2. **조정 (필요하면):** GPU 종류나 개수가 다르면 gpu2 의 Claude 가 배치 크기 등을 맞추고 재개되는지 확인합니다.
3. **이어서 실행:** `ops/run.sh gpu2 exp-a-m1 --gpus .. --from gpu1:exp-a -- <재개 명령>`
   - 실험 코드에 `RESUME_DIR` 이 전달됩니다.
   - 실험 기록(`meta.json`)에 출처가 남습니다.

조건이 두 가지 있습니다.
- **재개 기능:** 학습 코드가 체크포인트에서 재개할 수 있어야 합니다 (`RESUME_DIR` 에서 읽기).
- **원래 서버 접속:** 원래 서버에 접속할 수 있어야 합니다. 서버가 아예 죽으면 옮길 수 없습니다.

대화 예:
- "gpu1은 2,3번, gpu2는 0,1번 써도 돼" (허가 등록)
- "이 실험 5개 알아서 나눠서 돌려줘" (main Claude 가 배치)
- "gpu1 2,3번으로 exp-a 돌려줘. 명령은 torchrun --nproc_per_node 2 train.py --cfg a.yaml"
- "exp-a 1시간마다 정기 점검 켜줘" / "지금 한 번 봐줘"
- "gpu2에서 OOM 났던 거 원인 찾아서 고쳐줘" → 그 서버 Claude 에게 맡기고 보고를 받음
- "gpu1에서 올라온 upstream 수정 검토해서 main에 넣어줘"
- "exp-a 결과 가져와서 exp-b랑 비교해줘"
- "지금 전체 상황 알려줘"

### 학습 코드 연동 (권장)

감시가 NaN, loss 급등, 속도 저하, 멈춤을 잡으려면 학습 코드가 지표를 남겨야 합니다. `gpu/templates/hub_metrics.py` 를 공통 코드에 넣고 다음처럼 씁니다.

```python
from hub_metrics import HubLogger
hub = HubLogger()                                    # RUN_DIR 이 없으면 아무것도 안 함
hub.log(step, loss=loss.item(), grad_norm=gn, lr=lr) # step 마다 → $RUN_DIR/metrics.jsonl
hub.final(val_acc=acc)                               # 끝날 때 → $RUN_DIR/metrics.json
```

출력(체크포인트 등)은 `$RUN_DIR` 아래에 쓰게 합니다. 서버마다 다른 경로(데이터, 캐시)는 코드에 넣지 않고 환경 변수로 받습니다. 실제 값은 각 서버의 `.server/env.sh` 에 둡니다.

## 6. 명령 (main 서버 `ops/`)

| 명령 | 하는 일 |
| --- | --- |
| `init_repo.sh` | main 저장소 생성·확인 |
| `setup.sh <서버>` | 서버 등록·갱신 (`gpu/` 를 고친 뒤에도 실행) |
| `run.sh <서버> <이름> --gpus <허가 GPU> [--review 분] [--mon K=V] [--from 서버:실행] -- <명령>` | 동기화 후 정식 실행 (`--from`: 옮겨 온 결과로 이어서) |
| `migrate.sh <원래 서버> <실행> <새 서버> [--only 패턴] [--dry-run]` | 중간 결과를 다른 서버로 옮김 (main 경유) |
| `wait_run.sh <서버> <이름> [--since N]` | 끝나거나 이상이 생길 때까지 대기 후 요약 (백그라운드) |
| `status.sh [서버]` | 감시 상태, GPU, 실행 목록, 서버 브랜치 차이, upstream 후보 |
| `peek.sh <서버> <이름>` | 실행 하나의 지금 상태, 이벤트, 지표, 로그 |
| `monitor.sh <서버> <이름> [review=60\|off\|now] [K=V]` | 실행 중 감시 설정 변경, 즉시 점검 |
| `kill_run.sh <서버> <이름>` | 그 실행의 프로세스만 확인 후 종료 |
| `ask.sh <서버> [--setup] [--gpus 허가 GPU] [--last] [--model ..] "지시"` | GPU 서버 Claude 에게 맡기고 보고 받기 |
| `sync.sh <서버>` | 동기화만 (main 전송, rebase, 확인 실행) |
| `upstream.sh <서버> [--diff]` | main 에 반영할 `[upstream]` 커밋 보기 |
| `collect.sh <서버> <이름>` | 작은 결과 파일을 `results/` 로 가져오기 |
| `notify.sh "메시지"` | Discord 알림 |

## 7. 감시

| 층 | 어디서 | 주기 | 잡는 것 | 비용 |
| --- | --- | --- | --- | --- |
| 규칙 검사 | GPU 서버 `watch.py` | 1분 | 비정상 종료(DEAD), 멈춤(STALLED), NaN, loss·grad 급등, 속도 저하, 로그 경고(OOM, NCCL 등), 끝났는데 지표 없음 | 없음 |
| 정기 점검 | GPU 서버 Claude (`REVIEW_MODEL`, 읽기 전용) | 켠 실행만, 정한 간격 | 정체, 과적합 조짐 등 판단이 필요한 것. 정상이면 기록만 함 | 시험에서 haiku 로 1회 약 $0.006 |
| 원인 분석 | GPU 서버 Claude (`ask.sh`) | main Claude 가 부를 때 | 원인과 수정 | 시험에서 haiku 로 1회 약 $0.02 |

- **전달 경로:** 이상 판정은 GPU 서버의 `events.log` 에 기록되고 Discord 로 즉시 알려집니다. main 의 `wait_run` 이 1분 안에 보고 main Claude 를 깨웁니다.
- **연결이 끊기면:** 실행, 감시, Discord 알림은 GPU 서버에서 계속됩니다.
- **main Claude 가 깨어나는 조건:** main 세션이 열려 있고 그 실행에 `wait_run` 이 걸려 있어야 합니다.
- **기준 바꾸기:** `gpu/monitor.defaults` 가 기본값입니다. 실행별로는 `--mon` 이나 `monitor.sh` 로 바꿉니다.

## 8. 코드 흐름 정리

| 상황 | 처리 |
| --- | --- |
| main 이 바뀜 | 다음 실행 때 자동으로 rebase 하고 확인 실행. 문제없으면 Claude 개입 없음 |
| 같은 줄을 서로 다르게 고침 | 충돌. rebase 를 취소해 원래 상태로 두고 멈춤. 그 서버 Claude 에게 해결을 맡김. 같은 충돌은 git rerere 가 기억해서 다음부터 자동 |
| 새 main 에서 확인 실행 실패 | 멈춤. 공통 버그면 main 에서, 서버 문제면 그 서버 Claude 가 수정 |
| `[upstream]` 커밋을 main 에 cherry-pick | 다음 rebase 때 서버 브랜치에서 자동으로 빠짐 |
| 서버 차이 확인 | `ops/status.sh`, `ops/upstream.sh`, 또는 `git -C repo diff main...gpu1/srv/gpu1` |

## 9. 시험한 것과 하지 않은 것

**시험함:** 이 서버를 가짜 GPU 서버(`localhost`)로 등록해 확인했습니다.
- 등록(`setup`)
- 정상 종료
- 실패: 크래시와 Traceback
- 이상 감지: loss 급등, NaN 과 로그 경고, 멈춤과 회복, 비정상 종료(DEAD)
- 종료와 설정: `kill_run`, 감시 설정 변경
- 조회: `status`, `peek`, `collect`
- git 흐름: 충돌 없는 rebase, `[upstream]` cherry-pick 후 자동 제거, 충돌 감지와 원상복구, 충돌 해결 후 재동기화, 확인 실행 실패로 실행 차단, 커밋 안 된 변경으로 동기화 차단
- GPU: GPU 를 지정하지 않은 실행과 디버그는 거부됨
- 서버 이전: 가짜 서버 2개 사이에서 중단, 체크포인트만 이전, 다른 서버에서 `--from` 으로 재개 (step 71부터 이어감)
- Claude 호출: 실제 `ask.sh` 1회, 수동 정기 점검 1회, `watch.py` 가 자동으로 건 정기 점검 1회, 그 이벤트로 `wait_run` 이 끝나는 것

**시험하지 않음:**
- 실제 원격 GPU 서버와 실제 GPU 학습
- Discord 전송 (웹훅 없음)
- 그 서버에서 사용자가 직접 하는 대화형 세팅
- 여러 서버 동시 운용
