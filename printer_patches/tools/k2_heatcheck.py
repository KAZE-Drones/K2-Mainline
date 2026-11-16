#!/usr/bin/python3
# k2_heatcheck: heat the bed and the chamber, log temperature and heater power every 2 s, then turn both off
# and print how steady they were. Checks the chamber PID (printer.cfg, 2026-11-16) and the bed PID.
# Runs on the printer, talks to Moonraker on 127.0.0.1:7125. HEATS THE PRINTER: only with the user's GO.
#   python3 k2_heatcheck.py [--bed 100] [--chamber 50] [--minutes 20] [--csv /mnt/UDISK/k2-updates/heatcheck.csv]
# Ctrl-C stops early; the heaters are switched off in every case (also on an error).
import argparse, csv, json, math, sys, time, urllib.parse, urllib.request
API = 'http://127.0.0.1:7125'
OBJ = 'heater_bed=temperature,target,power&heater_generic%20chamber_heater=temperature,target,power' \
      '&extruder=temperature&print_stats=state'


def get(path):
    with urllib.request.urlopen(API + path, timeout=5) as r:
        return json.load(r)['result']


def gcode(script):
    req = urllib.request.Request(API + '/printer/gcode/script?script=' + urllib.parse.quote(script),
                                 method='POST')
    with urllib.request.urlopen(req, timeout=30) as r:
        r.read()


def heaters_off():
    for s in ('M140 S0', 'M141 S0'):
        for _ in range(3):
            try:
                gcode(s)
                break
            except Exception as e:
                print('  retry %s: %s' % (s, e))
                time.sleep(1)


def summary(name, rows, target, t0):
    temps = [(r[0], r[1]) for r in rows]
    pw = [r[2] for r in rows]
    reach = next((t - t0 for t, v in temps if v >= target - 2), None)
    peak = max(v for _, v in temps)
    tail = [r for r in rows if r[0] >= rows[-1][0] - 600]          # last 10 min
    if reach is not None:
        tail = [r for r in tail if r[0] - t0 >= reach]
    tv = [r[1] for r in tail] or [float('nan')]
    tp = [r[2] for r in tail] or [float('nan')]
    mean = sum(tv) / len(tv)
    std = math.sqrt(sum((v - mean) ** 2 for v in tv) / len(tv))
    flips = sum(1 for a, b in zip(tp, tp[1:]) if (a > 0.5) != (b > 0.5))
    print('%-8s target %5.1f  reached target-2 after %s  peak %.1f' % (
        name, target, '%d s' % reach if reach is not None else 'NEVER', peak))
    print('         last 10 min: %.2f .. %.2f C (mean %.2f, std %.2f)   power %.2f .. %.2f (mean %.2f), '
          'full on/off flips %d' % (min(tv), max(tv), mean, std, min(tp), max(tp), sum(tp) / len(tp), flips))
    print('         on/off control shows as power 0 <-> 1 flips and a swing of several C; PID as a steady '
          'partial power and a swing well under 1 C')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--bed', type=float, default=100)
    ap.add_argument('--chamber', type=float, default=50)
    ap.add_argument('--minutes', type=float, default=20)
    ap.add_argument('--csv', default='/mnt/UDISK/k2-updates/heatcheck_%s.csv' % time.strftime('%Y%m%d_%H%M'))
    a = ap.parse_args()
    if not (0 <= a.bed <= 110 and 0 <= a.chamber <= 60):
        sys.exit('bed 0..110, chamber 0..60')
    st = get('/printer/objects/query?print_stats=state')['status']['print_stats']['state']
    if st in ('printing', 'paused'):
        sys.exit('printer is %s: not heating' % st)
    print('heating: bed %.0f C, chamber %.0f C, for %.0f min; log %s' % (a.bed, a.chamber, a.minutes, a.csv))
    rows_b, rows_c = [], []
    t0 = time.time()
    try:
        gcode('M140 S%.0f' % a.bed)
        gcode('M141 S%.0f' % a.chamber)
        with open(a.csv, 'w', newline='') as f:
            w = csv.writer(f)
            w.writerow(['t_s', 'bed_temp', 'bed_target', 'bed_power', 'chamber_temp', 'chamber_target',
                        'chamber_power', 'nozzle_temp'])
            last_print = 0
            while time.time() - t0 < a.minutes * 60:
                s = get('/printer/objects/query?' + OBJ)['status']
                b, c = s['heater_bed'], s['heater_generic chamber_heater']
                now = time.time()
                if s['print_stats']['state'] in ('printing', 'paused'):
                    print('a print started: stopping the check (heaters left to the print)')
                    return
                if b['temperature'] > a.bed + 10 or c['temperature'] > 65:
                    print('SAFETY STOP: bed %.1f chamber %.1f' % (b['temperature'], c['temperature']))
                    break
                w.writerow(['%.1f' % (now - t0), b['temperature'], b['target'], b['power'],
                            c['temperature'], c['target'], c['power'], s['extruder']['temperature']])
                rows_b.append((now, b['temperature'], b['power']))
                rows_c.append((now, c['temperature'], c['power']))
                if now - last_print >= 30:
                    last_print = now
                    print('%5.0f s  bed %5.1f/%3.0f power %.2f   chamber %5.1f/%3.0f power %.2f' % (
                        now - t0, b['temperature'], b['target'], b['power'], c['temperature'], c['target'],
                        c['power']))
                    sys.stdout.flush()
                time.sleep(2)
    except KeyboardInterrupt:
        print('stopped by Ctrl-C')
    finally:
        heaters_off()
        print('heaters off (M140 S0, M141 S0)')
    if len(rows_b) > 30:
        summary('bed', rows_b, a.bed, t0)
        if a.chamber > 0:
            summary('chamber', rows_c, a.chamber, t0)
    print('csv:', a.csv)


if __name__ == '__main__':
    main()
