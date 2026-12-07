#!/usr/bin/env python3
"""GPU 서버 상주 감시 (Claude 를 쓰지 않음). ops/setup.sh 가 tmux -L <소켓> 의 hub-watch-<서버> 세션에서 띄웁니다.

1분마다 RUNS_ROOT 아래 실행들을 검사합니다.
  RUNNING: DEAD(프로세스 없음), STALLED(활동 멈춤), NAN, LOSS_SPIKE, GRAD_SPIKE, SLOW, LOG_WARN
  DONE:    NO_METRICS, BAD_METRICS
이상은 RUN_DIR/events.log 에 한 줄씩 추가하고(main 의 wait_run.sh 가 이것을 보고 main Claude 를 깨움),
Discord 로 알립니다. 현재 판정은 RUN_DIR/.watch 에 씁니다.
정기 점검(REVIEW_EVERY_MIN > 0)이 켜진 실행은 때가 되면 bin/review.sh 를 실행합니다.
기준값은 monitor.defaults, 실행별 값은 RUN_DIR/monitor.conf.
"""
import fcntl
import json
import math
import os
import re
import shlex
import subprocess
import sys
import time

HUB = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STATE_DIR = os.path.join(HUB, "state")
STATE_FILE = os.path.join(STATE_DIR, "watch_state.json")

PRIORITY = ["DEAD", "NAN", "STALLED", "LOSS_SPIKE", "GRAD_SPIKE", "LOG_WARN", "SLOW",
            "NO_METRICS", "BAD_METRICS"]
TRANSIENT = {"LOSS_SPIKE", "GRAD_SPIKE", "LOG_WARN"}   # 새 데이터에서만 잡히는 경고 (쿨다운 적용)
EMOJI = {"DEAD": "💀", "STALLED": "⏸️", "NAN": "🧨", "LOSS_SPIKE": "📈", "GRAD_SPIKE": "📈",
         "SLOW": "🐢", "LOG_WARN": "⚠️", "NO_METRICS": "⚠️", "BAD_METRICS": "🧨", "RECOVERED": "▶️"}


def read_kv(path):
    """KEY=VALUE 파일을 읽습니다 (셸 따옴표 규칙, # 주석)."""
    out = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                k, v = line.split("=", 1)
                try:
                    parts = shlex.split(v, comments=True)
                    v = parts[0] if parts else ""
                except ValueError:
                    pass
                out[k.strip()] = v
    except FileNotFoundError:
        pass
    return out


ENV = read_kv(os.path.join(HUB, "hub.env"))
SERVER = ENV.get("SERVER", "?")
PROJECT = ENV.get("PROJECT", "?")
RUNS_ROOT = ENV.get("RUNS_ROOT", "")
INTERVAL = int(ENV.get("WATCH_INTERVAL", "60") or 60)
DEFAULTS = read_kv(os.path.join(HUB, "monitor.defaults"))


def fnum(cfg, key, default):
    try:
        return float(cfg.get(key, default))
    except (TypeError, ValueError):
        return float(default)


def notify(msg):
    try:
        subprocess.run(["bash", os.path.join(HUB, "bin", "notify.sh"),
                        os.path.join(HUB, "secrets", "webhook"), f"[{PROJECT}] {msg}"],
                       timeout=20, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception:
        pass


def read_first_word(path):
    try:
        with open(path) as f:
            return (f.readline().split() or [""])[0]
    except OSError:
        return ""


def read_int(path):
    try:
        with open(path) as f:
            return int(f.read().strip())
    except (OSError, ValueError):
        return None


def pgid_alive(pg):
    try:
        os.killpg(pg, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def pid_alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rsplit(")", 1)[1].split()[0] != "Z"   # 좀비는 죽은 것으로 봄
    except OSError:
        return False


def mtime(path):
    try:
        return os.stat(path).st_mtime
    except OSError:
        return 0


def tail_rows(path, max_bytes=2_000_000):
    """metrics.jsonl 의 끝부분을 읽어 dict 목록으로 돌려줍니다."""
    try:
        size = os.path.getsize(path)
        with open(path, "rb") as f:
            if size > max_bytes:
                f.seek(size - max_bytes)
                f.readline()
            data = f.read().decode("utf-8", "replace")
    except OSError:
        return []
    rows = []
    for i, line in enumerate(data.splitlines()):
        line = line.strip()
        if not line:
            continue
        try:
            r = json.loads(line)
        except ValueError:
            continue
        if isinstance(r, dict):
            r.setdefault("step", i)
            rows.append(r)
    return rows


def is_bad(x):
    return isinstance(x, float) and (math.isnan(x) or math.isinf(x))


def finite(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool) and not is_bad(float(x))


def median(xs):
    s = sorted(xs)
    n = len(s)
    if n == 0:
        return None
    return s[n // 2] if n % 2 else (s[n // 2 - 1] + s[n // 2]) / 2


def read_new(path, offset, cap=1_000_000):
    try:
        size = os.path.getsize(path)
    except OSError:
        return "", offset
    if size < offset:
        offset = 0
    if size - offset > cap:
        offset = size - cap
    if size == offset:
        return "", offset
    with open(path, "rb") as f:
        f.seek(offset)
        data = f.read(size - offset)
    return data.decode("utf-8", "replace"), size


def spike_check(rows, new_rows, key, cfg, x_key, abs_key=None):
    """new_rows 중 key 값이 직전 WINDOW 개의 중앙값보다 X 배 이상 큰 첫 행을 찾습니다."""
    win = int(fnum(cfg, "WINDOW", 50))
    minp = int(fnum(cfg, "MIN_POINTS", 20))
    warm = fnum(cfg, "WARMUP_STEPS", 100)
    x = fnum(cfg, x_key, 3)
    amax = fnum(cfg, abs_key, 0) if abs_key else 0
    idx = {id(r): i for i, r in enumerate(rows)}
    for r in new_rows:
        v = r.get(key)
        if not finite(v):
            continue
        if amax > 0 and v > amax:
            return f"{key}={v:.4g} > 상한 {amax:g} (step {r.get('step')})"
        if not finite(r.get("step")) or r["step"] < warm:
            continue
        i = idx[id(r)]
        base = [p[key] for p in rows[max(0, i - win):i] if finite(p.get(key))]
        if len(base) < minp:
            continue
        m = median(base)
        if m and m > 0 and v > x * m:
            return f"{key}={v:.4g}, 직전 중앙값 {m:.4g}의 {v / m:.1f}배 (step {r.get('step')})"
    return None


def slow_check(rows, cfg):
    pts = [(r["step"], r["time"]) for r in rows if finite(r.get("step")) and finite(r.get("time"))]
    per = []
    for (s0, t0), (s1, t1) in zip(pts, pts[1:]):
        if s1 > s0 and t1 >= t0:
            per.append((t1 - t0) / (s1 - s0))
    if not per:
        per = [r["sec_per_step"] for r in rows if finite(r.get("sec_per_step"))]
    if len(per) < 30:
        return None
    recent, base = median(per[-10:]), median(per[:-10])
    x = fnum(cfg, "SLOW_X", 2.5)
    if base and base > 0 and recent > x * base:
        return f"step 당 {recent:.3g}s, 평소 {base:.3g}s의 {recent / base:.1f}배"
    return None


class Watcher:
    def __init__(self):
        self.state = {}
        try:
            with open(STATE_FILE) as f:
                self.state = json.load(f)
        except (OSError, ValueError):
            self.state = {}
        self.review = None          # (Popen, run_name, previous_last)

    def save(self):
        tmp = STATE_FILE + ".tmp"
        with open(tmp, "w") as f:
            json.dump(self.state, f)
        os.replace(tmp, STATE_FILE)

    def emit(self, d, name, typ, detail, now):
        line = f"{int(now)}\t{typ}\t{detail}\n"
        with open(os.path.join(d, "events.log"), "a") as f:
            f.write(line)
        notify(f"{EMOJI.get(typ, '⚠️')} [{SERVER}] {name} {typ}: {detail}")

    def check_running(self, d, st, cfg, now):
        issues = {}
        pg = read_int(os.path.join(d, "pid"))
        wp = read_int(os.path.join(d, "wrapper_pid"))
        if not (pg and pgid_alive(pg)):
            if not (wp and pid_alive(wp)):
                issues["DEAD"] = "RUNNING 인데 프로세스 없음 (서버 재부팅 또는 래퍼 강제 종료)"
            return issues
        mpath = os.path.join(d, "metrics.jsonl")
        act = max(mtime(os.path.join(d, f)) for f in ("metrics.jsonl", "heartbeat", "stdout.log", "stderr.log"))
        if not act:
            act = read_int(os.path.join(d, "start_time")) or now
        stale = fnum(cfg, "STALE_MIN", 15)
        if now - act > stale * 60:
            issues["STALLED"] = f"마지막 활동 {int((now - act) // 60)}분 전 (기준 {stale:g}분)"

        rows = tail_rows(mpath) if os.path.exists(mpath) else []
        if rows:
            last = rows[-1]
            for k in cfg.get("NAN_KEYS", "loss grad_norm").split():
                if is_bad(last.get(k)):
                    issues["NAN"] = f"{k}={last.get(k)} (step {last.get('step')})"
                    break
            last_step = st.get("last_step")
            new_rows = rows if last_step is None else [r for r in rows if finite(r.get("step")) and r["step"] > last_step]
            if finite(last.get("step")):
                st["last_step"] = last["step"]
            if new_rows:
                msg = spike_check(rows, new_rows, cfg.get("LOSS_KEY", "loss"), cfg, "LOSS_SPIKE_X")
                if msg:
                    issues["LOSS_SPIKE"] = msg
                msg = spike_check(rows, new_rows, cfg.get("GRAD_KEY", "grad_norm"), cfg, "GRAD_SPIKE_X", "GRAD_MAX")
                if msg:
                    issues["GRAD_SPIKE"] = msg
            msg = slow_check(rows, cfg)
            if msg:
                issues["SLOW"] = msg

        pat = cfg.get("LOG_PATTERNS", "")
        if pat:
            try:
                rx = re.compile(pat, re.IGNORECASE)
            except re.error:
                rx = None
            offs = st.setdefault("off", {})
            for fn in ("stderr.log", "stdout.log"):
                p = os.path.join(d, fn)
                if fn not in offs:
                    offs[fn] = 0 if os.path.exists(p) and os.path.getsize(p) < 1_000_000 else (os.path.getsize(p) if os.path.exists(p) else 0)
                text, offs[fn] = read_new(p, offs[fn])
                if rx and text and "LOG_WARN" not in issues:
                    for line in text.replace("\r", "\n").splitlines():
                        if rx.search(line):
                            issues["LOG_WARN"] = f"{fn}: {line.strip()[:200]}"
                            break
        return issues

    def check_done(self, d, cfg):
        issues = {}
        if cfg.get("REQUIRE_METRICS", "1") != "1":
            return issues
        mj = os.path.join(d, "metrics.json")
        if os.path.exists(mj) and os.path.getsize(mj) > 0:
            try:
                with open(mj) as f:
                    txt = f.read()
                if re.search(r"(^|[^A-Za-z])(NaN|-?Infinity|nan|-?inf)([^A-Za-z]|$)", txt):
                    issues["BAD_METRICS"] = "metrics.json 에 NaN/Inf"
            except OSError:
                pass
        elif not os.path.exists(os.path.join(d, "metrics.jsonl")):
            issues["NO_METRICS"] = "metrics.json / metrics.jsonl 없음"
        return issues

    def maybe_review(self, d, name, st, cfg, status, now):
        if self.review is not None:
            proc, rname, prev = self.review
            rc = proc.poll()
            if rc is None:
                return
            if rc == 75:                       # 다른 Claude 가 실행 중이라 미룸
                self.state.get(rname, {}).setdefault("review", {})["last"] = prev
            self.review = None
        every = fnum(cfg, "REVIEW_EVERY_MIN", 0)
        if status != "RUNNING" or every <= 0:
            return
        rv = st.setdefault("review", {})
        start = read_int(os.path.join(d, "start_time")) or now
        last = rv.get("last", start)
        if now - last < every * 60:
            return
        size = sum(os.path.getsize(os.path.join(d, f)) for f in ("metrics.jsonl", "stdout.log", "stderr.log")
                   if os.path.exists(os.path.join(d, f)))
        if size == rv.get("size"):             # 지난 점검 뒤 진행이 없으면 건너뜀 (멈춤은 STALLED 가 잡음)
            rv["last"] = now
            return
        rv["size"] = size
        rv["last"] = now
        logf = open(os.path.join(STATE_DIR, "review_last.out"), "w")
        proc = subprocess.Popen(["bash", os.path.join(HUB, "bin", "review.sh"), d],
                                stdout=logf, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                start_new_session=True)
        self.review = (proc, name, last)

    def tick(self):
        now = time.time()
        seen = set()
        try:
            names = sorted(os.listdir(RUNS_ROOT))
        except OSError:
            names = []
        for name in names:
            d = os.path.join(RUNS_ROOT, name)
            if name.startswith("_") or not os.path.isdir(d) or not os.path.exists(os.path.join(d, "status")):
                continue
            seen.add(name)
            st = self.state.setdefault(name, {})
            if st.get("final"):
                continue
            try:
                status = read_first_word(os.path.join(d, "status"))
                cfg = dict(DEFAULTS)
                cfg.update(read_kv(os.path.join(d, "monitor.conf")))
                if status == "RUNNING":
                    issues = self.check_running(d, st, cfg, now)
                elif status == "DONE":
                    issues = self.check_done(d, cfg)
                    st["final"] = True
                else:
                    issues = {}
                    st["final"] = True
                prev = set(st.get("prev", []))
                emits = st.setdefault("emit", {})
                cool = fnum(cfg, "COOLDOWN_MIN", 30) * 60
                for typ, detail in issues.items():
                    new = typ not in prev
                    if typ in TRANSIENT:
                        new = now - emits.get(typ, 0) >= cool
                    if new:
                        self.emit(d, name, typ, detail, now)
                        emits[typ] = now
                if "STALLED" in prev and "STALLED" not in issues and status == "RUNNING":
                    self.emit(d, name, "RECOVERED", "다시 진행 중", now)
                st["prev"] = [t for t in issues if t not in TRANSIENT]
                verdict = next((t for t in PRIORITY if t in issues), "OK")
                wpath = os.path.join(d, ".watch")
                # FAILED 등으로 끝난 실행은 마지막 판정(예: NAN 뒤 종료)을 그대로 남겨 둠
                if status in ("RUNNING", "DONE") and read_first_word(wpath) != verdict:
                    with open(wpath + ".tmp", "w") as f:
                        f.write(f"{verdict} {int(now)} {issues.get(verdict, '')}\n")
                    os.replace(wpath + ".tmp", wpath)
                self.maybe_review(d, name, st, cfg, status, now)
            except Exception as e:                # 실행 하나의 오류가 감시 전체를 멈추지 않게
                print(f"[watch] {name}: {e!r}", file=sys.stderr)
        for name in list(self.state):
            if name not in seen:
                del self.state[name]
        self.save()
        with open(os.path.join(STATE_DIR, "watch_heartbeat"), "w") as f:
            f.write(f"{int(now)}\n")


def main():
    os.makedirs(STATE_DIR, exist_ok=True)
    lock = open(os.path.join(STATE_DIR, "watch.lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("watch.py 가 이미 실행 중입니다")
        return
    if not RUNS_ROOT:
        print("hub.env 에 RUNS_ROOT 가 없습니다")
        return
    w = Watcher()
    once = "--once" in sys.argv
    while True:
        w.tick()
        if once:
            break
        time.sleep(INTERVAL)


if __name__ == "__main__":
    main()
