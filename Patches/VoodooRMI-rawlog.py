#!/usr/bin/env python3
# Decodes the "L450 RawLog" ioreg property of the patched VoodooRMI (F11 node).
# usage on the laptop:  ioreg -a -rc F11 -d1 > f11.plist ; python3 -I rawlog.py f11.plist [summary|dump [t0 t1]]
# Frame: u32 time_ms, u8 slots, u8 active, then 5 x (u8 type, u16 x, u16 y, u8 z, u8 wx<<4|wy,
#        u16 outX, u16 outY, u8 active). Sensor units: 20 per mm; raw y grows downward, out y upward.
import plistlib, struct, sys

TYPES = {0: '-', 1: 'F', 2: 'S', 3: 'P', 4: 'U', 5: 'I'}  # none finger stylus palm unclassified inaccurate
MAXX, MAXY = 1940, 1062

def load(path):
    d = plistlib.load(open(path, 'rb'))
    if isinstance(d, list):
        d = d[0]
    raw = d.get('L450 RawLog')
    if raw is None:
        sys.exit('no "L450 RawLog" property')
    size = 6 + 13 * 5
    frames = []
    for off in range(0, len(raw) - size + 1, size):
        ms, slots, active = struct.unpack_from('<IBB', raw, off)
        objs = []
        for i in range(5):
            t, x, y, z, w, ox, oy, a = struct.unpack_from('<BHHBBHHB', raw, off + 6 + 13 * i)
            objs.append(dict(t=t, x=x, y=y, z=z, wx=w >> 4, wy=w & 15, ox=ox, oy=oy, a=a))
        frames.append((ms, slots, active, objs))
    return frames

def fmt(ms, objs, t0):
    parts = []
    for i, o in enumerate(objs):
        if o['t'] == 0 and not o['a']:
            continue
        mm = lambda v: v / 20.0
        parts.append(f"{i}:{TYPES.get(o['t'], o['t'])} raw({mm(o['x']):5.1f},{mm(MAXY - o['y']):5.1f}) z{o['z']:3d} w{o['wx']}/{o['wy']}"
                     f" -> {'A' if o['a'] else '.'}({mm(o['ox']):5.1f},{mm(o['oy']):5.1f})")
    return f"{(ms - t0) / 1000:8.3f}  " + "  ".join(parts)

def main():
    frames = load(sys.argv[1])
    mode = sys.argv[2] if len(sys.argv) > 2 else 'summary'
    t0 = frames[0][0] if frames else 0
    if mode == 'dump':
        a = float(sys.argv[3]) if len(sys.argv) > 3 else -1e9
        b = float(sys.argv[4]) if len(sys.argv) > 4 else 1e9
        for ms, s, act, objs in frames:
            if a <= (ms - t0) / 1000 <= b:
                print(fmt(ms, objs, t0))
        return
    print(f"{len(frames)} frames, {(frames[-1][0] - t0) / 1000:.2f} s")
    # big output steps per slot (active in both frames)
    ev = []
    for k in range(1, len(frames)):
        p, q = frames[k - 1][3], frames[k][3]
        for i in range(5):
            if p[i]['a'] and q[i]['a']:
                d = max(abs(q[i]['ox'] - p[i]['ox']), abs(q[i]['oy'] - p[i]['oy'])) / 20.0
                if d > 3:
                    ev.append((d, k, i))
    ev.sort(reverse=True)
    print(f"output steps > 3 mm: {len(ev)}")
    shown = []
    for d, k, i in ev[:8]:
        if any(abs(k - s) < 6 for s in shown):
            continue
        shown.append(k)
        print(f"--- slot {i} output step {d:.1f} mm")
        for j in range(max(0, k - 4), min(len(frames), k + 3)):
            ms, s, act, objs = frames[j]
            print(("  > " if j == k else "    ") + fmt(ms, objs, t0))

main()
