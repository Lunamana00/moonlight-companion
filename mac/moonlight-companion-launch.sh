#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_dir="$(cd "${script_dir}/.." && pwd)"
config="${MOONLIGHT_COMPANION_CONFIG:-${repo_dir}/config/moonlight-companion.conf}"
if [[ ! -f "$config" ]]; then
  config="${repo_dir}/config/moonlight-companion.conf.example"
fi

source "${script_dir}/host-config.sh"
load_companion_config "$config"

WINDOWS_SSH="${WINDOWS_SSH:-moonlight-windows}"
WINDOWS_SSH_PORT="${WINDOWS_SSH_PORT:-}"
WINDOWS_SSH_IDENTITY_FILE="${WINDOWS_SSH_IDENTITY_FILE:-}"
WINDOWS_SSH_USER="${WINDOWS_SSH_USER:-}"
WINDOWS_SSH_AUTH_METHOD="${WINDOWS_SSH_AUTH_METHOD:-config}"
WINDOWS_SSH_BATCH_MODE="${WINDOWS_SSH_BATCH_MODE:-yes}"
if [[ "$WINDOWS_SSH_AUTH_METHOD" == "password" ]]; then
  export SSH_ASKPASS="${SSH_ASKPASS:-${script_dir}/ssh-keychain-askpass.sh}"
  export SSH_ASKPASS_REQUIRE="${SSH_ASKPASS_REQUIRE:-force}"
  export DISPLAY="${DISPLAY:-:0}"
  WINDOWS_SSH_BATCH_MODE="no"
fi
MOONLIGHT_HOST="${MOONLIGHT_HOST:-100.x.y.z}"
MOONLIGHT_HOST="${MOONLIGHT_COMPANION_STREAM_HOST:-$MOONLIGHT_HOST}"
MOONLIGHT_APP="${MOONLIGHT_APP:-/Applications/Moonlight.app}"
MOONLIGHT_STREAM_APP="${MOONLIGHT_STREAM_APP:-Desktop}"
MOONLIGHT_RESOLUTION="${MOONLIGHT_RESOLUTION:-3456x2234}"
MOONLIGHT_FPS="${MOONLIGHT_FPS:-60}"
MOONLIGHT_BITRATE="${MOONLIGHT_BITRATE:-60000}"
MOONLIGHT_DISPLAY_MODE="${MOONLIGHT_DISPLAY_MODE:-windowed}"
MOONLIGHT_DISPLAY_INDEX="${MOONLIGHT_DISPLAY_INDEX:-default}"
MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS="${MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS:-180}"
MOONLIGHT_VIDEO_CODEC="${MOONLIGHT_VIDEO_CODEC:-HEVC}"
MOONLIGHT_HDR="${MOONLIGHT_HDR:-no}"
MOONLIGHT_CAPTURE_SYSTEM_KEYS="${MOONLIGHT_CAPTURE_SYSTEM_KEYS:-always}"
MOONLIGHT_ABSOLUTE_MOUSE="${MOONLIGHT_ABSOLUTE_MOUSE:-yes}"
MOONLIGHT_QUIT_EXISTING="${MOONLIGHT_QUIT_EXISTING:-yes}"
MOONLIGHT_ACTIVATE_ON_LAUNCH="${MOONLIGHT_ACTIVATE_ON_LAUNCH:-yes}"
MOONLIGHT_CAPSLOCK_HANGUL="${MOONLIGHT_CAPSLOCK_HANGUL:-yes}"
MOONLIGHT_SHORTCUT_REMAP="${MOONLIGHT_SHORTCUT_REMAP:-yes}"
MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN="${MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN:-yes}"
MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT="${MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT:-47321}"
MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT="${MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT:-$MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT}"
MOONLIGHT_CLIPBOARD_TCP="${MOONLIGHT_CLIPBOARD_TCP:-yes}"
MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT="${MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT:-47331}"
MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_LOCAL_PORT="${MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_LOCAL_PORT:-$MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT}"
MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT="${MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT:-47332}"
MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_LOCAL_PORT="${MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_LOCAL_PORT:-$MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT}"
MOONLIGHT_CLIPBOARD_MAX_BYTES="${MOONLIGHT_CLIPBOARD_MAX_BYTES:-52428800}"
MOONLIGHT_TRANSFER_MAC_DIR="${MOONLIGHT_TRANSFER_MAC_DIR:-${HOME}/Downloads/Moonlight Companion}"
MOONLIGHT_TRANSFER_WINDOWS_DIR="${MOONLIGHT_TRANSFER_WINDOWS_DIR:-%USERPROFILE%\\Downloads\\Moonlight Companion}"
MOONLIGHT_TRANSFER_NOTIFY="${MOONLIGHT_TRANSFER_NOTIFY:-yes}"
MOONLIGHT_TRANSFER_REVEAL_MAC_DIR="${MOONLIGHT_TRANSFER_REVEAL_MAC_DIR:-no}"

log_dir="${HOME}/Library/Logs"
mkdir -p "$log_dir"
log_path="${log_dir}/moonlight-companion-launch.log"

log() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$log_path"
}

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

base_ssh_opts=(
  -q
  -o "BatchMode=${WINDOWS_SSH_BATCH_MODE:-yes}"
  -o ConnectTimeout=7
  -o LogLevel=ERROR
  -o StrictHostKeyChecking=accept-new
)
ssh_opts=("${base_ssh_opts[@]}")

configure_ssh_options() {
  ssh_opts=("${base_ssh_opts[@]}")
  if [[ -n "$WINDOWS_SSH_PORT" ]]; then
    ssh_opts+=(-p "$WINDOWS_SSH_PORT")
  fi
  if [[ -n "$WINDOWS_SSH_IDENTITY_FILE" ]]; then
    ssh_opts+=(-i "$WINDOWS_SSH_IDENTITY_FILE")
  fi
  if [[ -n "$WINDOWS_SSH_USER" ]]; then
    ssh_opts+=(-o "User=${WINDOWS_SSH_USER}")
  fi
  if [[ "${WINDOWS_SSH_AUTH_METHOD:-config}" == "password" ]]; then
    ssh_opts+=(-o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no)
  fi
  if [[ -n "${WINDOWS_SSH_HOST_OVERRIDE:-}" ]]; then
    ssh_opts+=(-o "HostName=${WINDOWS_SSH_HOST_OVERRIDE}")
  fi
}

probe_ssh_connection() {
  ssh "${ssh_opts[@]}" "$WINDOWS_SSH" \
    "powershell.exe -NoProfile -NonInteractive -Command \"Write-Output moonlight-companion-ssh-ok\"" \
    2>/dev/null | tr -d '\r' | grep -qx "moonlight-companion-ssh-ok"
}

select_windows_ssh_target() {
  configure_ssh_options
  if [[ -z "${MOONLIGHT_COMPANION_TARGET_HOST:-}" ]]; then
    select_windows_ssh
    return
  fi

  if probe_ssh_connection; then
    log "using WINDOWS_SSH credentials for current Moonlight host ${MOONLIGHT_COMPANION_TARGET_HOST}"
    return 0
  fi

  log "WINDOWS_SSH credentials could not reach ${MOONLIGHT_COMPANION_TARGET_HOST}; trying system SSH credentials"
  WINDOWS_SSH="${WINDOWS_SSH_FALLBACK_TARGET:-${MOONLIGHT_COMPANION_TARGET_HOST}}"
  WINDOWS_SSH_HOST_OVERRIDE=""
  configure_ssh_options
  if probe_ssh_connection; then
    log "using system SSH credentials for current Moonlight host ${WINDOWS_SSH}"
    return 0
  fi
  return 1
}

ssh_ready() {
  ssh "${ssh_opts[@]}" "$1" "powershell.exe -NoProfile -NonInteractive -Command \"Write-Output ssh-ok\"" >/dev/null
}

select_windows_ssh() {
  local configured="$WINDOWS_SSH"
  if [[ "$configured" == "moonlight-windows" && "$MOONLIGHT_HOST" != "$configured" && "$MOONLIGHT_HOST" != "100.x.y.z" ]]; then
    if ssh_ready "$MOONLIGHT_HOST"; then
      WINDOWS_SSH="$MOONLIGHT_HOST"
      return 0
    fi
    WINDOWS_SSH_HOST_OVERRIDE="$MOONLIGHT_HOST"
    configure_ssh_options
    ssh_ready "$configured"
    return
  fi
  if ssh_ready "$configured"; then
    WINDOWS_SSH="$configured"
  elif [[ "$MOONLIGHT_HOST" != "$configured" ]] && ssh_ready "$MOONLIGHT_HOST"; then
    WINDOWS_SSH="$MOONLIGHT_HOST"
  else
    return 1
  fi
}

run_ssh_target_selection_self_test() {
  ssh_ready() { [[ "$1" == "ITEMHW" ]]; }
  WINDOWS_SSH="moonlight-windows"
  MOONLIGHT_HOST="ITEMHW"
  select_windows_ssh
  [[ "$WINDOWS_SSH" == "ITEMHW" ]] || return 1

  ssh_ready() { [[ "$1" == "5070lab" ]]; }
  WINDOWS_SSH="5070lab"
  MOONLIGHT_HOST="LAB5070"
  select_windows_ssh
  [[ "$WINDOWS_SSH" == "5070lab" ]] || return 1

  ssh_ready() { return 1; }
  WINDOWS_SSH="stale"
  MOONLIGHT_HOST="offline"
  if select_windows_ssh; then
    return 1
  fi
  echo "ssh target selection self-test ok"
}

start_mac_clipboard_sync() {
  log "starting Mac clipboard sync"
  MOONLIGHT_COMPANION_TARGET_HOST="${MOONLIGHT_COMPANION_TARGET_HOST:-$MOONLIGHT_HOST}" \
    MOONLIGHT_CLIPBOARD_MAX_BYTES="$MOONLIGHT_CLIPBOARD_MAX_BYTES" \
    MOONLIGHT_CLIPBOARD_TCP="$MOONLIGHT_CLIPBOARD_TCP" \
    MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT="$MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_PORT" \
    MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_LOCAL_PORT="$MOONLIGHT_CLIPBOARD_MAC_TO_WINDOWS_TCP_LOCAL_PORT" \
    MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT="$MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_PORT" \
    MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_LOCAL_PORT="$MOONLIGHT_CLIPBOARD_WINDOWS_TO_MAC_TCP_LOCAL_PORT" \
    MOONLIGHT_TRANSFER_MAC_DIR="$MOONLIGHT_TRANSFER_MAC_DIR" \
    MOONLIGHT_TRANSFER_NOTIFY="$MOONLIGHT_TRANSFER_NOTIFY" \
    MOONLIGHT_TRANSFER_REVEAL_MAC_DIR="$MOONLIGHT_TRANSFER_REVEAL_MAC_DIR" \
    MOONLIGHT_SHORTCUT_REMAP="$MOONLIGHT_SHORTCUT_REMAP" \
    MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT="$MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT" \
    MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT="$MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT" \
    WINDOWS_SSH="$WINDOWS_SSH" \
    WINDOWS_SSH_PORT="$WINDOWS_SSH_PORT" \
    WINDOWS_SSH_IDENTITY_FILE="$WINDOWS_SSH_IDENTITY_FILE" \
    WINDOWS_SSH_USER="$WINDOWS_SSH_USER" \
    WINDOWS_SSH_AUTH_METHOD="${WINDOWS_SSH_AUTH_METHOD:-config}" \
    WINDOWS_SSH_BATCH_MODE="${WINDOWS_SSH_BATCH_MODE:-yes}" \
    WINDOWS_SSH_KEYCHAIN_SERVICE="${WINDOWS_SSH_KEYCHAIN_SERVICE:-}" \
    WINDOWS_SSH_KEYCHAIN_ACCOUNT="${WINDOWS_SSH_KEYCHAIN_ACCOUNT:-}" \
    SSH_ASKPASS="${SSH_ASKPASS:-}" \
    SSH_ASKPASS_REQUIRE="${SSH_ASKPASS_REQUIRE:-}" \
    DISPLAY="${DISPLAY:-}" \
    WINDOWS_SSH_HOST_OVERRIDE="${WINDOWS_SSH_HOST_OVERRIDE:-}" \
    "${script_dir}/start-moonlight-clipboard-sync.sh" >> "$log_path" 2>&1
}

stop_moonlight() {
  log "stopping Moonlight"
  osascript -e 'tell application "Moonlight" to quit' >/dev/null 2>&1 || true
  sleep 0.8
  pkill -f "/Moonlight.app/Contents/MacOS/Moonlight .* stream " >/dev/null 2>&1 || true
}

position_moonlight_window() {
  if [[ "$MOONLIGHT_DISPLAY_INDEX" == "default" ]]; then
    log "display placement skipped: default display"
    return 0
  fi

  local timeout placement_status
  timeout="$MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS"
  if ! [[ "$timeout" =~ ^[0-9]+$ ]] || (( timeout < 1 )); then
    timeout="180"
  fi

  log "display placement requested: index=${MOONLIGHT_DISPLAY_INDEX}, mode=${MOONLIGHT_DISPLAY_MODE}, timeout=${timeout}s"
  set +e
  MOONLIGHT_DISPLAY_INDEX="$MOONLIGHT_DISPLAY_INDEX" \
    MOONLIGHT_DISPLAY_MODE="$MOONLIGHT_DISPLAY_MODE" \
    MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS="$timeout" \
    MOONLIGHT_ACTIVATE_ON_LAUNCH="$(normalize_yes_no "$MOONLIGHT_ACTIVATE_ON_LAUNCH")" \
    osascript -l JavaScript <<'JXA' 2>&1 | while IFS= read -r line; do
ObjC.import('AppKit')

const environment = $.NSProcessInfo.processInfo.environment

function envString(name, fallback) {
  const value = environment.objectForKey(name)
  return value ? ObjC.unwrap(value) : fallback
}

function output(message) {
  console.log(message)
}

function integer(value, fallback) {
  const parsed = Number.parseInt(value, 10)
  return Number.isFinite(parsed) ? parsed : fallback
}

function arrayString(value) {
  try {
    return value().join(',')
  } catch (error) {
    return `unavailable:${error.message}`
  }
}

const selected = envString('MOONLIGHT_DISPLAY_INDEX', 'default')
const mode = envString('MOONLIGHT_DISPLAY_MODE', 'unknown')
const timeoutSeconds = Math.max(1, integer(envString('MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS', '180'), 180))
const activateOnLaunch = envString('MOONLIGHT_ACTIVATE_ON_LAUNCH', 'no').toLowerCase() === 'yes'
const screenIndex = Number.parseInt(selected, 10)
if (!Number.isFinite(screenIndex) || screenIndex < 0) {
  throw new Error('invalid display index')
}

const screens = $.NSScreen.screens
output(`screen-count=${screens.count}`)
if (screenIndex >= screens.count) {
  throw new Error('display index not available')
}

const screen = screens.objectAtIndex(screenIndex)
const frame = screen.frame
const visible = screen.visibleFrame
const mainHeight = $.NSScreen.screens.objectAtIndex(0).frame.size.height
const useWholeScreen = mode === 'borderless' || mode === 'fullscreen'
const bounds = useWholeScreen ? frame : visible
const inset = useWholeScreen ? 0 : 24
const x = Math.round(bounds.origin.x + inset)
const y = Math.round(mainHeight - bounds.origin.y - bounds.size.height + inset)
const width = Math.max(960, Math.round(bounds.size.width - (inset * 2)))
const height = Math.max(540, Math.round(bounds.size.height - (inset * 2)))
const frameTarget = {
  x: Math.round(frame.origin.x),
  y: Math.round(mainHeight - frame.origin.y - frame.size.height),
  width: Math.round(frame.size.width),
  height: Math.round(frame.size.height)
}
const visibleTarget = {
  x: Math.round(visible.origin.x),
  y: Math.round(mainHeight - visible.origin.y - visible.size.height),
  width: Math.round(visible.size.width),
  height: Math.round(visible.size.height)
}
const systemEvents = Application('System Events')
const deadline = Date.now() + (timeoutSeconds * 1000)
let lastState = 'not-started'
let attempts = 0
let placed = false

output(`target index=${screenIndex} mode=${mode} position=${x},${y} size=${width},${height}`)

function closeTo(position, targetX, targetY) {
  return Math.abs(position[0] - targetX) <= 12 && Math.abs(position[1] - targetY) <= 12
}

function onTargetScreen(position) {
  return position[0] >= frameTarget.x - 12 &&
    position[0] <= frameTarget.x + frameTarget.width + 12 &&
    position[1] >= frameTarget.y - 12 &&
    position[1] <= frameTarget.y + frameTarget.height + 12
}

while (Date.now() < deadline) {
  attempts += 1
  const matches = systemEvents.processes.whose({ name: 'Moonlight' })()
  if (matches.length === 0) {
    if (lastState !== 'waiting-for-process') {
      output('waiting-for-process')
      lastState = 'waiting-for-process'
    }
    delay(0.5)
    continue
  }

  const process = matches[0]
  const windows = process.windows()
  if (windows.length === 0) {
    if (lastState !== 'waiting-for-window') {
      output(`process-found attempt=${attempts}`)
      output('waiting-for-window')
      lastState = 'waiting-for-window'
    }
    delay(0.5)
    continue
  }

  const window = windows[0]
  output(`window-found attempt=${attempts} count=${windows.length}`)
  output(`before position=${arrayString(() => window.position())} size=${arrayString(() => window.size())}`)
  if (activateOnLaunch) {
    try {
      Application('Moonlight').activate()
    } catch (error) {
      output(`activate-skipped=${error.message}`)
    }
  }
  window.position = [x, y]
  delay(0.2)
  window.size = [width, height]
  delay(0.2)
  const afterPosition = window.position()
  const afterSize = window.size()
  output(`after position=${afterPosition.join(',')} size=${afterSize.join(',')}`)

  const positionMatched = closeTo(afterPosition, x, y) ||
    (useWholeScreen && closeTo(afterPosition, visibleTarget.x, visibleTarget.y)) ||
    (useWholeScreen && onTargetScreen(afterPosition))
  if (positionMatched) {
    placed = true
    output('success')
    if (useWholeScreen && !closeTo(afterPosition, x, y)) {
      output('position-note=window-was-placed-on-target-display-after-macos-adjustment')
    }
    if (mode === 'borderless' && (Math.abs(afterSize[0] - width) > 12 || Math.abs(afterSize[1] - height) > 12)) {
      output('size-note=borderless-window-size-was-controlled-by-moonlight')
    }
    break
  }

  output('retrying-after-position-mismatch')
  lastState = 'position-mismatch'
  delay(0.5)
}

if (!placed) {
  throw new Error(`window placement timed out after ${timeoutSeconds}s (${lastState})`)
}
JXA
    [[ -n "$line" ]] && log "display placement: $line"
  done
  placement_status="${PIPESTATUS[0]}"
  set -e

  if [[ $placement_status -ne 0 ]]; then
    log "display placement failed: status=${placement_status}"
  fi
}

launch_moonlight() {
  if [[ ! -d "$MOONLIGHT_APP" ]]; then
    echo "Moonlight.app not found at: $MOONLIGHT_APP" >&2
    exit 1
  fi

  if [[ "$MOONLIGHT_QUIT_EXISTING" == "yes" ]]; then
    stop_moonlight
  fi

  args=(
    --resolution "$MOONLIGHT_RESOLUTION"
    --fps "$MOONLIGHT_FPS"
    --bitrate "$MOONLIGHT_BITRATE"
    --display-mode "$MOONLIGHT_DISPLAY_MODE"
    --capture-system-keys "$MOONLIGHT_CAPTURE_SYSTEM_KEYS"
    --video-codec "$MOONLIGHT_VIDEO_CODEC"
  )

  if [[ "$(normalize_yes_no "$MOONLIGHT_HDR")" == "yes" ]]; then
    args+=(--hdr)
  else
    args+=(--no-hdr)
  fi

  if [[ "$MOONLIGHT_ABSOLUTE_MOUSE" == "yes" ]]; then
    args+=(--absolute-mouse)
  fi

  args+=(stream "$MOONLIGHT_HOST" "$MOONLIGHT_STREAM_APP")

  log "launching Moonlight: ${args[*]}"
  if [[ "$(normalize_yes_no "$MOONLIGHT_ACTIVATE_ON_LAUNCH")" == "yes" ]]; then
    open -n "$MOONLIGHT_APP" --args "${args[@]}"
  else
    open -g -n "$MOONLIGHT_APP" --args "${args[@]}"
  fi
  activate_moonlight_after_launch &
  position_moonlight_window &
}

activate_moonlight_after_launch() {
  if [[ "$(normalize_yes_no "$MOONLIGHT_ACTIVATE_ON_LAUNCH")" != "yes" ]]; then
    return 0
  fi
  for _ in {1..30}; do
    if pgrep -x "Moonlight" >/dev/null 2>&1 && \
      osascript -e 'tell application "Moonlight" to activate' >/dev/null 2>&1; then
      log "Moonlight activated after launch"
      return 0
    fi
    sleep 0.1
  done
  log "Moonlight activation after launch timed out"
}

stop_services_for_other_host() {
  local agents="${HOME}/Library/LaunchAgents"
  local sync_plist="${agents}/com.lunamana.moonlight-clipboard-sync.plist"
  local target="${MOONLIGHT_COMPANION_TARGET_HOST:-$MOONLIGHT_HOST}" installed_host
  if [[ -f "$sync_plist" ]]; then
    installed_host="$(/usr/libexec/PlistBuddy -c 'Print :EnvironmentVariables:MOONLIGHT_COMPANION_TARGET_HOST' "$sync_plist" 2>/dev/null)" || installed_host=""
    if [[ -n "$installed_host" && "$installed_host" == "$target" ]]; then return 0; fi
  elif [[ ! -f "${agents}/com.lunamana.moonlight-clipboard-tunnel.plist" && ! -f "${agents}/com.lunamana.moonlight-capslock-tunnel.plist" ]]; then
    return 0
  fi
  "${script_dir}/stop-moonlight-clipboard-sync.sh" >> "$log_path" 2>&1
}

start_companion_services() {
  (
    set +e
    agent_check='$agents = @(Get-CimInstance Win32_Process | Where-Object { $_.CommandLine -like "*windows-clipboard-agent.ps1*" }); if ($agents.Count -gt 0) { exit 0 } else { exit 1 }'
    agent_check_encoded="$(printf '%s' "$agent_check" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n')"
    if ssh "${ssh_opts[@]}" "$WINDOWS_SSH" "powershell.exe -NoProfile -NonInteractive -EncodedCommand ${agent_check_encoded}" >/dev/null 2>&1; then
      log "Windows clipboard agent already running; deployment skipped"
    else
      log "deploying Windows clipboard agent to ${WINDOWS_SSH} in background"
      if ! MOONLIGHT_COMPANION_CONFIG="$config" \
        MOONLIGHT_COMPANION_TARGET_HOST="${MOONLIGHT_COMPANION_TARGET_HOST:-$MOONLIGHT_HOST}" \
        WINDOWS_SSH="$WINDOWS_SSH" \
        WINDOWS_SSH_HOST_OVERRIDE="${WINDOWS_SSH_HOST_OVERRIDE:-}" \
        WINDOWS_SSH_PORT="$WINDOWS_SSH_PORT" \
        WINDOWS_SSH_IDENTITY_FILE="$WINDOWS_SSH_IDENTITY_FILE" \
        WINDOWS_SSH_USER="$WINDOWS_SSH_USER" \
        WINDOWS_SSH_AUTH_METHOD="${WINDOWS_SSH_AUTH_METHOD:-config}" \
        WINDOWS_SSH_BATCH_MODE="${WINDOWS_SSH_BATCH_MODE:-yes}" \
        WINDOWS_SSH_KEYCHAIN_SERVICE="${WINDOWS_SSH_KEYCHAIN_SERVICE:-}" \
        WINDOWS_SSH_KEYCHAIN_ACCOUNT="${WINDOWS_SSH_KEYCHAIN_ACCOUNT:-}" \
        SSH_ASKPASS="${SSH_ASKPASS:-}" \
        SSH_ASKPASS_REQUIRE="${SSH_ASKPASS_REQUIRE:-}" \
        DISPLAY="${DISPLAY:-}" \
        "${script_dir}/deploy-windows-agent.sh" >> "$log_path" 2>&1; then
        log "background services failed: Windows clipboard agent deployment failed"
        exit 1
      fi
    fi

    if ! start_mac_clipboard_sync; then
      log "background services failed: Mac clipboard and SSH tunnel startup failed"
      exit 1
    fi
    log "background services ready"
  ) >> "$log_path" 2>&1 </dev/null
}

start_keyboard_helper_before_stream() {
  if [[ "$(normalize_yes_no "$MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN")" != "yes" ]]; then
    return 0
  fi
  log "starting fullscreen mouse keyboard helper before Moonlight"
  if MOONLIGHT_COMPANION_CONFIG="$config" \
    MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN="$MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN" \
    MOONLIGHT_CAPSLOCK_HANGUL="$MOONLIGHT_CAPSLOCK_HANGUL" \
    MOONLIGHT_SHORTCUT_REMAP="$MOONLIGHT_SHORTCUT_REMAP" \
    MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT="$MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT" \
    MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT="$MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT" \
    "${script_dir}/start-moonlight-keyboard-helper.sh" >> "$log_path" 2>&1; then
    log "fullscreen mouse keyboard helper ready"
  else
    log "fullscreen mouse keyboard helper failed to start; continuing Moonlight launch"
  fi
}

check_background_services() {
  local probe_output probe_status

  if ! command -v ssh >/dev/null 2>&1; then
    echo "automatic services unavailable: ssh is not installed" >&2
    return 1
  fi
  if ! command -v swiftc >/dev/null 2>&1; then
    echo "automatic services unavailable: swiftc is not installed" >&2
    return 1
  fi

  if ! select_windows_ssh_target; then
    echo "automatic services unavailable: no SSH credentials could reach the current Moonlight host" >&2
    return 1
  fi

  # The agent must be able to start in the logged-in GUI session. An SSH shell
  # alone is insufficient because clipboard and keyboard APIs need that session.
  local capability_probe
  capability_probe='$ErrorActionPreference = "Stop"; $ProgressPreference = "SilentlyContinue"; $commands = @("powershell.exe", "wscript.exe"); foreach ($name in $commands) { if (-not (Get-Command $name -ErrorAction SilentlyContinue)) { throw "missing command: $name" } }; $computer = Get-CimInstance Win32_ComputerSystem; if (-not $computer.UserName) { throw "no interactive Windows user is logged in" }; $loggedInUser = ($computer.UserName -split "\\")[-1]; if ($loggedInUser -ine $env:USERNAME) { throw "SSH user $env:USERNAME is not the logged-in GUI user $($computer.UserName)" }; $startup = [Environment]::GetFolderPath("Startup"); if (-not $startup -or -not (Test-Path -LiteralPath $startup)) { throw "Startup folder is unavailable" }; $dir = Join-Path $env:USERPROFILE ".moonlight-clipboard-sync"; New-Item -ItemType Directory -Force -Path $dir | Out-Null; if (-not (Test-Path -LiteralPath $dir)) { throw "Companion work directory is unavailable" }; Write-Output "moonlight-companion-ready"'
  local capability_encoded
  capability_encoded="$(printf '%s' "$capability_probe" | iconv -f UTF-8 -t UTF-16LE | base64 | tr -d '\n')"
  set +e
  probe_output="$(ssh "${ssh_opts[@]}" "$WINDOWS_SSH" "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ${capability_encoded}" 2>&1)"
  probe_status=$?
  set -e
  probe_output="${probe_output//$'\r'/}"
  if [[ "$probe_status" -ne 0 ]] || ! printf '%s\n' "$probe_output" | grep -qx "moonlight-companion-ready"; then
    if [[ -n "$probe_output" ]]; then
      echo "automatic services unavailable: Windows GUI session probe failed: $(printf '%s\n' "$probe_output" | tail -1)" >&2
    else
      echo "automatic services unavailable: Windows GUI session probe failed" >&2
    fi
    return 1
  fi
}

main() {
  export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  case "${1:-start}" in
    start)
      ;;
    start-stream)
      stop_services_for_other_host
      start_keyboard_helper_before_stream
      launch_moonlight
      exit 0
      ;;
    stop-moonlight)
      stop_moonlight
      exit 0
      ;;
    start-services)
      stop_services_for_other_host
      start_keyboard_helper_before_stream
      check_background_services
      start_companion_services
      exit $?
      ;;
    check-services)
      check_background_services
      exit $?
      ;;
    stop-services)
      "${script_dir}/stop-moonlight-clipboard-sync.sh"
      exit 0
      ;;
    self-test-ssh-target-selection)
      run_ssh_target_selection_self_test
      exit
      ;;
    *)
      echo "usage: $0 [start|start-stream|stop-moonlight|start-services|check-services|stop-services|self-test-ssh-target-selection]" >&2
      exit 2
      ;;
  esac

  stop_services_for_other_host
  start_keyboard_helper_before_stream
  launch_moonlight

  # Streaming does not depend on SSH, so bring up the picture before sidecars.
  (select_windows_ssh_target && start_companion_services) >> "$log_path" 2>&1 </dev/null &
  log "Moonlight launched; clipboard and SSH services starting in background"
}

main "$@"
