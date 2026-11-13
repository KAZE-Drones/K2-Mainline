#!/usr/bin/env python3
# k2-ai: print watcher that runs ON the printer (no PC needed).
# - Every print, however it was started (Mainsail, KlipperScreen, slicer upload): runs Creality's stock AI
#   models (k2ai-detect) on chamber camera frames. Spaghetti and warp (part lifting / coming off the plate);
#   a foreign-object check on the plate when the first layer starts.
# - A sustained detection (N frames in a row) -> PAUSE (the PAUSE macro turns the heaters off) + phone alert
#   with the frame. A single hit -> logged, frame saved. mode "alert": alert only, never pause.
# - Phone: alerts go out through ntfy with STOP / PAUSE / SNAP buttons; the command topic is streamed and
#   handled here (STOP = emergency stop, PAUSE = pause, SNAP = chamber photo).
# Config: /mnt/UDISK/k2ai/k2ai.json (topics live only there, never in the project). Stdlib only.
import json
import os
import queue
import subprocess
import sys
import threading
import time
import urllib.request

BASE = os.path.dirname(os.path.abspath(__file__))
CFG_PATH = os.path.join(BASE, 'k2ai.json')
EVENTS = os.path.join(BASE, 'events')
LOG_PATH = os.path.join(BASE, 'k2ai.log')

DEFAULTS = {
    'moonraker': 'http://127.0.0.1:7125',
    'chamber': 'http://127.0.0.1/webcam2/?action=snapshot',
    'nozzle': 'http://127.0.0.1/webcam/?action=snapshot',
    'ntfy': 'https://ntfy.sh', 'status_topic': '', 'cmd_topic': '',
    'mode': 'pause',            # pause | alert | off
    'early_s': 900,             # first 15 min of printing: check more often
    'early_every': 20, 'every': 45,
    'models': {'spaghetti': 0.50, 'warp': 0.50},
    'frames': 3,                # consecutive frames over the threshold before acting
    'foreign': 0.50,            # ywjc threshold for the first-layer plate check (alert only)
    'threads': 1,
}


def log(s):
    line = '%s %s' % (time.strftime('%Y-%m-%d %H:%M:%S'), s)
    print(line, flush=True)
    try:
        with open(LOG_PATH, 'a') as f:
            f.write(line + '\n')
    except OSError:
        pass


def load_cfg():
    cfg = dict(DEFAULTS)
    try:
        with open(CFG_PATH) as f:
            cfg.update(json.load(f))
    except (OSError, ValueError) as e:
        log('config: %r (using defaults)' % (e,))
    return cfg


CFG = load_cfg()


def http(url, data=None, method=None, headers=None, timeout=10):
    req = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()


def moonraker(path, method='GET', timeout=10):
    data = b'' if method == 'POST' else None
    return json.loads(http(CFG['moonraker'] + path, data=data, method=method, timeout=timeout).decode())


def frame(which='chamber'):
    try:
        d = http(CFG[which], timeout=10)
        return d if d[:2] == b'\xff\xd8' and len(d) > 2000 else None
    except Exception as e:
        log('frame %s: %r' % (which, e))
        return None


# ---------------- phone (ntfy) ----------------
def ntfy_send(title, message, img=None, prio=3):
    if not CFG['status_topic']:
        return False
    def hdr(s):
        return s.encode('ascii', 'replace').decode('ascii').replace('\r', '').replace('\n', '\\n')[:3000]
    cmd = '%s/%s' % (CFG['ntfy'], CFG['cmd_topic'])
    acts = '; '.join('http, %s, %s, method=POST, body=%s, clear=false' % (a, cmd, a) for a in ('STOP', 'PAUSE', 'SNAP'))
    headers = {'Title': hdr(title), 'Priority': str(prio)}
    if CFG['cmd_topic']:
        headers['Actions'] = acts
    url = '%s/%s' % (CFG['ntfy'], CFG['status_topic'])
    for attempt in range(4):
        try:
            if img:
                headers['Message'] = hdr(message)
                headers['Filename'] = 'k2_%s.jpg' % time.strftime('%H%M%S')
                http(url, data=img, method='PUT', headers=headers, timeout=40)
            else:
                http(url, data=message.encode(), method='POST', headers=headers, timeout=40)
            log('phone: %s | %s' % (title, message[:100].replace('\n', ' / ')))
            return True
        except Exception as e:
            log('phone send failed: %r' % (e,))
            time.sleep(15)
    return False


def phone_commands():
    # Streamed subscription: one long HTTP response, one JSON line per message (no polling, no rate limit)
    if not CFG['cmd_topic']:
        return
    url = '%s/%s/json' % (CFG['ntfy'], CFG['cmd_topic'])
    while True:
        try:
            req = urllib.request.Request(url)
            with urllib.request.urlopen(req, timeout=90) as r:
                for raw in r:
                    try:
                        m = json.loads(raw.decode())
                    except ValueError:
                        continue
                    if m.get('event') != 'message':
                        continue
                    cmd = (m.get('message') or '').strip().upper()
                    log('phone command: %s' % cmd)
                    if cmd == 'STOP':
                        try:
                            moonraker('/printer/emergency_stop', 'POST')
                            ntfy_send('K2 STOP done', 'Emergency stop sent from the printer (heaters and motors off).', prio=5)
                        except Exception as e:
                            log('STOP failed: %r' % (e,))
                    elif cmd == 'PAUSE':
                        try:
                            moonraker('/printer/print/pause', 'POST', timeout=60)
                            ntfy_send('K2 paused', 'Paused from the phone.', img=frame(), prio=4)
                        except Exception as e:
                            ntfy_send('K2 pause failed', repr(e)[:300], prio=4)
                    elif cmd == 'SNAP':
                        try:
                            STATUS.update(moonraker('/printer/objects/query?print_stats&virtual_sdcard')['result']['status'])
                        except Exception:
                            pass
                        ntfy_send('K2 snapshot', status_line(), img=frame())
        except Exception as e:
            log('phone stream: %r (reconnecting)' % (e,))
            time.sleep(10)


# ---------------- detector ----------------
class Detector:
    def __init__(self):
        self.p = None

    def start(self):
        exe = os.path.join(BASE, 'k2ai-detect')
        self.p = subprocess.Popen(['nice', '-n', '19', exe, os.path.join(BASE, 'models'), str(CFG['threads']), '0.25'],
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)

    def run(self, model, path):
        if self.p is None or self.p.poll() is not None:
            self.start()
        try:
            self.p.stdin.write('%s %s\n' % (model, path))
            self.p.stdin.flush()
            return json.loads(self.p.stdout.readline())
        except Exception as e:
            log('detector: %r (restarting)' % (e,))
            try:
                self.p.kill()
            except Exception:
                pass
            self.p = None
            return {'model': model, 'error': repr(e), 'det': []}


DET = Detector()


def detect(img, models):
    path = '/tmp/k2ai_frame.jpg'
    with open(path, 'wb') as f:
        f.write(img)
    return {m: DET.run(m, path) for m in models}


def save_event(img, tag):
    os.makedirs(EVENTS, exist_ok=True)
    p = os.path.join(EVENTS, '%s_%s.jpg' % (time.strftime('%Y%m%d_%H%M%S'), tag))
    with open(p, 'wb') as f:
        f.write(img)
    # keep the newest 200
    files = sorted(os.listdir(EVENTS))
    for old in files[:-200]:
        try:
            os.remove(os.path.join(EVENTS, old))
        except OSError:
            pass
    return p


STATUS = {}


def status_line():
    ps = STATUS.get('print_stats', {})
    vs = STATUS.get('virtual_sdcard', {})
    return '%s %s %.0f%%' % (ps.get('state', '?'), ps.get('filename', ''), 100 * (vs.get('progress') or 0))


def main():
    log('k2-ai start, mode %s, models %s, every %ss (first %ss: %ss)'
        % (CFG['mode'], CFG['models'], CFG['every'], CFG['early_s'], CFG['early_every']))
    threading.Thread(target=phone_commands, daemon=True).start()
    printing_since = None
    last_check = 0
    hits = {m: 0 for m in CFG['models']}
    quiet_until = 0             # after an action: no new action until resumed (pause) or 10 min (alert)
    foreign_done = False
    prev_state = None
    while True:
        time.sleep(3)
        try:
            st = moonraker('/printer/objects/query?print_stats&virtual_sdcard&toolhead&webhooks')['result']['status']
        except Exception:
            continue
        STATUS.clear()
        STATUS.update(st)
        state = st.get('print_stats', {}).get('state')
        was, prev_state = prev_state, state
        if state != 'printing' or CFG['mode'] == 'off':
            if state in ('complete', 'cancelled', 'standby', 'error') and printing_since is not None:
                log('print ended (%s)' % state)
                printing_since = None
            continue
        now = time.time()
        if printing_since is None:
            printing_since = now
            hits = {m: 0 for m in CFG['models']}
            quiet_until = 0
            foreign_done = False
            log('print started: %s' % st['print_stats'].get('filename'))
        elif was == 'paused':
            # resumed: start counting again, first check after a normal interval
            hits = {m: 0 for m in CFG['models']}
            quiet_until = 0
            last_check = now
            log('print resumed')
        if now < quiet_until:
            continue
        z = (st.get('toolhead', {}).get('position') or [0, 0, 99])[2]
        # plate check once, when the first layer starts (bed up, nothing printed yet)
        if not foreign_done and z < 1.0 and st['print_stats'].get('filament_used', 0) < 50:
            foreign_done = True
            img = frame()
            if img:
                r = detect(img, ['ywjc'])['ywjc']
                d = [x for x in r.get('det', []) if x[1] >= CFG['foreign']]
                log('plate check: %s (%s ms)' % (d, r.get('ms')))
                if d:
                    save_event(img, 'foreign')
                    ntfy_send('K2 AI: something on the plate?', 'Foreign-object check at the first layer: %s.\n%s'
                              % (', '.join('%.0f%%' % (x[1] * 100) for x in d), status_line()), img=img, prio=4)
        every = CFG['early_every'] if now - printing_since < CFG['early_s'] else CFG['every']
        if now - last_check < every:
            continue
        last_check = now
        img = frame()
        if not img:
            continue
        res = detect(img, list(CFG['models']))
        summary = []
        for m, thr in CFG['models'].items():
            d = res.get(m, {}).get('det', [])
            best = max([x[1] for x in d] or [0])
            summary.append('%s %.2f' % (m, best))
            if best >= thr:
                hits[m] += 1
                if hits[m] == 1:
                    save_event(img, m)
            else:
                hits[m] = 0
        log('check: %s | hits %s | %s' % (', '.join(summary), hits, status_line()))
        worst = max(hits, key=hits.get)
        if hits[worst] >= CFG['frames']:
            p = save_event(img, worst + '_act')
            if CFG['mode'] == 'pause':
                try:
                    moonraker('/printer/print/pause', 'POST', timeout=60)
                    what = 'Print PAUSED, heaters off (PAUSE macro).'
                except Exception as e:
                    what = 'PAUSE FAILED: %r' % (e,)
            else:
                what = 'Alert only (mode alert); still printing.'
            ntfy_send('K2 AI: possible %s' % ('spaghetti' if worst == 'spaghetti' else 'part lifting / off the plate'),
                      '%s seen in %d frames in a row. %s\n%s\nFrame: %s' % (worst, hits[worst], what, status_line(), p),
                      img=img, prio=5)
            hits = {m: 0 for m in CFG['models']}
            paused = CFG['mode'] == 'pause' and what.startswith('Print PAUSED')
            quiet_until = now + (10 ** 9 if paused else 600)


def check_now():
    # one detection pass on the current frames, nothing sent, nothing paused
    for cam, models in (('chamber', list(CFG['models']) + ['ywjc']), ('nozzle', ['zwjc'])):
        img = frame(cam)
        if not img:
            print('%s: no frame' % cam)
            continue
        for m, r in detect(img, models).items():
            print('%s %-9s %5s ms  %s' % (cam, m, r.get('ms'), r.get('det', r.get('error'))))


if __name__ == '__main__':
    if '--check' in sys.argv:
        check_now()
    else:
        main()
