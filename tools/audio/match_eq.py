"""An ffmpeg firequalizer that gives the first 16 bit mono wav the tone of the second, printed."""
import array, cmath, math, sys


def bands(path):
    raw = open(path, "rb").read()
    x = array.array("h", raw[44:44 + (len(raw) - 44) // 2 * 2])
    n, level = 4096, [0.0] * 2049
    for at in range(0, len(x) - n, n):
        a = [complex(x[at + i] * (0.5 - 0.5 * math.cos(2 * math.pi * i / n))) for i in range(n)]
        for k, v in enumerate(fft(a)[:2049]):
            level[k] += abs(v) ** 2
    out = {}
    f = 60.0
    while f < 14000:
        lo, hi = int(f / 1.25 * n / 48000), int(f * 1.25 * n / 48000) + 1
        out[f] = 10 * math.log10(sum(level[lo:hi]) / (hi - lo) + 1)
        f *= 1.5
    mean = sum(out.values()) / len(out)
    return {f: v - mean for f, v in out.items()}


def fft(a):
    n = len(a)
    if n == 1:
        return a
    e, o = fft(a[::2]), fft(a[1::2])
    t = [cmath.exp(-2j * math.pi * k / n) * o[k] for k in range(n // 2)]
    return [e[k] + t[k] for k in range(n // 2)] + [e[k] - t[k] for k in range(n // 2)]


a, b = bands(sys.argv[1]), bands(sys.argv[2])
print("firequalizer=gain_entry='" + ";".join("entry(%d,%.1f)" % (f, max(-9.0, min(9.0, (b[f] - a[f]) * 0.8))) for f in a) + "'")
