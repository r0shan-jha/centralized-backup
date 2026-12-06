#!/usr/bin/env bash
# Starts sshd in the foreground for a lab container.
set -euo pipefail

mkdir -p /run/sshd
ssh-keygen -A
exec /usr/sbin/sshd -D -e
