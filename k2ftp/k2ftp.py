#!/usr/bin/python3
# k2ftp: read-only FTP on the K2 Plus, so finished G-code, timelapse videos and logs can be pulled off the
# printer like on stock. One user, password stored only as a salted hash, list + download only (no upload,
# rename or delete), and only these folders of Moonraker's printer_data are visible:
#   /gcodes  /timelapse  /logs
# Config: /mnt/UDISK/k2ftp/k2ftp.json (made by install.sh; "k2ftp.py --set-password" makes a new password).
# Libraries (pyftpdlib + the asyncore/asynchat backports Python 3.12+ needs) are vendored in ./lib.
import hashlib, hmac, json, os, secrets, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, 'lib'))
CONF = os.environ.get('K2FTP_CONF', os.path.join(HERE, 'k2ftp.json'))
DEFAULTS = {'root': '/mnt/UDISK/debian/printer_data', 'folders': ['gcodes', 'timelapse', 'logs'],
            'user': 'k2', 'port': 21, 'passive_ports': [60000, 60031], 'salt': '', 'password_sha256': ''}


def load():
    c = dict(DEFAULTS)
    if os.path.exists(CONF):
        c.update(json.load(open(CONF)))
    return c


def pw_hash(salt, pw):
    return hashlib.sha256((salt + pw).encode()).hexdigest()


def set_password(c):
    pw = secrets.token_urlsafe(9)
    c['salt'] = secrets.token_hex(8)
    c['password_sha256'] = pw_hash(c['salt'], pw)
    old = os.umask(0o077)
    try:
        with open(CONF + '.tmp', 'w') as f:
            json.dump(c, f, indent=1)
        os.replace(CONF + '.tmp', CONF)
    finally:
        os.umask(old)
    return pw


def serve(c):
    from pyftpdlib.authorizers import AuthenticationFailed, DummyAuthorizer
    from pyftpdlib.filesystems import AbstractedFS
    from pyftpdlib.handlers import FTPHandler
    from pyftpdlib.servers import FTPServer
    if not c['password_sha256']:
        sys.exit('k2ftp: no password set (run k2ftp.py --set-password)')
    root = os.path.realpath(c['root'])
    allowed = [f for f in c['folders'] if f and '/' not in f and f not in ('.', '..')]

    class Auth(DummyAuthorizer):
        def validate_authentication(self, username, password, handler):
            ok_user = hmac.compare_digest(username, c['user'])
            ok_pw = hmac.compare_digest(pw_hash(c['salt'], password), c['password_sha256'])
            if not (ok_user and ok_pw):
                raise AuthenticationFailed('Authentication failed.')

    class FS(AbstractedFS):
        # only root itself and the allowed folders below it; symlinks are resolved first (validpath)
        def _ok(self, path):
            rp = os.path.realpath(path)
            if rp == root:
                return True
            for f in allowed:
                top = os.path.realpath(os.path.join(root, f))
                if rp == top or rp.startswith(top + os.sep):
                    return True
            return False

        def validpath(self, path):
            return self._ok(path)

        def listdir(self, path):
            if os.path.realpath(path) == root:
                return [f for f in allowed if os.path.isdir(os.path.join(root, f))]
            return super().listdir(path)

        def listdirinfo(self, path):
            return self.listdir(path)

    auth = Auth()
    auth.add_user(c['user'], '', root, perm='elr', msg_login='K2 Plus read-only FTP', msg_quit='Bye.')
    handler = FTPHandler
    handler.authorizer = auth
    handler.abstracted_fs = FS
    handler.banner = 'K2 Plus read-only FTP ready.'
    handler.passive_ports = range(c['passive_ports'][0], c['passive_ports'][1] + 1)
    handler.permit_foreign_addresses = False
    # IPv4 on every interface (Wi-Fi and Ethernet); '' would pick '::', IPv6-only on some systems
    server = FTPServer(('0.0.0.0', int(c['port'])), handler)
    server.max_cons = 16
    server.max_cons_per_ip = 4
    server.serve_forever()


if __name__ == '__main__':
    c = load()
    if '--set-password' in sys.argv:
        print('k2ftp user %s, new password: %s' % (c['user'], set_password(c)))
    else:
        serve(c)
