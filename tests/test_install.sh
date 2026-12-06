#!/usr/bin/env bash
# Tests client/install-client.sh and controller/install-controller.sh with DESTDIR and real ssh-keygen.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/assert.sh"

test_setup

CLIENT_INSTALL="$REPO_ROOT/client/install-client.sh"
CTL_INSTALL="$REPO_ROOT/controller/install-controller.sh"
export DESTDIR="$TEST_TMP/root"
R="$DESTDIR"

# A trigger key and a client borg key, made with the real ssh-keygen.
ssh-keygen -q -t ed25519 -N '' -C trigger -f "$TEST_TMP/trigger"
TRIG_B64="$(awk '{print $2}' "$TEST_TMP/trigger.pub")"

# ---- client install ----
out="$(bash "$CLIENT_INSTALL" web01 backup-ctl.example.net 10.0.0.5 "$TEST_TMP/trigger.pub" 2>&1)"
assert_rc 0 "$?" "client install exits 0"
assert_file_exists "$R/usr/local/sbin/backup-run" "backup-run installed"
assert_file_exists "$R/etc/backup/client.conf" "client.conf created"
assert_file_exists "$R/etc/backup/passphrase" "passphrase created"
assert_file_exists "$R/etc/backup/id_borg" "id_borg created"
assert_file_exists "$R/etc/backup/id_borg.pub" "id_borg.pub created"
assert_file_exists "$R/root/.ssh/authorized_keys" "root authorized_keys created"
[ -d "$R/var/lib/backup" ]
assert_rc 0 "$?" "var/lib/backup exists"
assert_file_contains "$R/etc/backup/client.conf" 'BACKUP_HOST="web01"' "host placeholder replaced"
assert_file_contains "$R/etc/backup/client.conf" 'BORG_REPO="ssh://borg@backup-ctl.example.net/srv/borg/web01"' "controller placeholder replaced"
if grep -q '@HOST@\|@CONTROLLER@' "$R/etc/backup/client.conf"; then
  assert_eq "none" "found" "no placeholder left in client.conf"
fi
AUTH="$R/root/.ssh/authorized_keys"
assert_file_contains "$AUTH" 'from="10.0.0.5"' "client authorized_keys has from="
assert_file_contains "$AUTH" 'restrict' "client authorized_keys has restrict"
assert_file_contains "$AUTH" 'command="/usr/local/sbin/backup-run"' "client authorized_keys has forced command"
assert_file_contains "$AUTH" "$TRIG_B64" "client authorized_keys has the trigger key"
assert_file_contains "$STUB_LOG" "chmod 0600 $R/etc/backup/passphrase" "passphrase chmod 0600"
assert_file_contains "$STUB_LOG" "chmod 0600 $R/etc/backup/id_borg" "id_borg chmod 0600"
assert_file_contains "$STUB_LOG" "chmod 0600 $R/etc/backup/client.conf" "client.conf chmod 0600"
assert_file_contains "$STUB_LOG" "chmod 0600 $AUTH" "authorized_keys chmod 0600"
assert_file_contains "$STUB_LOG" "chmod 0700 $R/etc/backup" "etc/backup chmod 0700"
assert_file_contains "$STUB_LOG" "chmod 0700 $R/root/.ssh" "root .ssh chmod 0700"
assert_contains "$out" "id_borg.pub" "client prints next steps"

# idempotence
PASS1="$(cat "$R/etc/backup/passphrase")"
KEY1="$(cat "$R/etc/backup/id_borg.pub")"
bash "$CLIENT_INSTALL" web01 backup-ctl.example.net 10.0.0.5 "$TEST_TMP/trigger.pub" > /dev/null 2>&1
assert_rc 0 "$?" "client install second run exits 0"
assert_line_count "$AUTH" "$TRIG_B64" 1 "client authorized_keys has one trigger line after rerun"
assert_eq "$PASS1" "$(cat "$R/etc/backup/passphrase")" "passphrase unchanged on rerun"
assert_eq "$KEY1" "$(cat "$R/etc/backup/id_borg.pub")" "id_borg unchanged on rerun"

# existing authorized_keys without a trailing newline
printf '%s' "ssh-ed25519 AAAAexisting old" > "$AUTH"
bash "$CLIENT_INSTALL" web01 backup-ctl.example.net 10.0.0.5 "$TEST_TMP/trigger.pub" > /dev/null 2>&1
assert_rc 0 "$?" "client install with an unterminated authorized_keys exits 0"
assert_eq "ssh-ed25519 AAAAexisting old" "$(sed -n 1p "$AUTH")" "old key stays alone on line 1"
assert_contains "$(sed -n 2p "$AUTH")" "$TRIG_B64" "trigger line is on line 2"
assert_eq "2" "$(wc -l < "$AUTH" | tr -d ' ')" "client authorized_keys has two lines"

# validation
bash "$CLIENT_INSTALL" ../x backup-ctl 10.0.0.5 "$TEST_TMP/trigger.pub" > /dev/null 2>&1
assert_rc 2 "$?" "client rejects bad host name"
bash "$CLIENT_INSTALL" Web01 backup-ctl 10.0.0.5 "$TEST_TMP/trigger.pub" > /dev/null 2>&1
assert_rc 2 "$?" "client rejects upper-case host name"
bash "$CLIENT_INSTALL" web01 'a/b&c' 10.0.0.5 "$TEST_TMP/trigger.pub" > /dev/null 2>&1
assert_rc 2 "$?" "client rejects bad controller_host"
bash "$CLIENT_INSTALL" web01 backup-ctl '10.0.0.5"x' "$TEST_TMP/trigger.pub" > /dev/null 2>&1
assert_rc 2 "$?" "client rejects bad controller_ip"
bash "$CLIENT_INSTALL" web01 backup-ctl 10.0.0.5 "$TEST_TMP/missing.pub" > /dev/null 2>&1
assert_rc 2 "$?" "client rejects missing pubkey file"
bash "$CLIENT_INSTALL" web01 > /dev/null 2>&1
assert_rc 2 "$?" "client rejects wrong argument count"

# ---- controller install ----
bash "$CTL_INSTALL" install > "$TEST_TMP/ctl.out" 2>&1
assert_rc 0 "$?" "controller install exits 0"
assert_file_exists "$R/usr/local/sbin/backup-ctl" "backup-ctl installed"
for u in backup-ctl-run.service backup-ctl-run.timer backup-ctl-check.service backup-ctl-check.timer backup-ctl-status.service backup-ctl-status.timer; do
  assert_file_exists "$R/etc/systemd/system/$u" "unit $u installed"
done
assert_file_exists "$R/etc/backup-ctl/controller.conf" "controller.conf created"
assert_file_exists "$R/etc/backup-ctl/hosts.conf" "hosts.conf created"
assert_file_exists "$R/etc/backup-ctl/id_trigger" "id_trigger created"
assert_file_exists "$R/etc/backup-ctl/id_trigger.pub" "id_trigger.pub created"
for d in etc/backup-ctl/passphrases etc/backup-ctl/keys srv/borg var/lib/backup-ctl var/lib/borg/.ssh; do
  [ -d "$R/$d" ]
  assert_rc 0 "$?" "directory $d exists"
done
assert_file_contains "$STUB_LOG" "chmod 0600 $R/etc/backup-ctl/id_trigger" "id_trigger chmod 0600"
assert_file_contains "$STUB_LOG" "chmod 0700 $R/etc/backup-ctl/passphrases" "passphrases dir chmod 0700"
assert_file_contains "$STUB_LOG" "chmod 0700 $R/var/lib/borg/.ssh" "borg .ssh chmod 0700"
assert_file_contains "$STUB_LOG" "chmod 0750 $R/etc/backup-ctl" "etc/backup-ctl chmod 0750"
assert_file_contains "$STUB_LOG" "chmod 0640 $R/etc/backup-ctl/hosts.conf" "hosts.conf chmod 0640"
assert_file_contains "$TEST_TMP/ctl.out" "id_trigger.pub" "controller prints trigger pubkey path"
TRIG1="$(cat "$R/etc/backup-ctl/id_trigger.pub")"
bash "$CTL_INSTALL" install > /dev/null 2>&1
assert_rc 0 "$?" "controller install second run exits 0"
assert_eq "$TRIG1" "$(cat "$R/etc/backup-ctl/id_trigger.pub")" "trigger key unchanged on rerun"

# ---- add-host ----
HOSTKEY="$TEST_TMP/hostkey"
ssh-keygen -q -t ed25519 -N '' -C borg@web01 -f "$HOSTKEY"
HOST_B64="$(awk '{print $2}' "$HOSTKEY.pub")"
printf '%s' "s3cret-passphrase-one" > "$TEST_TMP/pass1"
printf '%s' "s3cret-passphrase-two" > "$TEST_TMP/pass2"
: > "$STUB_LOG"

bash "$CTL_INSTALL" add-host web01 root@10.0.0.11 10.0.0.11 "$HOSTKEY.pub" "$TEST_TMP/pass1" > "$TEST_TMP/add.out" 2>&1
assert_rc 0 "$?" "add-host exits 0"
CTLAUTH="$R/var/lib/borg/.ssh/authorized_keys"
assert_file_exists "$CTLAUTH" "borg authorized_keys created"
assert_file_contains "$CTLAUTH" 'from="10.0.0.11"' "borg authorized_keys has from="
assert_file_contains "$CTLAUTH" 'restrict' "borg authorized_keys has restrict"
assert_file_contains "$CTLAUTH" 'command="borg serve --append-only --restrict-to-repository /srv/borg/web01"' "borg authorized_keys has forced command"
assert_file_contains "$CTLAUTH" "$HOST_B64" "borg authorized_keys has the host key"
assert_file_contains "$R/etc/backup-ctl/hosts.conf" "web01 root@10.0.0.11" "hosts.conf has the host"
assert_file_exists "$R/etc/backup-ctl/passphrases/web01" "passphrase copied"
assert_eq "s3cret-passphrase-one" "$(cat "$R/etc/backup-ctl/passphrases/web01")" "passphrase content copied"
assert_file_contains "$STUB_LOG" "borg init --encryption=repokey-blake2 $R/srv/borg/web01" "borg init logged"
assert_file_contains "$STUB_LOG" "borg key export $R/srv/borg/web01 $R/etc/backup-ctl/keys/web01.key" "borg key export logged"
assert_file_contains "$STUB_LOG" "chmod 0600 $R/etc/backup-ctl/passphrases/web01" "passphrase chmod 0600"
assert_file_contains "$STUB_LOG" "chmod 0600 $R/etc/backup-ctl/keys/web01.key" "key export chmod 0600"
assert_file_contains "$STUB_LOG" "chmod 0600 $CTLAUTH" "borg authorized_keys chmod 0600"
assert_file_exists "$R/etc/backup-ctl/keys/web01.key" "key export file exists"
assert_file_contains "$STUB_LOG.env" "BORG_PASSCOMMAND=cat $R/etc/backup-ctl/passphrases/web01" "borg called with passphrase command"
assert_contains "$(cat "$TEST_TMP/add.out")" "offline" "add-host prints offline reminder"

# idempotence
: > "$STUB_LOG"
bash "$CTL_INSTALL" add-host web01 root@10.0.0.11 10.0.0.11 "$HOSTKEY.pub" "$TEST_TMP/pass1" > /dev/null 2>&1
assert_rc 0 "$?" "add-host second run exits 0"
assert_line_count "$CTLAUTH" "$HOST_B64" 1 "one borg authorized_keys line after rerun"
assert_line_count "$R/etc/backup-ctl/hosts.conf" "web01 " 1 "one hosts.conf line after rerun"
assert_eq "s3cret-passphrase-one" "$(cat "$R/etc/backup-ctl/passphrases/web01")" "passphrase unchanged on rerun"
assert_line_count "$STUB_LOG" "borg init" 0 "borg init not repeated for an existing repository"

# different passphrase for an existing host
bash "$CTL_INSTALL" add-host web01 root@10.0.0.11 10.0.0.11 "$HOSTKEY.pub" "$TEST_TMP/pass2" > /dev/null 2>&1
assert_rc 1 "$?" "add-host with a different passphrase exits 1"
assert_eq "s3cret-passphrase-one" "$(cat "$R/etc/backup-ctl/passphrases/web01")" "passphrase still unchanged after conflict"

# second host appends a second hosts.conf line
bash "$CTL_INSTALL" add-host db01 root@10.0.0.12 10.0.0.12 "$HOSTKEY.pub" "$TEST_TMP/pass2" > /dev/null 2>&1
assert_rc 0 "$?" "add-host second host exits 0"
assert_file_contains "$R/etc/backup-ctl/hosts.conf" "db01 root@10.0.0.12" "hosts.conf has the second host"

# existing authorized_keys without a trailing newline
ssh-keygen -q -t ed25519 -N '' -C borg@app01 -f "$TEST_TMP/hostkey2"
HOST2_B64="$(awk '{print $2}' "$TEST_TMP/hostkey2.pub")"
printf '%s' "ssh-ed25519 AAAAexisting old" > "$CTLAUTH"
bash "$CTL_INSTALL" add-host app01 root@10.0.0.13 10.0.0.13 "$TEST_TMP/hostkey2.pub" "$TEST_TMP/pass2" > /dev/null 2>&1
assert_rc 0 "$?" "add-host with an unterminated authorized_keys exits 0"
assert_eq "ssh-ed25519 AAAAexisting old" "$(sed -n 1p "$CTLAUTH")" "old borg key stays alone on line 1"
assert_contains "$(sed -n 2p "$CTLAUTH")" "$HOST2_B64" "new borg key is on line 2"
assert_eq "2" "$(wc -l < "$CTLAUTH" | tr -d ' ')" "borg authorized_keys has two lines"

# validation
bash "$CTL_INSTALL" add-host ../etc root@h 10.0.0.1 "$HOSTKEY.pub" "$TEST_TMP/pass1" > /dev/null 2>&1
assert_rc 2 "$?" "add-host rejects bad name"
bash "$CTL_INSTALL" add-host app01 -oProxyCommand=x 10.0.0.1 "$HOSTKEY.pub" "$TEST_TMP/pass1" > /dev/null 2>&1
assert_rc 2 "$?" "add-host rejects ssh_target starting with dash"
bash "$CTL_INSTALL" add-host app01 'root@h;x' 10.0.0.1 "$HOSTKEY.pub" "$TEST_TMP/pass1" > /dev/null 2>&1
assert_rc 2 "$?" "add-host rejects ssh_target with bad characters"
bash "$CTL_INSTALL" add-host app01 root@h '10.0.0.1"' "$HOSTKEY.pub" "$TEST_TMP/pass1" > /dev/null 2>&1
assert_rc 2 "$?" "add-host rejects bad client_ip"
bash "$CTL_INSTALL" add-host app01 root@h 10.0.0.1 "$TEST_TMP/nokey.pub" "$TEST_TMP/pass1" > /dev/null 2>&1
assert_rc 2 "$?" "add-host rejects missing pubkey file"
bash "$CTL_INSTALL" add-host app01 root@h 10.0.0.1 "$HOSTKEY.pub" "$TEST_TMP/nopass" > /dev/null 2>&1
assert_rc 2 "$?" "add-host rejects missing passphrase file"
bash "$CTL_INSTALL" bogus > /dev/null 2>&1
assert_rc 2 "$?" "controller rejects unknown subcommand"

test_finish
