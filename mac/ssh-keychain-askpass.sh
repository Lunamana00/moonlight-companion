#!/usr/bin/env bash
set -euo pipefail

service="${WINDOWS_SSH_KEYCHAIN_SERVICE:-com.lunamana.moonlight-companion.ssh-password}"
account="${WINDOWS_SSH_KEYCHAIN_ACCOUNT:-}"
if [[ -z "$account" ]]; then
  exit 1
fi

exec /usr/bin/security find-generic-password -w -s "$service" -a "$account" 2>/dev/null
