#!/usr/bin/env python3
# Run a shell command on the K2 mainline USB console (g_serial -> /dev/ttyACM0) and print its output.
#   k2con.py [-t seconds] 'command'      (everything read is also appended to /root/k2con.log)
import os, select, sys, time
t = 30.0
a = sys.argv[1:]
if a and a[0] == '-t':
    t = float(a[1]); a = a[2:]
cmd = ' '.join(a)
fd = os.open('/dev/ttyACM0', os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
tag = '__K2END_%d__' % int(time.time() * 1000)
# drain what is pending
end = time.time() + 0.3
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.1)
    if r:
        try: os.read(fd, 65536)
        except BlockingIOError: pass
data = ('%s; echo %s$?\n' % (cmd, tag)).encode()
wend = time.time() + 10
while data and time.time() < wend:
    try:
        n = os.write(fd, data)
        data = data[n:]
    except BlockingIOError:
        time.sleep(0.1)
if data:
    print('[write timed out: console not reading]')
    sys.exit(3)
buf = b''
end = time.time() + t
while time.time() < end:
    r, _, _ = select.select([fd], [], [], 0.5)
    if r:
        try: buf += os.read(fd, 65536)
        except BlockingIOError: pass
        txt = buf.decode('utf-8', 'replace')
        i = txt.rfind(tag)
        if i >= 0 and txt.find('\n', i) > 0 and txt.count(tag) >= 2:
            break
open('/root/k2con.log', 'ab').write(buf)
txt = buf.decode('utf-8', 'replace').replace('\r', '')
lines = txt.split('\n')
out = [l for l in lines[1:] if tag not in l]
rc = [l.split(tag)[1].strip() for l in lines if tag in l and not l.rstrip().endswith('$?')]
print('\n'.join(out).rstrip())
print('[rc=%s]' % (rc[-1] if rc else 'TIMEOUT'))
