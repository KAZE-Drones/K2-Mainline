# Shared by the numbered install steps. Not run directly.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MY=$ROOT/my-printer          # your backup and SSH host keys (never committed)
DIST=$ROOT/dist              # what step 2 builds (never committed)
CONF=${K2_CONFIG:-$ROOT/install/config}

say() { printf '\n==> %s\n' "$*"; }
die() { printf '\nSTOPPED: %s\n' "$*" >&2; exit 1; }

[ -f "$CONF" ] || die "no install/config yet. Run:  cp install/config.example install/config   then fill it in."
# shellcheck disable=SC1090
. "$CONF"
[ -n "${PRINTER_IP:-}" ] || die "set PRINTER_IP in install/config"
WIFI_NAME=${WIFI_NAME:-}
WIFI_PASSWORD=${WIFI_PASSWORD:-}
WIFI_COUNTRY=${WIFI_COUNTRY:-US}
TIMEZONE=${TIMEZONE:-UTC}

KEY=${K2_KEY:-$HOME/.ssh/k2_printer_ed25519}
mkdir -p "$MY" "$(dirname "$KEY")"
[ -f "$KEY" ] || ssh-keygen -q -t ed25519 -N '' -C k2-printer -f "$KEY"

# The stock system and Debian have different SSH host keys, so each gets its own known_hosts file.
_ssh() {
  local hosts=$1 user=$2; shift 2
  ssh -i "$KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 \
      -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$MY/$hosts" "$user@$PRINTER_IP" "$@"
}
on_stock()  { _ssh known_hosts_stock root "$@"; }
on_debian() { _ssh known_hosts_debian root "$@"; }
as_k2()     { _ssh known_hosts_debian k2 "$@"; }

# send on_stock|on_debian <local file> <path on the printer>: copy it and check it arrived intact.
# (cat over ssh: the stock SSH server has no SFTP.)
send() {
  local run=$1 f=$2 to=$3 a b
  printf '    sending %s (%s)\n' "$(basename "$f")" "$(du -h "$f" | cut -f1)"
  "$run" "cat > '$to'" < "$f"
  a=$(sha256sum "$f" | cut -d' ' -f1)
  b=$("$run" "sha256sum '$to'" | cut -d' ' -f1)
  [ "$a" = "$b" ] || die "$(basename "$f") arrived damaged. Run this step again."
}
