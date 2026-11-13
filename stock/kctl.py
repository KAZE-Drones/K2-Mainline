#!/usr/bin/env python3
# Minimal client for klippy's API socket (the -a unix socket). No dependencies.
#   kctl.py info
#   kctl.py query heater_bed "heater_generic chamber_heater" "temperature_sensor mcu_temp"
#   kctl.py gcode "STEPPER_BUZZ STEPPER=stepper_x"
#   kctl.py estop
# Socket path: $K2_UDS or /tmp/klippy_uds_mainline
import json, os, socket, sys

UDS = os.environ.get('K2_UDS', '/tmp/klippy_uds_mainline')


def call(method, params=None, timeout=120.):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect(UDS)
    s.sendall(json.dumps({'id': 1, 'method': method, 'params': params or {}}).encode() + b'\x03')
    buf = b''
    while True:
        chunk = s.recv(65536)
        if not chunk:
            raise RuntimeError('socket closed')
        buf += chunk
        while b'\x03' in buf:
            msg, buf = buf.split(b'\x03', 1)
            d = json.loads(msg)
            if d.get('id') == 1:
                s.close()
                return d


def main():
    if len(sys.argv) < 2:
        print(__doc__ or 'usage: kctl.py info|query|gcode|estop')
        return 2
    cmd = sys.argv[1]
    try:
        if cmd == 'info':
            r = call('info', {'client_info': {'program': 'kctl', 'version': '1'}}, 10.)
        elif cmd == 'query':
            r = call('objects/query', {'objects': {n: None for n in sys.argv[2:]}}, 10.)
        elif cmd == 'gcode':
            r = call('gcode/script', {'script': ' '.join(sys.argv[2:])})
        elif cmd == 'estop':
            r = call('emergency_stop', {}, 10.)
        else:
            print('unknown command', cmd)
            return 2
    except Exception as e:
        print('KCTL_ERROR %s: %s' % (type(e).__name__, e))
        return 1
    print(json.dumps(r, sort_keys=True))
    return 1 if 'error' in r else 0


if __name__ == '__main__':
    sys.exit(main())
