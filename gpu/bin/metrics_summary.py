#!/usr/bin/env python3
"""metrics.jsonl 요약 (읽기 전용). 정기 점검과 peek 에서 씁니다.
사용법: metrics_summary.py <metrics.jsonl> [표본 줄 수, 기본 20]
출력: 기록 수, 키별 처음/마지막/최소/최대/최근 평균, 고르게 뽑은 표본 행, 마지막 5행
"""
import json
import math
import sys


def ok(x):
    return isinstance(x, (int, float)) and not isinstance(x, bool) and math.isfinite(x)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return
    path = sys.argv[1]
    nsample = int(sys.argv[2]) if len(sys.argv) > 2 else 20
    rows, n, stride = [], 0, 1
    first = None
    tail = []
    stats = {}
    try:
        f = open(path, encoding="utf-8", errors="replace")
    except OSError:
        print(f"(없음: {path})")
        return
    with f:
        for line in f:
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if not isinstance(r, dict):
                continue
            n += 1
            if first is None:
                first = r
            tail.append(r)
            if len(tail) > 50:
                tail.pop(0)
            if (n - 1) % stride == 0:
                rows.append(r)
                if len(rows) > 2 * nsample:
                    rows = rows[::2]
                    stride *= 2
            for k, v in r.items():
                if k in ("step", "time"):
                    continue
                s = stats.setdefault(k, {"first": v, "min": None, "max": None, "bad": 0})
                s["last"] = v
                if ok(v):
                    s["min"] = v if s["min"] is None else min(s["min"], v)
                    s["max"] = v if s["max"] is None else max(s["max"], v)
                elif isinstance(v, float):
                    s["bad"] += 1
    if n == 0:
        print("(기록 없음)")
        return
    print(f"기록 {n}줄, step {first.get('step')} → {tail[-1].get('step')}")
    for k, s in stats.items():
        recent = [r[k] for r in tail[-20:] if ok(r.get(k))]
        avg = sum(recent) / len(recent) if recent else None
        fmt = lambda x: f"{x:.4g}" if ok(x) else str(x)
        print(f"  {k}: 처음 {fmt(s['first'])}, 마지막 {fmt(s.get('last'))}, 최소 {fmt(s['min'])}, 최대 {fmt(s['max'])}"
              + (f", 최근20 평균 {avg:.4g}" if avg is not None else "") + (f", NaN/Inf {s['bad']}회" if s["bad"] else ""))
    step = max(1, len(rows) // nsample)
    print("표본:")
    for r in rows[::step][:nsample]:
        print("  " + json.dumps(r, ensure_ascii=False)[:300])
    print("마지막 5행:")
    for r in tail[-5:]:
        print("  " + json.dumps(r, ensure_ascii=False)[:300])


if __name__ == "__main__":
    main()
