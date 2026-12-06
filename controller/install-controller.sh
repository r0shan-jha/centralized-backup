#!/usr/bin/env bash
# Installs backup-ctl on the controller and registers protected machines.
# Usage:
#   install-controller.sh install
#   install-controller.sh add-host <name> <ssh_target> <client_ip> <client_borg_pubkey_file> <passphrase_file>
# Set DESTDIR to install into a test root without root privileges.
set -euo pipefail
umask 077

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
D="${DESTDIR:-}"
CTL_DIR="$D/etc/backup-ctl"
BORG_HOME="$D/var/lib/borg"

die() {
  local rc="$1"
  shift
  printf '%s\n' "install-controller: $*" >&2
  exit "$rc"
}

# append_line <file> <line>: appends a line, first adding a newline when the file lacks a final one.
append_line() {
  if [ -s "$1" ] && [ -n "$(tail -c 1 "$1")" ]; then
    printf '\n' >> "$1"
  fi
  printf '%s\n' "$2" >> "$1"
}

usage() {
  die 2 "usage: install-controller.sh install | add-host <name> <ssh_target> <client_ip> <client_borg_pubkey_file> <passphrase_file>"
}

[ "$#" -ge 1 ] || usage
CMD="$1"
shift

if [ -z "$D" ] && [ "$(id -u)" -ne 0 ]; then
  die 1 "must run as root (or set DESTDIR for a test install)"
fi

UNITS=(
  backup-ctl-run.service backup-ctl-run.timer
  backup-ctl-check.service backup-ctl-check.timer
  backup-ctl-status.service backup-ctl-status.timer
)
TIMERS=(backup-ctl-run.timer backup-ctl-check.timer backup-ctl-status.timer)

do_install() {
  [ "$#" -eq 0 ] || usage
  local f
  for f in "$SRC/sbin/backup-ctl" "$SRC/etc/backup-ctl/controller.conf.example"; do
    [ -f "$f" ] || die 1 "missing source file: $f"
  done
  for f in "${UNITS[@]}"; do
    [ -f "$SRC/systemd/$f" ] || die 1 "missing source file: $SRC/systemd/$f"
  done

  if [ -z "$D" ] && ! id borg > /dev/null 2>&1; then
    useradd --system --home-dir /var/lib/borg --create-home --shell /bin/bash borg
  fi

  mkdir -p "$D/usr/local/sbin" "$D/etc/systemd/system"
  install -m 0755 "$SRC/sbin/backup-ctl" "$D/usr/local/sbin/backup-ctl"
  for f in "${UNITS[@]}"; do
    install -m 0644 "$SRC/systemd/$f" "$D/etc/systemd/system/$f"
  done

  mkdir -p "$CTL_DIR" "$CTL_DIR/passphrases" "$CTL_DIR/keys" \
    "$D/srv/borg" "$D/var/lib/backup-ctl" "$BORG_HOME/.ssh"
  chmod 0750 "$CTL_DIR"
  chmod 0700 "$CTL_DIR/passphrases"
  chmod 0700 "$CTL_DIR/keys"
  chmod 0700 "$D/srv/borg"
  chmod 0700 "$D/var/lib/backup-ctl"
  chmod 0700 "$BORG_HOME/.ssh"

  if [ ! -e "$CTL_DIR/controller.conf" ]; then
    cp "$SRC/etc/backup-ctl/controller.conf.example" "$CTL_DIR/controller.conf"
  fi
  chmod 0640 "$CTL_DIR/controller.conf"
  if [ ! -e "$CTL_DIR/hosts.conf" ]; then
    : > "$CTL_DIR/hosts.conf"
  fi
  chmod 0640 "$CTL_DIR/hosts.conf"

  if [ ! -e "$CTL_DIR/id_trigger" ]; then
    ssh-keygen -q -t ed25519 -N '' -C "backup-ctl trigger" -f "$CTL_DIR/id_trigger"
  fi
  chmod 0600 "$CTL_DIR/id_trigger"

  if [ -z "$D" ]; then
    chown -R borg:borg "$CTL_DIR" /srv/borg /var/lib/backup-ctl /var/lib/borg
    if [ -d /run/systemd/system ]; then
      systemctl daemon-reload
      systemctl enable --now "${TIMERS[@]}"
    else
      printf '%s\n' "systemd is not running; enable the timers later with: systemctl enable --now ${TIMERS[*]}" >&2
    fi
  fi

  printf '%s\n' "Controller installed."
  printf '%s\n' "Trigger public key for the client installs: $CTL_DIR/id_trigger.pub"
}

do_add_host() {
  [ "$#" -eq 5 ] || usage
  local name="$1" target="$2" client_ip="$3" pubkey_file="$4" pass_file="$5"

  [[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]] || die 2 "invalid host name: $name"
  [[ "$target" =~ ^[A-Za-z0-9._@:-]+$ ]] && [[ "$target" != -* ]] || die 2 "invalid ssh_target: $target"
  [[ "$client_ip" =~ ^[0-9A-Fa-f:.]+$ ]] || die 2 "invalid client_ip: $client_ip"
  [ -f "$pubkey_file" ] || die 2 "client borg public key file not found: $pubkey_file"
  [ -f "$pass_file" ] || die 2 "passphrase file not found: $pass_file"

  local pubkey key_b64
  pubkey="$(head -n 1 "$pubkey_file")"
  key_b64="$(printf '%s\n' "$pubkey" | awk '{print $2}')"
  [ -n "$key_b64" ] || die 2 "public key file has no key field: $pubkey_file"

  local hosts="$CTL_DIR/hosts.conf"
  local pass_dst="$CTL_DIR/passphrases/$name"
  local repo="$D/srv/borg/$name"
  local keyfile="$CTL_DIR/keys/$name.key"
  local auth="$BORG_HOME/.ssh/authorized_keys"

  # Refuse before changing anything when the stored passphrase differs.
  if [ -e "$pass_dst" ] && ! cmp -s "$pass_file" "$pass_dst"; then
    die 1 "passphrase for $name already exists and differs; nothing changed"
  fi

  mkdir -p "$CTL_DIR/passphrases" "$CTL_DIR/keys" "$D/srv/borg" "$BORG_HOME/.ssh"

  # hosts.conf
  if [ ! -e "$hosts" ] || ! grep -q -- "^$name " "$hosts"; then
    printf '%s\n' "$name $target" >> "$hosts"
  fi

  # Restricted borg key.
  chmod 0700 "$BORG_HOME/.ssh"
  if [ ! -e "$auth" ] || ! grep -qF -- "$key_b64" "$auth"; then
    append_line "$auth" "from=\"$client_ip\",restrict,command=\"borg serve --append-only --restrict-to-repository /srv/borg/$name\" $pubkey"
  fi
  chmod 0600 "$auth"

  # Passphrase copy.
  if [ ! -e "$pass_dst" ]; then
    (
      umask 077
      cp "$pass_file" "$pass_dst"
    )
  fi
  chmod 0600 "$pass_dst"

  if [ -z "$D" ]; then
    chown borg:borg "$auth" "$pass_dst"
  fi

  # Repository and key export.
  if [ ! -e "$repo" ]; then
    local passcmd
    passcmd="cat $(printf '%q' "$pass_dst")"
    if [ -z "$D" ]; then
      runuser -u borg -- env "BORG_PASSCOMMAND=$passcmd" borg init --encryption=repokey-blake2 "$repo"
      runuser -u borg -- env "BORG_PASSCOMMAND=$passcmd" borg key export "$repo" "$keyfile"
    else
      BORG_PASSCOMMAND="$passcmd" borg init --encryption=repokey-blake2 "$repo"
      BORG_PASSCOMMAND="$passcmd" borg key export "$repo" "$keyfile"
    fi
    chmod 0600 "$keyfile"
    if [ -z "$D" ]; then
      chown borg:borg "$keyfile"
      chown -R borg:borg "$repo"
    fi
  fi

  cat <<MSG
Host $name registered.
Store the exported key file and the passphrase offline, away from this controller:
  key file:   $keyfile
  passphrase: $pass_dst
MSG
}

case "$CMD" in
  install) do_install "$@" ;;
  add-host) do_add_host "$@" ;;
  *) usage ;;
esac
