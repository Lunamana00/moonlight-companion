#!/usr/bin/env bash

apply_system_ssh_target() {
  local target="${WINDOWS_SSH_CONFIG_TARGET:-}"
  [[ -n "$target" ]] || return 0

  WINDOWS_SSH="$target"
  WINDOWS_SSH_FALLBACK_TARGET="$target"
  WINDOWS_SSH_HOST_OVERRIDE=""
  WINDOWS_SSH_PORT=""
  WINDOWS_SSH_IDENTITY_FILE=""
  WINDOWS_SSH_USER=""
  WINDOWS_SSH_AUTH_METHOD="config"
}
