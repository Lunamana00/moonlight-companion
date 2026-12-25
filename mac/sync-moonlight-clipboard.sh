#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"

source "${script_dir}/apply-system-ssh-target.sh"
apply_system_ssh_target

ssh_alias_exists() {
  [[ -f "${HOME}/.ssh/config" ]] && awk '
    /^[[:space:]]*Host[[:space:]]/ {
      for (i = 2; i <= NF; i++) {
        if ($i == "moonlight-windows") {
          found = 1
        }
      }
    }
    END { exit found ? 0 : 1 }
  ' "${HOME}/.ssh/config"
}

if [[ -n "${WINDOWS_SSH:-}" ]]; then
  remote="$WINDOWS_SSH"
elif ssh_alias_exists; then
  remote="moonlight-windows"
else
  remote="windows-user@100.x.y.z"
fi

WINDOWS_SSH_PORT="${WINDOWS_SSH_PORT:-}"
WINDOWS_SSH_IDENTITY_FILE="${WINDOWS_SSH_IDENTITY_FILE:-}"
WINDOWS_SSH_USER="${WINDOWS_SSH_USER:-}"
WINDOWS_SSH_AUTH_METHOD="${WINDOWS_SSH_AUTH_METHOD:-config}"
if [[ "$WINDOWS_SSH_AUTH_METHOD" == "unavailable" ]]; then
  echo "SSH configuration / agent authentication is unavailable for this host." >&2
  exit 1
fi
WINDOWS_SSH_BATCH_MODE="${WINDOWS_SSH_BATCH_MODE:-yes}"
if [[ "$WINDOWS_SSH_AUTH_METHOD" == "password" ]]; then
  export SSH_ASKPASS="${SSH_ASKPASS:-${script_dir}/ssh-keychain-askpass.sh}"
  export SSH_ASKPASS_REQUIRE="${SSH_ASKPASS_REQUIRE:-force}"
  export DISPLAY="${DISPLAY:-:0}"
  WINDOWS_SSH_BATCH_MODE="no"
fi

runtime_dir="${MOONLIGHT_CLIPBOARD_RUNTIME_DIR:-${HOME}/Library/Application Support/MoonlightClipboardSync}"
helper="${MOONLIGHT_CLIPBOARD_HELPER:-${runtime_dir}/moonclipctl}"
file_sender="${MOONLIGHT_FILE_SENDER:-${script_dir}/send-files-to-windows.sh}"
interval="${MOONLIGHT_CLIPBOARD_INTERVAL:-0.8}"
windows_interval="${MOONLIGHT_CLIPBOARD_WINDOWS_INTERVAL:-2.0}"
max_bytes="${MOONLIGHT_CLIPBOARD_MAX_BYTES:-52428800}"
helper_timeout_seconds="${MOONLIGHT_CLIPBOARD_HELPER_TIMEOUT_SECONDS:-20}"
windows_fallback_max_failures="${MOONLIGHT_WINDOWS_FALLBACK_MAX_FAILURES:-3}"
log_path="${MOONLIGHT_CLIPBOARD_LOG:-${MOONLIGHT_COMPANION_LOG_DIR:-${HOME}/Library/Logs/Moonlight Companion}/moonlight-clipboard-sync.log}"
tcp_enabled="${MOONLIGHT_CLIPBOARD_TCP_ENABLED:-${MOONLIGHT_CLIPBOARD_TCP:-yes}}"
tcp_helper="${MOONLIGHT_CLIPBOARD_TCP_HELPER:-${runtime_dir}/mooncliptcp}"
tcp_send_host="${MOONLIGHT_CLIPBOARD_TCP_SEND_HOST:-127.0.0.1}"
tcp_send_port="${MOONLIGHT_CLIPBOARD_TCP_SEND_PORT:-47331}"
tcp_destination=(send "$tcp_send_host" "$tcp_send_port")
if [[ -n "${MOONLIGHT_COMPANION_TARGET_HOST:-}" ]]; then
  tcp_destination=(send-socket "${MOONLIGHT_CLIPBOARD_TCP_SOCKET:-}")
fi
tcp_state="${MOONLIGHT_CLIPBOARD_TCP_STATE:-${runtime_dir}/clipboard-tcp-windows-state.txt}"
mac_ignore_state="${MOONLIGHT_CLIPBOARD_MAC_IGNORE_STATE:-${runtime_dir}/clipboard-mac-ignore-state.txt}"
mac_suspend_state="${MOONLIGHT_CLIPBOARD_MAC_SUSPEND_STATE:-${runtime_dir}/clipboard-mac-suspend-state.txt}"
transfer_quiet_state="${MOONLIGHT_TRANSFER_QUIET_STATE:-${runtime_dir}/transfer-quiet-state.txt}"
tcp_receive_lock="${tcp_state}.lock"
transfer_notify="${MOONLIGHT_TRANSFER_NOTIFY:-yes}"
transfer_notification_log="${MOONLIGHT_TRANSFER_NOTIFICATION_LOG:-}"
transfer_reveal_mac_dir="${MOONLIGHT_TRANSFER_REVEAL_MAC_DIR:-no}"
transfer_oversize_direct="${MOONLIGHT_TRANSFER_OVERSIZE_DIRECT:-yes}"
transfer_mac_dir="${MOONLIGHT_TRANSFER_MAC_DIR:-${HOME}/Downloads/Moonlight Companion}"
latest_windows_receive_state="${MOONLIGHT_LATEST_WINDOWS_RECEIVE_STATE:-${HOME}/Library/Application Support/MoonlightCompanion/latest-windows-receive-state.txt}"
mac_file_clipboard_failure_state="${MOONLIGHT_MAC_FILE_CLIPBOARD_FAILURE_STATE:-${HOME}/Library/Application Support/MoonlightCompanion/mac-file-clipboard-failure-state.txt}"
windows_file_clipboard_failure_state="${MOONLIGHT_WINDOWS_FILE_CLIPBOARD_FAILURE_STATE:-${HOME}/Library/Application Support/MoonlightCompanion/windows-file-clipboard-failure-state.txt}"

remote_dir=".moonlight-clipboard-sync"
remote_mac_zip="${remote_dir}/mac-to-windows.zip"
remote_mac_tmp="${remote_dir}/mac-to-windows.zip.tmp"
remote_windows_zip="${remote_dir}/windows-to-mac.zip"
remote_windows_file_clipboard_failure_state="${remote_dir}/windows-file-clipboard-failure-state.txt"

ssh_opts=(
  -q
  -o "BatchMode=${WINDOWS_SSH_BATCH_MODE}"
  -o ConnectTimeout=5
  -o LogLevel=ERROR
  -o ServerAliveInterval=15
  -o ServerAliveCountMax=2
  -o StrictHostKeyChecking=accept-new
)
if [[ -n "$WINDOWS_SSH_PORT" ]]; then ssh_opts+=(-o "Port=$WINDOWS_SSH_PORT"); fi
if [[ -n "$WINDOWS_SSH_IDENTITY_FILE" ]]; then ssh_opts+=(-i "$WINDOWS_SSH_IDENTITY_FILE"); fi
if [[ -n "$WINDOWS_SSH_USER" ]]; then ssh_opts+=(-o "User=$WINDOWS_SSH_USER"); fi
if [[ "$WINDOWS_SSH_AUTH_METHOD" == "password" ]]; then
  ssh_opts+=(-o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no)
fi
if [[ -n "${WINDOWS_SSH_HOST_OVERRIDE:-}" ]]; then
  ssh_opts+=(-o "HostName=${WINDOWS_SSH_HOST_OVERRIDE}")
fi

scp_opts=("${ssh_opts[@]}")

mkdir -p "$(dirname "$log_path")" "$runtime_dir"

log() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$log_path"
}

exec 2> >(while IFS= read -r line; do
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$line" >> "$log_path"
done)

normalize_yes_no() {
  case "${1:-}" in
    1|[Yy]|[Yy][Ee][Ss]|[Tt][Rr][Uu][Ee]|[Oo][Nn])
      printf 'yes\n'
      ;;
    *)
      printf 'no\n'
      ;;
  esac
}

normalize_positive_int() {
  local value="$1"
  local fallback="$2"
  if [[ "$value" =~ ^[0-9]+$ && "$value" -gt 0 ]]; then
    printf '%s\n' "$value"
  else
    printf '%s\n' "$fallback"
  fi
}

cleanup_stale_sync_tmp_dirs() {
  local root
  root="${TMPDIR:-/tmp}"
  [[ -d "$root" ]] || return 0

  find "$root" -maxdepth 1 -type d -name 'moonlight-clipboard-sync.*' -mmin +360 -exec rm -rf {} + 2>/dev/null || true
}

payload_value() {
  local key="$1"
  local path="$2"
  awk -F= -v key="$key" '$1 == key {print substr($0, length(key) + 2); exit}' "$path"
}

payload_id() {
  payload_value id "$1"
}

payload_kind() {
  payload_value kind "$1"
}

payload_bytes() {
  payload_value bytes "$1"
}

payload_files() {
  payload_value files "$1"
}

decode_state_b64() {
  local encoded="$1"
  [[ -n "$encoded" ]] || return 0
  printf '%s' "$encoded" | /usr/bin/base64 -D 2>/dev/null || true
}

base64_state_value() {
  /usr/bin/base64 | tr -d '\n'
}

state_text_value() {
  local state="$1"
  local key="$2"
  printf '%s\n' "$state" | awk -F= -v key="$key" '$1 == key {value = substr($0, length(key) + 2); sub(/\r$/, "", value); print value; exit}'
}

payload_state_value() {
  local key="$1"
  local path="$2"
  local encoded value
  encoded="$(payload_value "${key}_b64" "$path")"
  if [[ -n "$encoded" ]]; then
    value="$(decode_state_b64 "$encoded")"
    if [[ -n "$value" ]]; then
      printf '%s\n' "$value"
      return 0
    fi
  fi
  payload_value "$key" "$path"
}

payload_file_paths() {
  local path="$1"
  local count index value
  count="$(payload_value file_paths "$path")"
  if [[ "$count" =~ ^[0-9]+$ ]]; then
    for ((index = 1; index <= count; index++)); do
      value="$(payload_state_value "file_path_${index}" "$path")"
      [[ -n "$value" ]] && printf '%s\n' "$value"
    done
    return 0
  fi

  awk -F= '$1 ~ /^file_path_[0-9]+$/ {print substr($0, index($0, "=") + 1)}' "$path"
}

payload_manifest_file_names() {
  local path="$1"
  local count index value
  count="$(payload_value file_paths "$path")"
  [[ "$count" =~ ^[0-9]+$ ]] || count="$(payload_value files "$path")"
  if [[ "$count" =~ ^[0-9]+$ ]]; then
    for ((index = 1; index <= count; index++)); do
      value="$(payload_state_value "file_name_${index}" "$path")"
      [[ -n "$value" ]] && printf '%s\n' "$value"
    done
    return 0
  fi

  awk -F= '$1 ~ /^file_name_[0-9]+$/ {print substr($0, index($0, "=") + 1)}' "$path"
}

payload_file_names() {
  local path name
  if payload_manifest_file_names "$1" | grep -q .; then
    payload_manifest_file_names "$1"
    return 0
  fi

  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    name="$(basename "$path")"
    [[ -n "$name" ]] || name="file"
    printf '%s\n' "$name"
  done < <(payload_file_paths "$1")
}

format_bytes() {
  local bytes="${1:-0}"
  awk -v bytes="$bytes" '
    BEGIN {
      if (bytes < 1024) {
        printf "%d bytes", bytes
      } else if (bytes < 1048576) {
        printf "%.1f KB", bytes / 1024
      } else if (bytes < 1073741824) {
        printf "%.1f MB", bytes / 1048576
      } else {
        printf "%.1f GB", bytes / 1073741824
      }
    }
  '
}

summarize_names() {
  local names=("$@")
  local count="${#names[@]}"
  if (( count == 0 )); then
    printf 'files'
  elif (( count == 1 )); then
    printf '%s' "${names[0]}"
  elif (( count == 2 )); then
    printf '%s, %s' "${names[0]}" "${names[1]}"
  else
    printf '%s, %s, +%d more' "${names[0]}" "${names[1]}" "$((count - 2))"
  fi
}

received_file_detail() {
  local meta_path="$1"
  local count item_text size_text names_text name
  local file_names=()
  count="$(payload_files "$meta_path")"
  if [[ "$count" == "1" ]]; then
    item_text="1 item"
  else
    item_text="${count:-1} items"
  fi
  size_text="$(format_bytes "$(payload_bytes "$meta_path")")"
  while IFS= read -r name; do
    file_names+=("$name")
  done < <(payload_file_names "$meta_path")
  names_text="$(summarize_names "${file_names[@]}")"
  printf '%s (%s): %s' "$item_text" "$size_text" "$names_text"
}

file_hash() {
  shasum -a 256 "$1" | awk '{print $1}'
}

state_value() {
  local key="$1"
  local path="$2"
  payload_value "$key" "$path"
}

write_windows_receive_state() {
  local meta_path="$1"
  local archive_hash="$2"
  local normalized_id="$3"
  local state_dir tmp_path
  state_dir="$(dirname "$tcp_state")"
  tmp_path="${tcp_state}.tmp"
  mkdir -p "$state_dir" 2>/dev/null || return 0
  {
    printf 'archive_hash=%s\n' "$archive_hash"
    printf 'bytes=%s\n' "$(payload_bytes "$meta_path")"
    printf 'kind=%s\n' "$(payload_kind "$meta_path")"
    printf 'normalized_id=%s\n' "$normalized_id"
    printf 'windows_id=%s\n' "$(payload_id "$meta_path")"
    awk -F= '$1 == "files" || $1 == "file_paths" || $1 ~ /^file_path_[0-9]+(_b64)?$/ || $1 ~ /^file_name_[0-9]+(_b64)?$/ { print }' "$meta_path"
  } > "$tmp_path" 2>/dev/null && mv "$tmp_path" "$tcp_state" 2>/dev/null || rm -f "$tmp_path"
}

write_latest_windows_receive_state_from_ack() {
  local meta_path="$1"
  local ack_state="$2"
  local ack_id ack_kind ack_bytes imported_paths imported_names_b64
  local state_dir tmp_path index encoded_path imported_path

  [[ -n "$ack_state" ]] || return 0
  ack_id="$(state_text_value "$ack_state" id)"
  ack_kind="$(state_text_value "$ack_state" kind)"
  ack_bytes="$(state_text_value "$ack_state" bytes)"
  imported_paths="$(state_text_value "$ack_state" imported_paths)"
  [[ -n "$ack_id" && "$ack_kind" == "files" && "$imported_paths" =~ ^[0-9]+$ && "$imported_paths" -gt 0 ]] || return 0

  imported_names_b64="$(state_text_value "$ack_state" imported_names_b64)"
  state_dir="$(dirname "$latest_windows_receive_state")"
  tmp_path="${latest_windows_receive_state}.tmp"
  mkdir -p "$state_dir" 2>/dev/null || return 0
  {
    printf 'bytes=%s\n' "${ack_bytes:-$(payload_bytes "$meta_path")}"
    printf 'clipboard_ready=yes\n'
    printf 'confirmation=tcp-ack\n'
    printf 'id=%s\n' "$ack_id"
    printf 'imported_names_b64=%s\n' "$imported_names_b64"
    printf 'imported_paths=%s\n' "$imported_paths"
    printf 'kind=files\n'
    printf 'transport=tcp\n'
    for ((index = 1; index <= imported_paths; index++)); do
      encoded_path="$(state_text_value "$ack_state" "imported_path_${index}_b64")"
      imported_path=""
      if [[ -n "$encoded_path" ]]; then
        imported_path="$(decode_state_b64 "$encoded_path")"
      else
        imported_path="$(state_text_value "$ack_state" "imported_path_${index}")"
        [[ -n "$imported_path" ]] && encoded_path="$(printf '%s' "$imported_path" | base64_state_value)"
      fi
      if [[ -n "$imported_path" ]]; then
        printf 'imported_path_%s=%s\n' "$index" "$imported_path"
        printf 'imported_path_%s_b64=%s\n' "$index" "$encoded_path"
      fi
    done
  } > "$tmp_path" 2>/dev/null && mv "$tmp_path" "$latest_windows_receive_state" 2>/dev/null || rm -f "$tmp_path"
}

write_latest_windows_receive_state_from_transfer_result() {
  local state_path="$1"
  local state state_id state_kind confirmation imported_paths state_dir tmp_path

  [[ -f "$state_path" ]] || return 0
  state="$(cat "$state_path")"
  state_id="$(state_text_value "$state" id)"
  state_kind="$(state_text_value "$state" kind)"
  confirmation="$(state_text_value "$state" confirmation)"
  imported_paths="$(state_text_value "$state" imported_paths)"
  [[ -n "$state_id" && "$state_kind" == "files" && -n "$confirmation" && "$confirmation" != "pending" &&
     "$imported_paths" =~ ^[0-9]+$ && "$imported_paths" -gt 0 ]] || return 0

  state_dir="$(dirname "$latest_windows_receive_state")"
  tmp_path="${latest_windows_receive_state}.tmp"
  mkdir -p "$state_dir" 2>/dev/null || return 0
  cp "$state_path" "$tmp_path" 2>/dev/null && mv "$tmp_path" "$latest_windows_receive_state" 2>/dev/null || rm -f "$tmp_path"
}

run_latest_windows_receive_ack_state_self_test() {
  local self_test_dir self_test_state meta_path expected_path expected_path_b64 ack_state actual_path actual_path_b64
  self_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/moonlight-sync-latest-windows.XXXXXX")"
  self_test_state="${self_test_dir}/latest-windows-receive-state.txt"
  meta_path="${self_test_dir}/meta.txt"
  expected_path='C:\Users\Test User\Downloads\Moonlight Companion\background clipboard file.txt'
  expected_path_b64="$(printf '%s' "$expected_path" | base64_state_value)"
  cat > "$meta_path" <<META
id=files:self-test
kind=files
bytes=1
files=1
META
  ack_state="$(
    printf 'id=files:self-test\n'
    printf 'kind=files\n'
    printf 'bytes=1\n'
    printf 'files=1\n'
    printf 'imported_paths=1\n'
    printf 'imported_path_1_b64=%s\n' "$expected_path_b64"
    printf 'imported_names_b64=YmFja2dyb3VuZCBjbGlwYm9hcmQgZmlsZS50eHQ=\n'
  )"

  latest_windows_receive_state="$self_test_state"
  write_latest_windows_receive_state_from_ack "$meta_path" "$ack_state"
  actual_path="$(state_text_value "$(cat "$self_test_state")" imported_path_1)"
  actual_path_b64="$(state_text_value "$(cat "$self_test_state")" imported_path_1_b64)"
  rm -rf "$self_test_dir"

  if [[ "$actual_path" != "$expected_path" || "$actual_path_b64" != "$expected_path_b64" ]]; then
    echo "latest Windows receive ACK state self-test failed" >&2
    return 1
  fi

  echo "latest_windows_ack_state=ok"
}

send_oversized_files_direct_to_windows() {
  local meta_path="$1"
  local state_path output
  local source_paths=()
  local file_path

  [[ "$(normalize_yes_no "$transfer_oversize_direct")" == "yes" ]] || return 2
  [[ -x "$file_sender" ]] || {
    log "skip Mac -> Windows files ($(payload_bytes "$meta_path")B); missing direct sender: $file_sender"
    return 2
  }

  while IFS= read -r file_path || [[ -n "$file_path" ]]; do
    [[ -n "$file_path" ]] && source_paths+=("$file_path")
  done < <(payload_file_paths "$meta_path")
  ((${#source_paths[@]} > 0)) || {
    log "skip Mac -> Windows files ($(payload_bytes "$meta_path")B); no source paths for direct transfer"
    return 2
  }

  state_path="${tmp_dir}/mac-to-windows-direct-state.txt"
  rm -f "$state_path" "${state_path}.tmp"
  if output="$(
    MOONLIGHT_TRANSFER_RESULT_STATE="$state_path" \
      MOONLIGHT_TRANSFER_PROGRESS_EVENTS=no \
      MOONLIGHT_TRANSFER_MODE=clipboard \
      "$file_sender" "${source_paths[@]}" 2>&1
  )"; then
    write_latest_windows_receive_state_from_transfer_result "$state_path"
    log "Mac -> Windows files ($(payload_bytes "$meta_path")B) via ssh-direct; direct receive-folder copy"
    [[ -n "$output" ]] && log "$output"
    return 0
  fi

  log "Mac -> Windows oversized file clipboard direct transfer failed"
  [[ -n "$output" ]] && log "$output"
  return 1
}

run_oversized_direct_retry_self_test() {
  local self_test_dir self_test_state fake_sender meta_path source_path source_path_b64 actual_path status
  self_test_dir="$(mktemp -d "${TMPDIR:-/tmp}/moonlight-sync-direct-retry.XXXXXX")"
  self_test_state="${self_test_dir}/latest-windows-receive-state.txt"
  fake_sender="${self_test_dir}/fake-send-files-to-windows.sh"
  meta_path="${self_test_dir}/meta.txt"
  source_path="${self_test_dir}/oversized clipboard file.txt"
  source_path_b64="$(printf '%s' "$source_path" | base64_state_value)"
  tmp_dir="$self_test_dir"
  latest_windows_receive_state="$self_test_state"
  file_sender="$fake_sender"
  transfer_oversize_direct="yes"
  printf 'oversized retry self-test\n' > "$source_path"
  cat > "$meta_path" <<META
id=files:oversized-direct-retry-self-test
kind=files
bytes=2
files=1
file_paths=1
file_path_1=${source_path}
file_path_1_b64=${source_path_b64}
file_name_1=oversized clipboard file.txt
META
  cat > "$fake_sender" <<'FAKESENDER'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${MOONLIGHT_FAKE_SENDER_FAIL:-no}" == "yes" ]]; then
  echo "fake direct sender failed" >&2
  exit 23
fi
state_path="${MOONLIGHT_TRANSFER_RESULT_STATE:?}"
source_path="${1:?}"
source_name="$(basename "$source_path")"
imported_path="C:\\Moonlight Companion\\${source_name}"
imported_path_b64="$(printf '%s' "$imported_path" | /usr/bin/base64 | tr -d '\n')"
{
  printf 'id=files:oversized-direct-retry-self-test\n'
  printf 'kind=files\n'
  printf 'bytes=2\n'
  printf 'transport=ssh-direct\n'
  printf 'confirmation=direct-ssh\n'
  printf 'imported_paths=1\n'
  printf 'imported_names_b64=b3ZlcnNpemVkIGNsaXBib2FyZCBmaWxlLnR4dA==\n'
  printf 'clipboard_ready=no\n'
  printf 'imported_path_1=%s\n' "$imported_path"
  printf 'imported_path_1_b64=%s\n' "$imported_path_b64"
} > "$state_path"
echo "fake direct sender ok"
FAKESENDER
  chmod 700 "$fake_sender"

  export MOONLIGHT_FAKE_SENDER_FAIL=yes
  status=0
  if send_oversized_files_direct_to_windows "$meta_path"; then
    unset MOONLIGHT_FAKE_SENDER_FAIL
    rm -rf "$self_test_dir"
    echo "oversized direct retry self-test unexpectedly succeeded" >&2
    return 1
  else
    status=$?
  fi
  unset MOONLIGHT_FAKE_SENDER_FAIL
  if [[ "$status" != "1" || -f "$self_test_state" ]]; then
    rm -rf "$self_test_dir"
    echo "oversized direct retry self-test did not preserve retryable failure" >&2
    return 1
  fi

  if ! send_oversized_files_direct_to_windows "$meta_path"; then
    rm -rf "$self_test_dir"
    echo "oversized direct retry self-test did not recover on retry" >&2
    return 1
  fi
  actual_path="$(state_text_value "$(cat "$self_test_state")" imported_path_1)"
  if [[ "$(state_text_value "$(cat "$self_test_state")" confirmation)" != "direct-ssh" ||
        "$(state_text_value "$(cat "$self_test_state")" clipboard_ready)" != "no" ||
        "$actual_path" != "C:\\Moonlight Companion\\oversized clipboard file.txt" ]]; then
    [[ -f "$self_test_state" ]] && cat "$self_test_state" >&2
    rm -rf "$self_test_dir"
    echo "oversized direct retry self-test wrote incomplete latest state" >&2
    return 1
  fi

  rm -rf "$self_test_dir"
  echo "oversized_direct_retry=ok"
}

dir_size_bytes() {
  du -sk "$1" | awk '{print $1 * 1024}'
}

zip_payload() {
  local payload_dir="$1"
  local zip_path="$2"
  rm -f "$zip_path"
  (
    cd "$payload_dir"
    /usr/bin/zip -qry "$zip_path" .
  )
}

unzip_payload() {
  local zip_path="$1"
  local dest_dir="$2"
  rm -rf "$dest_dir"
  mkdir -p "$dest_dir"
  /usr/bin/ditto -x -k --noqtn "$zip_path" "$dest_dir"
}

cleanup_remote_mac_tmp() {
  ssh "${ssh_opts[@]}" "$remote" \
    "powershell.exe -NoProfile -NonInteractive -Command \"Remove-Item -LiteralPath '${remote_mac_tmp}' -Force -ErrorAction SilentlyContinue\"" >/dev/null 2>&1 || true
}

upload_to_windows() {
  local zip_path="$1"
  upload_transport="ssh"
  tcp_ack_state=""
  if [[ "$tcp_enabled" == "yes" && -x "$tcp_helper" ]]; then
    local output
    if output="$("$tcp_helper" "${tcp_destination[@]}" "$zip_path" 2>/dev/null)"; then
      tcp_ack_state="$output"
      upload_transport="tcp"
      return 0
    fi
    log "Mac -> Windows TCP unavailable; falling back to SSH payload"
  fi

  cleanup_remote_mac_tmp
  if ! scp "${scp_opts[@]}" "$zip_path" "${remote}:${remote_mac_tmp}" >/dev/null; then
    cleanup_remote_mac_tmp
    return 1
  fi
  if ! ssh "${ssh_opts[@]}" "$remote" "powershell.exe -NoProfile -NonInteractive -Command \"Move-Item -LiteralPath '${remote_mac_tmp}' -Destination '${remote_mac_zip}' -Force\""; then
    cleanup_remote_mac_tmp
    return 1
  fi
}

download_from_windows() {
  local zip_path="$1"
  scp "${scp_opts[@]}" "${remote}:${remote_windows_zip}" "$zip_path" >/dev/null
}

remove_downloaded_windows_zip() {
  local expected_hash="$1"
  [[ "$expected_hash" =~ ^[0-9a-fA-F]{64}$ ]] || return 0

  local script encoded
  script="\$ErrorActionPreference = 'SilentlyContinue'; \$path = Join-Path (Join-Path \$env:USERPROFILE '.moonlight-clipboard-sync') 'windows-to-mac.zip'; if (Test-Path -LiteralPath \$path) { \$hash = (Get-FileHash -LiteralPath \$path -Algorithm SHA256).Hash.ToLowerInvariant(); if (\$hash -eq '${expected_hash}') { Remove-Item -LiteralPath \$path -Force } }"
  encoded="$(printf '%s' "$script" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n')"
  ssh "${ssh_opts[@]}" "$remote" \
    "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ${encoded}" >/dev/null 2>&1 || true
}

require_ready() {
  if [[ ! -x "$helper" ]]; then
    log "missing helper: $helper"
    exit 1
  fi

  if ! ssh "${ssh_opts[@]}" "$remote" "powershell.exe -NoProfile -NonInteractive -Command \"New-Item -ItemType Directory -Force -Path '${remote_dir}' | Out-Null\"" >/dev/null 2>&1; then
    log "passwordless SSH to ${remote} failed; run Setup Moonlight Clipboard SSH.app"
    exit 1
  fi
}

read_tcp_state() {
  [[ "$tcp_enabled" == "yes" ]] || return 0
  [[ -f "$tcp_state" ]] || return 0

  local state_hash archive_hash win_id normalized_id
  state_hash="$(file_hash "$tcp_state" 2>/dev/null || true)"
  [[ -n "$state_hash" && "$state_hash" != "$last_tcp_state_hash" ]] || return 0

  win_id="$(state_value "windows_id" "$tcp_state")"
  [[ -n "$win_id" ]] || return 0

  archive_hash="$(state_value "archive_hash" "$tcp_state")"
  normalized_id="$(state_value "normalized_id" "$tcp_state")"
  last_tcp_state_hash="$state_hash"
  if [[ -n "$archive_hash" ]]; then
    last_windows_archive_hash="$archive_hash"
  fi
  last_windows_id="$win_id"
  if [[ -n "$normalized_id" ]]; then
    last_mac_id="$normalized_id"
  else
    last_mac_id="$win_id"
  fi
  return 0
}

consume_mac_ignore_id() {
  local mac_id="$1"
  [[ -n "$mac_id" && -f "$mac_ignore_state" ]] || return 1

  local now ignore_mtime ignore_id
  now="$(date +%s)"
  ignore_mtime="$(stat -f "%m" "$mac_ignore_state" 2>/dev/null || printf '0')"
  if (( now - ignore_mtime > 60 )); then
    rm -f "$mac_ignore_state"
    return 1
  fi

  ignore_id="$(state_value "id" "$mac_ignore_state")"
  [[ -n "$ignore_id" && "$mac_id" == "$ignore_id" ]] || return 1
  rm -f "$mac_ignore_state"
  return 0
}

mac_clipboard_sync_suspended() {
  [[ -f "$mac_suspend_state" ]] || return 1

  local now suspend_mtime
  now="$(date +%s)"
  suspend_mtime="$(stat -f "%m" "$mac_suspend_state" 2>/dev/null || printf '0')"
  if (( now - suspend_mtime > 600 )); then
    rm -f "$mac_suspend_state"
    return 1
  fi

  return 0
}

transfer_ui_quiet() {
  [[ -f "$transfer_quiet_state" ]] || return 1

  local now mtime pid
  now="$(date +%s)"
  mtime="$(stat -f "%m" "$transfer_quiet_state" 2>/dev/null || printf '0')"
  (( now - mtime < 600 )) || return 1

  pid="$(awk -F= '$1 == "pid" {print $2; exit}' "$transfer_quiet_state" 2>/dev/null || true)"
  if [[ -n "$pid" && "$pid" =~ ^[0-9]+$ ]] && ! kill -0 "$pid" 2>/dev/null; then
    return 1
  fi

  return 0
}

tcp_receive_in_progress() {
  [[ "$tcp_enabled" == "yes" && -f "$tcp_receive_lock" ]] || return 1

  local now lock_mtime
  now="$(date +%s)"
  lock_mtime="$(stat -f "%m" "$tcp_receive_lock" 2>/dev/null || printf '0')"
  (( now - lock_mtime < 15 ))
}

display_macos_notification() {
  local subtitle="$1"
  local body="$2"

  [[ "$(normalize_yes_no "$transfer_notify")" == "yes" ]] || return 0

  if [[ -n "$transfer_notification_log" ]]; then
    mkdir -p "$(dirname "$transfer_notification_log")"
    {
      printf 'subtitle_b64=%s\n' "$(printf '%s' "$subtitle" | base64_state_value)"
      printf 'body_b64=%s\n' "$(printf '%s' "$body" | base64_state_value)"
      printf '\n'
    } >> "$transfer_notification_log"
    return 0
  fi

  /usr/bin/osascript -e '
on run argv
  display notification (item 2 of argv) with title "Moonlight Companion" subtitle (item 1 of argv)
end run
' "$subtitle" "$body" >/dev/null 2>&1 || true
}

sync_windows_file_clipboard_failure_state() {
  local state_dir tmp_state new_hash old_hash
  state_dir="$(dirname "$windows_file_clipboard_failure_state")"
  mkdir -p "$state_dir" 2>/dev/null || return 0
  tmp_state="${windows_file_clipboard_failure_state}.tmp"

  if scp "${scp_opts[@]}" "${remote}:${remote_windows_file_clipboard_failure_state}" "$tmp_state" >/dev/null 2>&1; then
    new_hash="$(file_hash "$tmp_state" 2>/dev/null || true)"
    old_hash="$(file_hash "$windows_file_clipboard_failure_state" 2>/dev/null || true)"
    if [[ -n "$new_hash" && "$new_hash" != "$old_hash" ]]; then
      mv "$tmp_state" "$windows_file_clipboard_failure_state"
      notify_windows_file_clipboard_failure "$windows_file_clipboard_failure_state"
    else
      rm -f "$tmp_state"
    fi
  else
    rm -f "$tmp_state" "$windows_file_clipboard_failure_state"
  fi
}

notify_windows_files_received() {
  local meta_path="$1"
  local kind detail reveal_enabled notification_body
  local -a reveal_paths

  kind="$(payload_kind "$meta_path")"
  [[ "$kind" == "files" ]] || return 0
  transfer_ui_quiet && return 0

  detail="$(received_file_detail "$meta_path")"
  reveal_enabled="$(normalize_yes_no "$transfer_reveal_mac_dir")"
  if [[ "$reveal_enabled" == "yes" ]]; then
    notification_body="Received ${detail} from Windows. Finder will reveal the new file(s). They are also on the Mac clipboard."
  else
    notification_body="Received ${detail} from Windows. Paste in Finder or open the Mac receive folder."
  fi

  display_macos_notification "Files received from Windows" "$notification_body"

  if [[ "$reveal_enabled" == "yes" ]]; then
    reveal_paths=()
    while IFS= read -r file_path; do
      [[ -n "$file_path" ]] || continue
      reveal_paths+=("$file_path")
    done < <(payload_file_paths "$meta_path")

    if ((${#reveal_paths[@]} > 0)); then
      /usr/bin/open -R "${reveal_paths[@]}" >/dev/null 2>&1 || /usr/bin/open "$transfer_mac_dir" >/dev/null 2>&1 || true
    else
      /usr/bin/open "$transfer_mac_dir" >/dev/null 2>&1 || true
    fi
  fi
}

notify_mac_file_clipboard_failure() {
  local message="$1"
  transfer_ui_quiet && return 0
  display_macos_notification "Mac file clipboard was not sent" "$message"
}

notify_windows_file_clipboard_failure() {
  local state_path="$1"
  local message
  transfer_ui_quiet && return 0
  message="$(payload_state_value message "$state_path")"
  [[ -n "$message" ]] || return 0
  display_macos_notification "Windows file clipboard was not received" "$message"
}

run_helper() {
  local output_path="$1"
  shift

  local err_path timeout_path pid watchdog status
  err_path="${output_path}.err"
  timeout_path="${output_path}.timeout"
  rm -f "$output_path" "$err_path" "$timeout_path"

  "$helper" "$@" > "$output_path" 2> "$err_path" &
  pid="$!"

  (
    sleep "$helper_timeout_seconds"
    if kill -0 "$pid" 2>/dev/null; then
      printf 'timed out\n' > "$timeout_path"
      kill -TERM "$pid" 2>/dev/null || true
      sleep 1
      kill -KILL "$pid" 2>/dev/null || true
    fi
  ) &
  watchdog="$!"

  set +e
  wait "$pid" 2>/dev/null
  status="$?"
  set -e

  kill "$watchdog" 2>/dev/null || true
  wait "$watchdog" 2>/dev/null || true

  if [[ -f "$timeout_path" ]]; then
    log "helper timed out after ${helper_timeout_seconds}s: $*"
    return 124
  fi

  return "$status"
}

helper_error_text() {
  local output_path="$1"
  local err_path="${output_path}.err"
  [[ -f "$err_path" ]] || return 0
  tr '\r' '\n' < "$err_path" |
    awk 'NF {
      sub(/^[[:space:]]+/, "")
      sub(/[[:space:]]+$/, "")
      print
      exit
    }'
}

write_mac_file_clipboard_failure_state() {
  local message="$1"
  local state_dir tmp_state
  state_dir="$(dirname "$mac_file_clipboard_failure_state")"
  mkdir -p "$state_dir"
  tmp_state="${mac_file_clipboard_failure_state}.tmp"
  {
    printf 'status=stale-mac-file-clipboard\n'
    printf 'message=%s\n' "$message"
    printf 'message_b64=%s\n' "$(printf '%s' "$message" | base64_state_value)"
    printf 'updated_at=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  } > "$tmp_state"
  mv "$tmp_state" "$mac_file_clipboard_failure_state"
}

clear_mac_file_clipboard_failure_state() {
  rm -f "$mac_file_clipboard_failure_state" "${mac_file_clipboard_failure_state}.tmp"
}

log_mac_export_failure_if_needed() {
  local output_path="$1"
  local mac_export_error message
  mac_export_error="$(helper_error_text "$output_path")"
  if [[ "$mac_export_error" == file-drop-unavailable:* ]]; then
    message="${mac_export_error#file-drop-unavailable: }"
    if [[ "$mac_export_error" != "$last_mac_export_failure" ]]; then
      log "skip Mac -> Windows file clipboard; $message"
      write_mac_file_clipboard_failure_state "$message"
      notify_mac_file_clipboard_failure "$message"
    fi
    last_mac_export_failure="$mac_export_error"
    return 0
  fi

  last_mac_export_failure=""
  clear_mac_file_clipboard_failure_state
  return 1
}

tcp_enabled="$(normalize_yes_no "$tcp_enabled")"
helper_timeout_seconds="$(normalize_positive_int "$helper_timeout_seconds" 20)"
windows_fallback_max_failures="$(normalize_positive_int "$windows_fallback_max_failures" 3)"

cleanup_stale_sync_tmp_dirs
if [[ "$(normalize_yes_no "${MOONLIGHT_CLIPBOARD_SYNC_CLEANUP_ONLY:-no}")" == "yes" ]]; then
  exit 0
fi

if [[ "$(normalize_yes_no "${MOONLIGHT_CLIPBOARD_SYNC_HELPER_TIMEOUT_SELF_TEST:-no}")" == "yes" ]]; then
  test_dir="$(mktemp -d "${TMPDIR:-/tmp}/moonlight-helper-timeout.XXXXXX")"
  trap 'rm -rf "$test_dir"' EXIT
  helper="/bin/sleep"
  helper_timeout_seconds=1
  if run_helper "${test_dir}/helper.out" 5; then
    echo "helper timeout self-test unexpectedly succeeded" >&2
    exit 1
  fi
  if [[ ! -f "${test_dir}/helper.out.timeout" ]]; then
    echo "helper timeout self-test did not write the timeout marker" >&2
    exit 1
  fi
  exit 0
fi

if [[ "$(normalize_yes_no "${MOONLIGHT_CLIPBOARD_SYNC_ACK_STATE_SELF_TEST:-no}")" == "yes" ]]; then
  run_latest_windows_receive_ack_state_self_test
  exit $?
fi

if [[ "$(normalize_yes_no "${MOONLIGHT_CLIPBOARD_SYNC_OVERSIZE_DIRECT_RETRY_SELF_TEST:-no}")" == "yes" ]]; then
  run_oversized_direct_retry_self_test
  exit $?
fi

if [[ "$(normalize_yes_no "${MOONLIGHT_CLIPBOARD_SYNC_MAC_EXPORT_FAILURE_LOG_SELF_TEST:-no}")" == "yes" ]]; then
  test_dir="$(mktemp -d "${TMPDIR:-/tmp}/moonlight-mac-export-failure-log.XXXXXX")"
  trap 'rm -rf "$test_dir"' EXIT
  log_path="${test_dir}/sync.log"
  transfer_notify="yes"
  transfer_notification_log="${test_dir}/notifications.txt"
  mac_file_clipboard_failure_state="${test_dir}/failure-state.txt"
  last_mac_export_failure=""
  transfer_notify="no"
  notify_mac_file_clipboard_failure "disabled notification should stay quiet"
  if [[ -e "$transfer_notification_log" ]]; then
    echo "Mac export failure log self-test recorded a notification while notifications were disabled." >&2
    cat "$transfer_notification_log" >&2
    exit 1
  fi
  transfer_notify="yes"
  printf 'file-drop-unavailable: source path is missing: /tmp/missing-file\n' > "${test_dir}/mac-meta.txt.err"
  log_mac_export_failure_if_needed "${test_dir}/mac-meta.txt" || {
    echo "Mac export failure log self-test did not recognize file-drop-unavailable." >&2
    exit 1
  }
  log_mac_export_failure_if_needed "${test_dir}/mac-meta.txt" || {
    echo "Mac export failure log self-test did not keep file-drop-unavailable state." >&2
    exit 1
  }
  if [[ "$(grep -Fc 'skip Mac -> Windows file clipboard; source path is missing: /tmp/missing-file' "$log_path")" != "1" ]]; then
    echo "Mac export failure log self-test did not log the stale file clipboard once." >&2
    cat "$log_path" >&2
    exit 1
  fi
  if [[ "$(payload_value status "$mac_file_clipboard_failure_state")" != "stale-mac-file-clipboard" ||
        "$(decode_state_b64 "$(payload_value message_b64 "$mac_file_clipboard_failure_state")")" != "source path is missing: /tmp/missing-file" ]]; then
    echo "Mac export failure log self-test did not write a decodable failure state." >&2
    cat "$mac_file_clipboard_failure_state" >&2
    exit 1
  fi
  if [[ "$(grep -Fc 'subtitle_b64=' "$transfer_notification_log")" != "1" ||
        "$(decode_state_b64 "$(payload_value subtitle_b64 "$transfer_notification_log")")" != "Mac file clipboard was not sent" ||
        "$(decode_state_b64 "$(payload_value body_b64 "$transfer_notification_log")")" != "source path is missing: /tmp/missing-file" ]]; then
    echo "Mac export failure log self-test did not record one decodable stale-file notification." >&2
    cat "$transfer_notification_log" >&2
    exit 1
  fi
  printf 'unsupported-or-empty-clipboard\n' > "${test_dir}/mac-meta.txt.err"
  if log_mac_export_failure_if_needed "${test_dir}/mac-meta.txt"; then
    echo "Mac export failure log self-test treated unsupported clipboard as a file-drop failure." >&2
    exit 1
  fi
  if [[ -n "$last_mac_export_failure" ]]; then
    echo "Mac export failure log self-test did not clear the previous file-drop failure." >&2
    exit 1
  fi
  if [[ -e "$mac_file_clipboard_failure_state" ]]; then
    echo "Mac export failure log self-test did not clear the failure state." >&2
    cat "$mac_file_clipboard_failure_state" >&2
    exit 1
  fi
  exit 0
fi

tmp_root="${TMPDIR:-/tmp}"
tmp_dir="$(mktemp -d "${tmp_root%/}/moonlight-clipboard-sync.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

mac_payload="${tmp_dir}/mac-payload"
mac_meta="${tmp_dir}/mac-meta.txt"
mac_normalized_payload="${tmp_dir}/mac-normalized-payload"
mac_normalized_meta="${tmp_dir}/mac-normalized-meta.txt"
mac_zip="${tmp_dir}/mac-to-windows.zip"
windows_zip="${tmp_dir}/windows-to-mac.zip"
windows_payload="${runtime_dir}/imported-windows-payload"

last_mac_id=""
last_windows_id=""
last_windows_archive_hash=""
last_windows_failed_archive_hash=""
last_windows_failed_archive_failures=0
last_windows_poll="0"
last_tcp_state_hash=""
last_mac_export_failure=""
upload_transport="ssh"
tcp_ack_state=""

log "starting payload sync with ${remote}; local interval=${interval}s, windows interval=${windows_interval}s, max=${max_bytes}B, tcp=${tcp_enabled}"
require_ready

while true; do
  read_tcp_state

  if mac_clipboard_sync_suspended; then
    :
  elif ! tcp_receive_in_progress && run_helper "$mac_meta" export "$mac_payload"; then
    last_mac_export_failure=""
    clear_mac_file_clipboard_failure_state
    sleep 0.05
    if tcp_receive_in_progress; then
      read_tcp_state
      sleep "$interval"
      continue
    fi

    mac_id="$(payload_id "$mac_meta")"
    mac_kind="$(payload_kind "$mac_meta")"
    mac_bytes="$(payload_bytes "$mac_meta")"

    if [[ -n "$mac_id" && "$mac_id" != "$last_mac_id" ]]; then
      read_tcp_state
      if consume_mac_ignore_id "$mac_id"; then
        last_mac_id="$mac_id"
        log "skip Mac -> Windows ${mac_kind} (${mac_bytes}B); local clipboard restore"
      elif [[ "$mac_id" == "$last_windows_id" || "$mac_id" == "$last_mac_id" ]]; then
        last_mac_id="$mac_id"
      elif (( mac_bytes > max_bytes )); then
        if [[ "$mac_kind" == "files" ]]; then
          if send_oversized_files_direct_to_windows "$mac_meta"; then
            last_mac_id="$mac_id"
          else
            direct_status="$?"
            if [[ "$direct_status" == "1" ]]; then
              log "Mac -> Windows files (${mac_bytes}B) direct transfer failed; will retry while clipboard is unchanged"
            else
              log "skip Mac -> Windows ${mac_kind} (${mac_bytes}B); limit is ${max_bytes}B"
              last_mac_id="$mac_id"
            fi
          fi
        else
          log "skip Mac -> Windows ${mac_kind} (${mac_bytes}B); limit is ${max_bytes}B"
          last_mac_id="$mac_id"
        fi
      else
        zip_payload "$mac_payload" "$mac_zip"
        if upload_to_windows "$mac_zip"; then
          last_mac_id="$mac_id"
          if [[ "$upload_transport" == "tcp" && "$mac_kind" == "files" ]]; then
            write_latest_windows_receive_state_from_ack "$mac_meta" "$tcp_ack_state"
          fi
          log "Mac -> Windows ${mac_kind} (${mac_bytes}B) via ${upload_transport}"
        else
          log "Mac -> Windows failed"
        fi
      fi
    fi
  else
    log_mac_export_failure_if_needed "$mac_meta" || true
  fi

  now="$(date +%s)"
  if awk "BEGIN { exit !(($now - $last_windows_poll) >= $windows_interval) }"; then
    last_windows_poll="$now"
    sync_windows_file_clipboard_failure_state
    if download_from_windows "$windows_zip" 2>/dev/null; then
      archive_hash="$(file_hash "$windows_zip")"
      if [[ "$archive_hash" != "$last_windows_archive_hash" ]]; then
        if unzip_payload "$windows_zip" "$windows_payload" &&
          run_helper "${tmp_dir}/windows-meta.txt" import "$windows_payload"; then
          win_id="$(payload_id "${tmp_dir}/windows-meta.txt")"
          win_kind="$(payload_kind "${tmp_dir}/windows-meta.txt")"
          win_bytes="$(payload_bytes "${tmp_dir}/windows-meta.txt")"
          notify_windows_files_received "${tmp_dir}/windows-meta.txt"
          normalized_id="$win_id"
          if run_helper "$mac_normalized_meta" export "$mac_normalized_payload"; then
            normalized_id="$(payload_id "$mac_normalized_meta")"
          fi
          write_windows_receive_state "${tmp_dir}/windows-meta.txt" "$archive_hash" "$normalized_id"
          last_windows_archive_hash="$archive_hash"
          last_windows_failed_archive_hash=""
          last_windows_failed_archive_failures=0
          last_windows_id="$win_id"
          last_mac_id="$normalized_id"
          if [[ "$win_kind" == "files" ]]; then
            log "Windows -> Mac files $(received_file_detail "${tmp_dir}/windows-meta.txt")"
          else
            log "Windows -> Mac ${win_kind} (${win_bytes}B)"
          fi
          remove_downloaded_windows_zip "$archive_hash"
        else
          if [[ "$archive_hash" == "$last_windows_failed_archive_hash" ]]; then
            last_windows_failed_archive_failures=$((last_windows_failed_archive_failures + 1))
          else
            last_windows_failed_archive_hash="$archive_hash"
            last_windows_failed_archive_failures=1
          fi
          if (( last_windows_failed_archive_failures >= windows_fallback_max_failures )); then
            log "Windows -> Mac fallback import failed ${last_windows_failed_archive_failures} times; removing stale fallback ZIP"
            remove_downloaded_windows_zip "$archive_hash"
            last_windows_archive_hash="$archive_hash"
            last_windows_failed_archive_hash=""
            last_windows_failed_archive_failures=0
          else
            log "Windows -> Mac fallback import failed; will retry (${last_windows_failed_archive_failures}/${windows_fallback_max_failures})"
          fi
        fi
      elif [[ "$archive_hash" == "$last_windows_archive_hash" ]]; then
        remove_downloaded_windows_zip "$archive_hash"
      fi
    fi
  fi

  sleep "$interval"
done
