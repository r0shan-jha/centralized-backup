#!/usr/bin/env bash
# Checks the required directives in the systemd units under controller/systemd/.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/assert.sh"

test_setup

UNIT_DIR="$REPO_ROOT/controller/systemd"

# Checks that each needle line appears in the unit file.
check_unit() {
  local unit="$1"
  shift
  local needle
  for needle in "$@"; do
    assert_file_contains "$UNIT_DIR/$unit" "$needle" "$unit has: $needle"
  done
}

# Directives shared by all three services.
SERVICE_COMMON=(
  "Wants=network-online.target"
  "After=network-online.target"
  "Type=oneshot"
  "User=borg"
  "Group=borg"
  "NoNewPrivileges=yes"
  "PrivateTmp=yes"
  "ProtectSystem=strict"
  "ProtectHome=yes"
  "ReadWritePaths=/srv/borg /var/lib/backup-ctl /var/lib/borg"
  "Nice=10"
  "IOSchedulingClass=best-effort"
  "IOSchedulingPriority=7"
)

# Directives shared by all three timers.
TIMER_COMMON=(
  "RandomizedDelaySec=600"
  "Persistent=true"
  "[Install]"
  "WantedBy=timers.target"
)

check_unit backup-ctl-run.service "${SERVICE_COMMON[@]}" \
  "Description=Run all client backups" \
  "ExecStart=/usr/local/sbin/backup-ctl run-all"

check_unit backup-ctl-check.service "${SERVICE_COMMON[@]}" \
  "Description=Check all client backup archives" \
  "ExecStart=/usr/local/sbin/backup-ctl check-all"

check_unit backup-ctl-status.service "${SERVICE_COMMON[@]}" \
  "Description=Report status of all client backups" \
  "ExecStart=/usr/local/sbin/backup-ctl status"

check_unit backup-ctl-run.timer "${TIMER_COMMON[@]}" \
  "[Unit]" \
  "Description=Timer for nightly client backups" \
  "[Timer]" \
  "OnCalendar=*-*-* 01:30:00"

check_unit backup-ctl-check.timer "${TIMER_COMMON[@]}" \
  "[Unit]" \
  "Description=Timer for weekly client backup checks" \
  "[Timer]" \
  "OnCalendar=Sun *-*-* 05:00:00"

check_unit backup-ctl-status.timer "${TIMER_COMMON[@]}" \
  "[Unit]" \
  "Description=Timer for hourly client backup status reports" \
  "[Timer]" \
  "OnCalendar=hourly"

test_finish
