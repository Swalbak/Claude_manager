"""감시 연동용 작은 로거 (표준 라이브러리만 사용). 공통 코드(main)에 복사해서 씁니다.

RUN_DIR 환경 변수가 없으면(로컬 실행 등) 아무것도 하지 않습니다.

    from hub_metrics import HubLogger
    hub = HubLogger()
    for step in ...:
        ...
        hub.log(step, loss=loss.item(), grad_norm=gn, lr=sched.get_last_lr()[0])
    hub.final(val_acc=acc, val_loss=vl)

- metrics.jsonl: step 마다 한 줄 (감시가 NaN·급등·속도 저하를 판정)
- heartbeat:     log 할 때마다 갱신 (멈춤 판정)
- metrics.json:  최종 지표 (끝났을 때 결과 확인)
"""
import json
import math
import os
import time


class HubLogger:
    def __init__(self, every=1):
        self.dir = os.environ.get("RUN_DIR")
        self.every = max(1, int(every))
        self._f = None
        if self.dir:
            os.makedirs(self.dir, exist_ok=True)
            self._f = open(os.path.join(self.dir, "metrics.jsonl"), "a", buffering=1)

    @staticmethod
    def _num(v):
        try:
            v = float(v)
        except (TypeError, ValueError):
            return v
        return v

    def log(self, step, **kv):
        if not self._f or step % self.every:
            return
        row = {"step": int(step), "time": round(time.time(), 3)}
        row.update({k: self._num(v) for k, v in kv.items()})
        self._f.write(json.dumps(row) + "\n")       # NaN 은 NaN 으로 기록됨 (감시가 읽음)
        with open(os.path.join(self.dir, "heartbeat"), "w") as h:
            h.write(f"{step} {time.time():.0f}\n")

    def final(self, **kv):
        if not self.dir:
            return
        out = {k: self._num(v) for k, v in kv.items()}
        tmp = os.path.join(self.dir, "metrics.json.tmp")
        with open(tmp, "w") as f:
            json.dump(out, f, indent=1)
        os.replace(tmp, os.path.join(self.dir, "metrics.json"))
