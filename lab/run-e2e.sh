#!/usr/bin/env bash
# End-to-end lab: runs the real install scripts and borg in three Docker containers.
# Usage: bash lab/run-e2e.sh [down]
set -euo pipefail
export MSYS_NO_PATHCONV=1

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

dc() {
  docker compose -f lab/docker-compose.yml "$@"
}

if [ "${1:-}" = "down" ]; then
  dc down -v
  exit 0
fi

PASS_COUNT=0
FAIL_COUNT=0
pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '%s\n' "PASS: $*"
}
fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf '%s\n' "FAIL: $*"
}
step() {
  printf '%s\n' "== $*"
}

declare -A IP=([web01]=172.30.0.11 [db01]=172.30.0.12)
CLIENTS=(web01 db01)
CTL_IP=172.30.0.10

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

step "start containers"
dc up -d --build
for svc in backup-ctl web01 db01; do
  ready=0
  for _ in $(seq 1 30); do
    if dc exec -T "$svc" bash -c 'exec 3<>/dev/tcp/127.0.0.1/22' > /dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 1
  done
  if [ "$ready" -eq 1 ]; then
    pass "sshd answers on $svc"
  else
    fail "sshd does not answer on $svc after 30 s"
  fi
done
if [ "$FAIL_COUNT" -ne 0 ]; then
  printf '%s\n' "Summary: $PASS_COUNT passed, $FAIL_COUNT failed"
  exit 1
fi

step "install controller"
dc exec -T backup-ctl /opt/backup/controller/install-controller.sh install
dc exec -T backup-ctl cat /etc/backup-ctl/id_trigger.pub > "$TMP/id_trigger.pub"
for svc in "${CLIENTS[@]}"; do
  dc exec -T "$svc" sh -c 'cat > /root/id_trigger.pub' < "$TMP/id_trigger.pub"
done
if [ -s "$TMP/id_trigger.pub" ]; then
  pass "trigger public key copied to the clients"
else
  fail "trigger public key is empty"
fi

step "install clients"
for svc in "${CLIENTS[@]}"; do
  dc exec -T "$svc" /opt/backup/client/install-client.sh "$svc" backup-ctl "$CTL_IP" /root/id_trigger.pub
done
SEED="lab-seed-$(head -c 24 /dev/urandom | base64 | tr -d '\n')"
printf '%s\n' "$SEED" | dc exec -T web01 sh -c 'cat > /etc/lab-test.txt'

step "register hosts on the controller"
for svc in "${CLIENTS[@]}"; do
  ip="${IP[$svc]}"
  dc exec -T "$svc" cat /etc/backup/id_borg.pub > "$TMP/$svc.pub"
  dc exec -T "$svc" cat /etc/backup/passphrase > "$TMP/$svc.pass"
  dc exec -T backup-ctl sh -c "umask 077; mkdir -p /root/transfer/$svc; chmod 0700 /root/transfer /root/transfer/$svc; cat > /root/transfer/$svc/id_borg.pub" < "$TMP/$svc.pub"
  dc exec -T backup-ctl sh -c "umask 077; cat > /root/transfer/$svc/passphrase" < "$TMP/$svc.pass"
  dc exec -T backup-ctl /opt/backup/controller/install-controller.sh add-host "$svc" "root@$ip" "$ip" \
    "/root/transfer/$svc/id_borg.pub" "/root/transfer/$svc/passphrase"
  dc exec -T backup-ctl rm -f "/root/transfer/$svc/passphrase"
  rm -f "$TMP/$svc.pass"
done

step "backup, status and check as borg"
bctl() {
  dc exec -T -u borg backup-ctl backup-ctl "$@"
}
for svc in "${CLIENTS[@]}"; do
  rc=0
  bctl run "$svc" || rc=$?
  if [ "$rc" -eq 0 ]; then pass "backup-ctl run $svc exits 0"; else fail "backup-ctl run $svc exited $rc"; fi
done
rc=0
status_out="$(bctl status)" || rc=$?
printf '%s\n' "$status_out"
if [ "$rc" -eq 0 ]; then pass "backup-ctl status exits 0"; else fail "backup-ctl status exited $rc"; fi
for svc in "${CLIENTS[@]}"; do
  if printf '%s\n' "$status_out" | grep -q "$svc OK"; then
    pass "status reports $svc OK"
  else
    fail "status does not report $svc OK"
  fi
done
rc=0
bctl check web01 || rc=$?
if [ "$rc" -eq 0 ]; then pass "backup-ctl check web01 exits 0"; else fail "backup-ctl check web01 exited $rc"; fi

step "restore test"
ARCHIVE="$(dc exec -T backup-ctl cat /var/lib/backup-ctl/web01.last_archive | tr -d '\r\n')"
printf '%s\n' "archive: $ARCHIVE"
restored=""
rc=0
restored="$(dc exec -T -u borg backup-ctl bash -c '
  set -euo pipefail
  d="$(mktemp -d /var/tmp/restore.XXXXXX)"
  cd "$d"
  export BORG_PASSCOMMAND="cat /etc/backup-ctl/passphrases/web01"
  borg extract "/srv/borg/web01::$1" etc/lab-test.txt
  sha256sum etc/lab-test.txt | cut -d" " -f1
  rm -rf "$d"
' _ "$ARCHIVE" | tail -n 1 | tr -d '\r\n')" || rc=$?
live="$(dc exec -T web01 sha256sum /etc/lab-test.txt | cut -d' ' -f1 | tr -d '\r\n')"
if [ "$rc" -eq 0 ] && [ -n "$restored" ] && [ "$restored" = "$live" ]; then
  pass "restored etc/lab-test.txt matches web01 (sha256 $restored)"
else
  fail "restored hash '$restored' differs from web01 hash '$live' (rc=$rc)"
fi

step "append-only and tamper guard"
del_rc=0
dc exec -T web01 bash -c '. /etc/backup/client.conf; export BORG_REPO BORG_PASSCOMMAND BORG_RSH; borg delete "::$1"' _ "$ARCHIVE" || del_rc=$?
printf '%s\n' "client-side borg delete exit code: $del_rc"
printf '%s\n' "controller archive list for web01:"
dc exec -T -u borg backup-ctl bash -c 'BORG_PASSCOMMAND="cat /etc/backup-ctl/passphrases/web01" borg list --short /srv/borg/web01' || true
prune_rc=0
bctl prune web01 2> "$TMP/prune.err" || prune_rc=$?
cat "$TMP/prune.err"
if [ "$prune_rc" -eq 1 ]; then
  pass "backup-ctl prune web01 exits 1 after the client-side delete"
else
  fail "backup-ctl prune web01 exited $prune_rc, expected 1"
fi
if grep -q 'archives missing on web01' "$TMP/prune.err"; then
  pass "prune stderr contains 'archives missing on web01'"
else
  fail "prune stderr lacks 'archives missing on web01'"
fi
printf '%s\n' "repository transaction log, last 20 lines:"
dc exec -T backup-ctl sh -c 'if [ -f /srv/borg/web01/transactions ]; then tail -n 20 /srv/borg/web01/transactions; fi' || true

printf '%s\n' "Summary: $PASS_COUNT passed, $FAIL_COUNT failed"
printf '%s\n' "Lab left running. Remove it with: bash lab/run-e2e.sh down"
if [ "$FAIL_COUNT" -ne 0 ]; then
  exit 1
fi
