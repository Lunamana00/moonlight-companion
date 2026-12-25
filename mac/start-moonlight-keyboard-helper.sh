#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
repo_dir="$(cd "${script_dir}/.." && pwd)"
config="${MOONLIGHT_COMPANION_CONFIG:-${repo_dir}/config/moonlight-companion.conf}"
if [[ ! -f "$config" ]]; then config="${repo_dir}/config/moonlight-companion.conf.example"; fi
if [[ -f "$config" ]]; then
  # shellcheck source=/dev/null
  source "$config"
fi

source "${script_dir}/apply-system-ssh-target.sh"
apply_system_ssh_target

normalize_yes_no() {
  case "${1:-}" in
    1|[Yy]|[Yy][Ee][Ss]|[Tt][Rr][Uu][Ee]|[Oo][Nn]) printf 'yes\n' ;;
    *) printf 'no\n' ;;
  esac
}

capslock_hangul="$(normalize_yes_no "${MOONLIGHT_CAPSLOCK_HANGUL:-yes}")"
shortcut_remap="$(normalize_yes_no "${MOONLIGHT_SHORTCUT_REMAP:-yes}")"
game_mouse="$(normalize_yes_no "${MOONLIGHT_AUTO_GAME_MOUSE_FULLSCREEN:-yes}")"
if [[ "$capslock_hangul" != "yes" && "$shortcut_remap" != "yes" && "$game_mouse" != "yes" ]]; then
  echo "Keyboard helper disabled by settings."
  exit 0
fi

source_helper="${script_dir}/mooncapsync.swift"
caps_app="${HOME}/Applications/Moonlight Caps Lock Hangul.app"
caps_app_contents="${caps_app}/Contents"
caps_app_macos="${caps_app_contents}/MacOS"
caps_helper="${caps_app_macos}/mooncapsync"
label="com.lunamana.moonlight-capslock-hangul"
plist="${HOME}/Library/LaunchAgents/${label}.plist"
log_dir="${MOONLIGHT_COMPANION_LOG_DIR:-${HOME}/Library/Logs/Moonlight Companion}"
caps_tcp_local_port="${MOONLIGHT_CAPSLOCK_HANGUL_TCP_LOCAL_PORT:-${MOONLIGHT_CAPSLOCK_HANGUL_TCP_PORT:-47321}}"

mkdir -p "$caps_app_macos" "${HOME}/Library/LaunchAgents" "$log_dir"
helper_changed="no"
if [[ ! -x "$caps_helper" || "$source_helper" -nt "$caps_helper" ]]; then
  command -v swiftc >/dev/null 2>&1 || { echo "swiftc is required to build the keyboard helper." >&2; exit 1; }
  swiftc "$source_helper" -o "$caps_helper" -framework AppKit -framework ApplicationServices
  helper_changed="yes"
fi
chmod 700 "$caps_helper"

cat > "${caps_app_contents}/Info.plist.next" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleExecutable</key><string>mooncapsync</string>
  <key>CFBundleIdentifier</key><string>${label}</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleName</key><string>Moonlight Caps Lock Hangul</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.3.0</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAccessibilityUsageDescription</key>
  <string>Detect Moonlight keyboard shortcuts so keyboard controls can be translated for Windows.</string>
</dict>
</plist>
EOF
info_changed="no"
if [[ ! -f "${caps_app_contents}/Info.plist" ]] || ! cmp -s "${caps_app_contents}/Info.plist.next" "${caps_app_contents}/Info.plist"; then
  mv -f "${caps_app_contents}/Info.plist.next" "${caps_app_contents}/Info.plist"
  info_changed="yes"
else
  rm -f "${caps_app_contents}/Info.plist.next"
fi
if [[ "$helper_changed" == "yes" || "$info_changed" == "yes" ]] && command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - --identifier "$label" \
    --requirements "=designated => identifier \"${label}\"" "$caps_app" >/dev/null 2>&1 || true
fi

cat > "${plist}.next" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${label}</string>
  <key>ProgramArguments</key><array><string>${caps_helper}</string></array>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>${log_dir}/moonlight-capslock-hangul.out.log</string>
  <key>StandardErrorPath</key><string>${log_dir}/moonlight-capslock-hangul.log</string>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>WINDOWS_SSH</key><string>${WINDOWS_SSH:-moonlight-windows}</string>
    <key>WINDOWS_SSH_HOST_OVERRIDE</key><string>${WINDOWS_SSH_HOST_OVERRIDE:-}</string>
    <key>WINDOWS_SSH_PORT</key><string>${WINDOWS_SSH_PORT:-}</string>
    <key>WINDOWS_SSH_IDENTITY_FILE</key><string>${WINDOWS_SSH_IDENTITY_FILE:-}</string>
    <key>MOONLIGHT_CAPSLOCK_HANGUL_HOST</key><string>127.0.0.1</string>
    <key>MOONLIGHT_CAPSLOCK_HANGUL_PORT</key><string>${caps_tcp_local_port}</string>
    <key>MOONLIGHT_CAPSLOCK_HANGUL</key><string>${capslock_hangul}</string>
    <key>MOONLIGHT_SHORTCUT_REMAP</key><string>${shortcut_remap}</string>
  </dict>
</dict>
</plist>
EOF

launch_domain="gui/$(id -u)"
agent_changed="no"
if [[ ! -f "$plist" ]] || ! cmp -s "${plist}.next" "$plist"; then
  agent_changed="yes"
  mv -f "${plist}.next" "$plist"
else
  rm -f "${plist}.next"
fi

if launchctl print "${launch_domain}/${label}" >/dev/null 2>&1; then
  if [[ "$agent_changed" == "yes" ]]; then
    launchctl bootout "$launch_domain" "$plist" >/dev/null 2>&1 || true
    launchctl bootstrap "$launch_domain" "$plist"
    launchctl enable "${launch_domain}/${label}"
  elif ! /usr/bin/nc -z -w 1 127.0.0.1 47322 >/dev/null 2>&1; then
    launchctl kickstart "${launch_domain}/${label}"
  fi
else
  launchctl bootstrap "$launch_domain" "$plist"
  launchctl enable "${launch_domain}/${label}"
fi

for _ in {1..30}; do
  if /usr/bin/nc -z -w 1 127.0.0.1 47322 >/dev/null 2>&1; then
    echo "Keyboard helper ready on 127.0.0.1:47322."
    exit 0
  fi
  sleep 0.1
done
echo "Keyboard helper did not open 127.0.0.1:47322." >&2
exit 1
