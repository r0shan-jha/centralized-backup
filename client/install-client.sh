#!/usr/bin/env bash
# Installs backup-run on a protected machine.
# Usage: install-client.sh <host> <controller_host> <controller_ip> <trigger_pubkey_file>
# Set DESTDIR to install into a test root without root privileges.
set -euo pipefail
umask 077

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
D="${DESTDIR:-}"

die() {
  local rc="$1"
  shift
  printf '%s\n' "install-client: $*" >&2
  exit "$rc"
}

if [ "$#" -ne 4 ]; then
  die 2 "usage: install-client.sh <host> <controller_host> <controller_ip> <trigger_pubkey_file>"
fi
HOST="$1"
CONTROLLER_HOST="$2"
CONTROLLER_IP="$3"
PUBKEY_FILE="$4"

if [ -z "$D" ] && [ "$(id -u)" -ne 0 ]; then
  die 1 "must run as root (or set DESTDIR for a test install)"
fi

[[ "$HOST" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || die 2 "invalid host name: $HOST"
[[ "$CONTROLLER_HOST" =~ ^[A-Za-z0-9.-]+$ ]] || die 2 "invalid controller_host (allowed: A-Z a-z 0-9 . -): $CONTROLLER_HOST"
[[ "$CONTROLLER_IP" =~ ^[0-9A-Fa-f:.]+$ ]] || die 2 "invalid controller_ip: $CONTROLLER_IP"
[ -f "$PUBKEY_FILE" ] || die 2 "trigger public key file not found: $PUBKEY_FILE"

PUBKEY="$(head -n 1 "$PUBKEY_FILE")"
KEY_B64="$(printf '%s\n' "$PUBKEY" | awk '{print $2}')"
[ -n "$KEY_B64" ] || die 2 "trigger public key file has no key field: $PUBKEY_FILE"

for f in "$SRC/sbin/backup-run" "$SRC/etc/backup/client.conf.example"; do
  [ -f "$f" ] || die 1 "missing source file: $f"
done

# Program.
mkdir -p "$D/usr/local/sbin"
install -m 0755 "$SRC/sbin/backup-run" "$D/usr/local/sbin/backup-run"

# Directories.
mkdir -p "$D/etc/backup" "$D/var/lib/backup"
chmod 0700 "$D/etc/backup"
chmod 0700 "$D/var/lib/backup"

# Config, only when absent.
CONF="$D/etc/backup/client.conf"
if [ ! -e "$CONF" ]; then
  sed -e "s/@HOST@/$HOST/g" -e "s/@CONTROLLER@/$CONTROLLER_HOST/g" \
    "$SRC/etc/backup/client.conf.example" > "$CONF"
fi
chmod 0600 "$CONF"

# Passphrase, only when absent. The subshell umask keeps it unreadable from the first byte.
PASS="$D/etc/backup/passphrase"
if [ ! -e "$PASS" ]; then
  (
    umask 077
    head -c 32 /dev/urandom | base64 | tr -d '\n' > "$PASS"
  )
fi
chmod 0600 "$PASS"

# Borg SSH key, only when absent.
KEY="$D/etc/backup/id_borg"
if [ ! -e "$KEY" ]; then
  ssh-keygen -q -t ed25519 -N '' -C "borg@$HOST" -f "$KEY"
fi
chmod 0600 "$KEY"

# append_line <file> <line>: appends a line, first adding a newline when the file lacks a final one.
append_line() {
  if [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ]; then
    printf '\n' >> "$1"
  fi
  printf '%s\n' "$2" >> "$1"
}

# Trigger key in root's authorized_keys, unless already present.
SSH_DIR="$D/root/.ssh"
AUTH="$SSH_DIR/authorized_keys"
mkdir -p "$SSH_DIR"
chmod 0700 "$SSH_DIR"
if [ ! -e "$AUTH" ] || ! grep -qF -- "$KEY_B64" "$AUTH"; then
  append_line "$AUTH" "from=\"$CONTROLLER_IP\",restrict,command=\"/usr/local/sbin/backup-run\" $PUBKEY"
fi
chmod 0600 "$AUTH"

# sshd must accept root keys with forced commands.
if [ -z "$D" ] && command -v sshd > /dev/null 2>&1; then
  sshd_cfg="$(sshd -T 2> /dev/null || true)"
  if printf '%s\n' "$sshd_cfg" | grep -qi '^permitrootlogin no$'; then
    printf '%s\n' "WARNING: sshd has PermitRootLogin no. Set this in /etc/ssh/sshd_config and reload sshd:" >&2
    printf '%s\n' "  PermitRootLogin forced-commands-only" >&2
  fi
fi

cat <<MSG
Client $HOST installed.
Required sshd setting: PermitRootLogin forced-commands-only
Next steps:
  1. Copy these files to the controller:
       $D/etc/backup/id_borg.pub
       $D/etc/backup/passphrase
  2. On the controller run:
       install-controller.sh add-host $HOST <ssh_target> <client_ip> <id_borg.pub> <passphrase>
MSG
