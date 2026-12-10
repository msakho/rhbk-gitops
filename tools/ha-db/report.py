"""Outages seen by a probe. Usage: report.py <label> <file>; lines "<epoch> <detail> OK|KO"."""
import sys
from datetime import datetime, timezone

label, path = sys.argv[1:3]
hms = lambda t: datetime.fromtimestamp(t, timezone.utc).strftime("%H:%M:%S")
last_ok = first_ko = None
total = ok = 0
for line in open(path):
    f = line.split()
    if len(f) != 3:
        continue
    t, good = float(f[0]), f[2] == "OK"
    total += 1
    if good:
        ok += 1
        if first_ko:
            since = t - (last_ok if last_ok is not None else first_ko)
            print(f"{label}: outage of {since:.0f} s ({hms(first_ko)} -> {hms(t)} UTC)")
        first_ko, last_ok = None, t
    elif first_ko is None:
        first_ko = t
if first_ko:
    print(f"{label}: STILL FAILING since {hms(first_ko)} UTC")
print(f"{label}: {ok}/{total} probes OK")
