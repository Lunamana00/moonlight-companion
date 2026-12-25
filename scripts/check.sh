#!/usr/bin/env bash
set -euo pipefail

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"

mkdir -p "${repo_dir}/build"

bash -n \
  "${repo_dir}/scripts/build-mac-app.sh" \
  "${repo_dir}/scripts/open-mac-app-background.sh" \
  "${repo_dir}/scripts/package-release.sh" \
  "${repo_dir}/mac/moonlight-companion-launch.sh" \
  "${repo_dir}/mac/apply-system-ssh-target.sh" \
  "${repo_dir}/mac/host-config.sh" \
  "${repo_dir}/mac/deploy-windows-agent.sh" \
  "${repo_dir}/mac/start-moonlight-clipboard-sync.sh" \
  "${repo_dir}/mac/start-moonlight-keyboard-helper.sh" \
  "${repo_dir}/mac/copy-windows-receive-to-clipboard.sh" \
  "${repo_dir}/mac/open-windows-receive-folder.sh" \
  "${repo_dir}/mac/send-files-to-windows.sh" \
  "${repo_dir}/mac/test-file-transfer.sh" \
  "${repo_dir}/mac/status-moonlight-clipboard-sync.sh" \
  "${repo_dir}/mac/stop-moonlight-clipboard-sync.sh" \
  "${repo_dir}/mac/sync-moonlight-clipboard.sh"

swiftc "${repo_dir}/mac/moonclipctl.swift" -o "${repo_dir}/build/moonclipctl-check"
swiftc "${repo_dir}/mac/mooncliptcp.swift" -o "${repo_dir}/build/mooncliptcp-check"
swiftc "${repo_dir}/mac/mooncapsync.swift" -o "${repo_dir}/build/mooncapsync-check" -framework AppKit -framework ApplicationServices
swiftc "${repo_dir}/mac/MoonlightCompanionApp.swift" "${repo_dir}/mac/MoonlightConnectionLog.swift" -o "${repo_dir}/build/MoonlightCompanionApp-check" -framework AppKit -framework Security
swiftc "${repo_dir}/mac/moonlight-launch.swift" "${repo_dir}/mac/MoonlightConnectionLog.swift" -o "${repo_dir}/build/moonlight-launch" -framework AppKit
swiftc "${repo_dir}/mac/tests/MoonlightConnectionTests.swift" "${repo_dir}/mac/MoonlightConnectionLog.swift" -o "${repo_dir}/build/moonlight-connection-tests"
"${repo_dir}/build/moonlight-connection-tests"
swiftc "${repo_dir}/mac/moonlight-companion-cli.swift" -o "${repo_dir}/build/moonlight-companion-cli-check"
"${repo_dir}/build/MoonlightCompanionApp-check" --self-test-file-drop-reader
"${repo_dir}/build/MoonlightCompanionApp-check" --self-test-windows-receive-summary
"${repo_dir}/build/MoonlightCompanionApp-check" --self-test-mac-receive-availability
"${repo_dir}/build/MoonlightCompanionApp-check" --self-test-moonlight-stream-probe
"${repo_dir}/build/MoonlightCompanionApp-check" --self-test-login-item
"${repo_dir}/build/MoonlightCompanionApp-check" --self-test-system-ssh-config

MOONLIGHT_COMPANION_INCLUDE_LOCAL_CONFIG=no "${repo_dir}/scripts/build-mac-app.sh" >/dev/null
bundle_mac_dir="${repo_dir}/dist/Moonlight Companion.app/Contents/Resources/mac"
for required_file in \
  host-config.sh \
  apply-system-ssh-target.sh \
  deploy-windows-agent.sh \
  send-files-to-windows.sh; do
  test -f "${bundle_mac_dir}/${required_file}"
done

echo "ok"
