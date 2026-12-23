# Load global settings while keeping the connection options supplied for this host.
load_companion_config() {
  local config_path="$1" key
  [[ -f "$config_path" ]] || return 0
  if [[ -n "${MOONLIGHT_COMPANION_TARGET_HOST:-}${WINDOWS_SSH_HOST_OVERRIDE:-}" ]]; then
    for key in WINDOWS_SSH WINDOWS_SSH_HOST_OVERRIDE WINDOWS_SSH_USER WINDOWS_SSH_PORT \
               WINDOWS_SSH_IDENTITY_FILE WINDOWS_SSH_AUTH_METHOD WINDOWS_SSH_BATCH_MODE \
               MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT \
               MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT; do
      # A local copy absorbs assignments in the config and leaves the caller's value intact.
      if declare -p "$key" >/dev/null 2>&1; then local "$key=${!key-}"; fi
    done
  fi
  source "$config_path"
}

# A host-specific forward keeps a file already being packaged bound to the original PC.
companion_transfer_socket() {
  local directory digest
  directory="$(getconf DARWIN_USER_TEMP_DIR)" || return 1
  digest="$(printf '%s' "$1" | /usr/bin/shasum -a 256)" || return 1
  local path="${directory%/}/moonclip-${digest:0:24}.sock"
  [[ -n "$directory" && ${#path} -lt 104 ]] || return 1
  printf '%s\n' "$path"
}
