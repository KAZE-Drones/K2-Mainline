#!/usr/bin/env python3
# Load cell noise/drift as the probe sees it. Usage: lcmeas.py <seconds> <label>
# Subscribes to klippy's load_cell/dump_force and reports, in raw counts:
#   std of 50 ms-detrended signal, overall range, drift slope, and the worst |sample - tare|
#   within 1.5 s and 3 s after a tare (tare = mean of the preceding 0.3 s), i.e. the false-trigger margin.
import json, socket, sys, time
UDS = '/tmp/klippy_uds_mainline'
dur, label = float(sys.argv[1]), sys.argv[2]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(UDS); s.settimeout(5)
s.sendall(json.dumps({'id': 1, 'method': 'load_cell/dump_force',
                      'params': {'load_cell': sys.argv[3] if len(sys.argv) > 3 else 'load_cell_probe',
                                 'response_template': {'k': 'lc'}}}).encode() + b'\x03')
buf = b''; c = []; t0 = time.time()
while time.time() - t0 < dur + 1:
    try:
        chunk = s.recv(65536)
    except socket.timeout:
        break
    if not chunk:
        break
    buf += chunk
    while b'\x03' in buf:
        m, buf = buf.split(b'\x03', 1)
        d = json.loads(m)
        if 'error' in d:
            print('ERR', d); sys.exit(1)
        for row in (d.get('params') or {}).get('data', []):
            c.append(row[2])
s.close()
n = len(c)
if n < 2000:
    print(label, 'too few samples', n); sys.exit(1)
rate = 1257.0
w = int(0.3 * rate)
def worst(horizon):
    h = int(horizon * rate); devs = []
    step = int(0.1 * rate)
    for i in range(w, n - h, step):
        tare = sum(c[i - w:i]) / w
        seg = c[i:i + h]
        devs.append(max(max(seg) - tare, tare - min(seg)))
    devs.sort()
    return devs[-1], devs[int(len(devs) * 0.95)], devs[len(devs) // 2]
k = int(0.05 * rate)
res = []
for i in range(0, n - k, k):
    seg = c[i:i + k]; m = sum(seg) / k
    res += [(x - m) ** 2 for x in seg]
std = (sum(res) / len(res)) ** 0.5
q = n // 10
slope = (sum(c[-q:]) / q - sum(c[:q]) / q) / (0.9 * n / rate)
w15, w3 = worst(1.5), worst(3.0)
print('%-22s n=%d mean=%d std50ms=%.0f range=%d drift=%+.0f/s | worst dev after tare: 1.5s max=%.0f p95=%.0f med=%.0f ; 3s max=%.0f p95=%.0f med=%.0f'
      % (label, n, sum(c) / n, std, max(c) - min(c), slope, w15[0], w15[1], w15[2], w3[0], w3[1], w3[2]))
