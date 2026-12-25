# Moonlight Companion

Moonlight Companion is a wrapper around Moonlight for Mac clients connecting to Windows Sunshine hosts. It launches Moonlight and runs a sidecar clipboard bridge over SSH/Tailscale.

The bridge is designed for remote GUI work where Moonlight provides excellent video latency but does not behave like a full remote desktop clipboard.

## Version

Current version: `v0.3.0`

## Features

- Launches Moonlight with a configurable profile.
- Provides a GUI for editing launch settings, starting/stopping Moonlight, and selecting the launch display.
- Builds a native macOS wrapper app bundle.
- Starts a macOS `launchd` clipboard sync agent.
- Deploys a Windows clipboard agent over SSH.
- Syncs clipboard payloads over persistent loopback TCP channels forwarded by SSH, with ZIP file polling as fallback.
- Supports text, images, and file/folder clipboard payloads.
- Lets you drop Mac files/folders onto the Moonlight window to send them to Windows.
- Copies received file payloads into durable transfer folders on both Mac and Windows, with Mac notifications and optional Finder reveal for file transfer events.
- Provides a GUI file transfer test for checking both Mac-to-Windows and Windows-to-Mac paths.
- Maps Caps Lock to the Windows Korean IME Han/Eng toggle while the Windows agent is running.
- Maps Mac-style Command shortcuts to Windows-style Control shortcuts while Moonlight is focused.
- Uses SSH over Tailscale; no public port forwarding is required.

## Current Assumptions

- Mac client, Windows Sunshine host.
- Passwordless SSH from Mac to Windows is already configured.
- Moonlight is installed at `/Applications/Moonlight.app`.
- The Windows agent runs inside the logged-in Windows GUI session. It is installed into the user's Startup folder.
- Caps Lock Han/Eng switching requires the Windows Korean IME to be installed and active.
- Caps Lock Han/Eng switching uses a macOS event monitor while Moonlight is focused. macOS may require Accessibility permission for the helper.

## Daily Use

Build the wrapper app:

```bash
scripts/build-mac-app.sh
```

Run it from the build output without surfacing the control window:

```bash
scripts/open-mac-app-background.sh "dist/Moonlight Companion.app"
```

Or install it into `/Applications`:

```bash
rm -rf "/Applications/Moonlight Companion.app"
ditto "dist/Moonlight Companion.app" "/Applications/Moonlight Companion.app"
scripts/open-mac-app-background.sh "/Applications/Moonlight Companion.app"
```

Click the Dock icon when you want to open the control window, adjust the settings, and click `Start Moonlight`. The app then:

1. Starts the local keyboard helper so fullscreen mouse controls are ready.
2. Launches Moonlight inactive with the configured stream settings.
3. Watches that process's log until its input/video connection is established, then brings the stream window forward if requested.
4. Verifies SSH and starts or updates the Windows agent, clipboard sync, and tunnels in the background.

One-click startup has a bounded recovery for Moonlight's CLI host-discovery stall: if the host is already online but no stream request has been sent for 12 seconds, Companion gracefully restarts only its own attempt once. Offline hosts, connection errors, and sessions that have already sent a launch/resume request are not automatically restarted. Closing Moonlight or cancelling startup stops the attempt without reconnecting. Startup errors are reported in the live log console; a running Moonlight process alone is not considered an active stream.

Use `Manage Hosts` to add, edit, or remove Internet hosts and their stream, SSH, and Companion service ports. When a scanned host has a private LAN IPv4 address, Companion records or updates its Wake-on-LAN MAC address from the macOS neighbor table when available. Each host can use the SSH settings from `~/.ssh/config` or `ssh-agent`, a selected private key file, or password authentication. Passwords are stored in the macOS Keychain and read by OpenSSH through an askpass helper; they are not written to the host list or passed on the command line. The menu bar item includes a `Connect to last host` command and a host submenu under `Start Moonlight`.

The GUI writes user settings to `~/Library/Application Support/MoonlightCompanion/moonlight-companion.conf`. Use `Stop Moonlight` to quit the Moonlight stream without stopping the clipboard and keyboard sidecars, and use `Status` to check the local clipboard, TCP tunnel, Caps Lock helper, and recent logs without opening Terminal. Use `Launch Display` to choose the Mac display where Moonlight should be placed after launch. Existing user settings migrate to hide the Companion control window on launch so background work does not interrupt the current Mac workspace; click the Dock icon or enable `Show Companion window on launch` when you want the panel to appear automatically. The GUI also supports starting Companion at login, hiding its window for that login launch, showing or hiding the Dock icon, and showing or hiding a menu bar status item. The status item menu provides quick actions for opening Companion, starting or stopping Moonlight, refreshing hosts, checking services, stopping services, and quitting. `scripts/open-mac-app-background.sh` starts the app with `--background` only when it is not already running, avoiding macOS reopen events during rebuilds and automated restarts. By default Moonlight streams launched from Companion are brought to the foreground; disable `Bring Moonlight forward after launch` to keep that launch in the background. `Bring Companion window forward on launch` and `Bring Moonlight forward before auto-paste` remain optional.

Companion also exposes a local CLI and control socket. After building or installing the app, invoke `Contents/MacOS/moonlight-companion` inside the app bundle, for example:

```bash
"/Applications/Moonlight Companion.app/Contents/MacOS/moonlight-companion" status
"/Applications/Moonlight Companion.app/Contents/MacOS/moonlight-companion" start Shino-Mibook
"/Applications/Moonlight Companion.app/Contents/MacOS/moonlight-companion" stop
"/Applications/Moonlight Companion.app/Contents/MacOS/moonlight-companion" hosts
```

The CLI connects to `~/Library/Application Support/MoonlightCompanion/control.sock`, starts the installed app in the background when needed, and uses the same command dispatcher as the built-in command field in the live log console. Supported commands include `status`, `start [HOST]`, `stop`, `start-services`, `stop-services`, `check-services`, `hosts`, `host list/select/add/delete`, `refresh-hosts`, `wake [HOST] [MAC]`, `show`, `hide`, `logs`, `open-log-directory`, `test-transfer`, `send-files PATH...`, transfer reveal/copy actions, drop overlay controls, `permissions`, `manage-hosts`, `config get KEY`, `config set KEY VALUE`, and `quit`. `wake` only sends a Wake-on-LAN packet after the selected host has been refreshed and is explicitly detected as offline; online or unknown-status hosts are rejected.

Login startup leaves an unchanged LaunchAgent file intact, including its modification time and inode. Saving unrelated settings does not register the login item again. Local builds use an explicit application identifier in their ad-hoc signing requirement rather than a requirement tied to each build's code hash, so the app retains a consistent local identity across rebuilds.

Inside the Moonlight session, use Windows shortcuts:

- Copy inside Windows/Moonlight: `Cmd+C`
- Paste inside Windows/Moonlight: `Cmd+V`
- Cut inside Windows/Moonlight: `Cmd+X`
- Undo inside Windows/Moonlight: `Cmd+Z`
- Toggle Korean/English input in Windows: `Caps Lock`

When Moonlight is focused, the macOS keyboard helper intercepts Caps Lock and sends a tiny command over a persistent local TCP connection. That local connection is forwarded over SSH to a loopback-only listener in the Windows GUI agent, which toggles the active Korean IME conversion mode in the logged-in desktop session.

The same helper remaps Mac-style Command shortcuts to Windows-style Control shortcuts while Moonlight is focused. That means common shortcuts such as `Cmd+C`, `Cmd+V`, `Cmd+X`, `Cmd+Z`, `Cmd+A`, `Cmd+S`, `Cmd+F`, and `Cmd+W` are delivered to Windows as their `Ctrl` equivalents.

Clipboard sync uses the same shape of transport: Moonlight Companion keeps separate TCP channels open for Mac-to-Windows and Windows-to-Mac clipboard payloads. Payloads are still encoded as ZIP archives for text, images, and file drops, and the older shared ZIP polling path remains available as a fallback. Mac clipboard helper import/export calls are bounded by `MOONLIGHT_CLIPBOARD_HELPER_TIMEOUT_SECONDS` so a stuck clipboard or file operation can fail, retry, and leave later transfers flowing instead of wedging the sync loop. Windows clipboard TCP receive sockets use `MOONLIGHT_CLIPBOARD_TCP_IO_TIMEOUT_MS` for read/write operations, so half-open Mac-to-Windows sends cannot block later sends.

For direct file transfer from Mac to Windows, drag files or folders from Finder toward the Moonlight window. Companion detects the file drag near Moonlight, including fast pointer paths that cross the Moonlight frame, then briefly latches that hit and magnetically keeps the whole Moonlight window as a drop target for that drag. The drop target accepts modern file URL drag items, newline-separated file URL strings, plain-text file URL or absolute-path lists whose local paths exist and are readable, Finder filename pasteboard entries, and macOS file promises from source apps that create the file only after the drop is accepted. The Companion window also keeps a fallback drop target and a small floating drop strip. While sending, Companion shows the dropped item names, quick file-size summaries when they are cheap to read, and live phases for metadata collection, packaging, TCP/SSH send, and Windows receive confirmation; folder sizes are measured in the background transfer path so large folder drops do not freeze the GUI first. If another transfer, reveal, or transfer test is already running, new file drops are queued and sent after the current operation finishes successfully; cancelling or failing the busy operation clears those queued drops. Files within the clipboard payload limit are sent over the existing Mac-to-Windows clipboard TCP channel, imported into the Windows clipboard as file drops, and copied into the configured Windows receive folder. Finder file clipboard sync uses the same TCP acknowledgement path and records the confirmed Windows receive paths for later reveal actions; the GUI watches that state while it is open, updates the status line when background receives finish, and defers that notice until the current GUI operation is idle when needed. Oversized Finder file clipboards and oversized drops can instead be copied directly into the Windows receive folder over SSH; after the copy, the Windows GUI agent is asked to put the received paths onto the Windows clipboard too, so large files can still be pasted when that handoff succeeds. Transient failures in that background direct path are retried while the Mac clipboard item is unchanged. Current Windows agents acknowledge clipboard imports on the same TCP connection, so Companion can quickly show that the receive-folder import was confirmed, including the actual Windows receive-folder names and paths for later reveal actions; otherwise it falls back to the older SSH state check and clearly marks confirmation as pending if no confirmation arrives. Moonlight window and strip drops wait longer for fallback confirmation when automatic paste or reveal is enabled, then send `Ctrl+V` only after Windows confirms the import, the Windows clipboard is ready, and Moonlight is already focused; if Moonlight is not focused, Companion does not bring it forward by default and leaves the files ready on the Windows clipboard. Enable `Bring Moonlight forward before auto-paste` when you want the old focus-changing paste behavior. The GUI can also ask Windows to reveal the latest confirmed received item again or put it back onto the Windows clipboard if Explorer was hidden, automatic reveal is disabled, or another clipboard action replaced the file drop; if only some remembered Windows receive items are still available, reveal/copy actions use the remaining paths while reporting the missing items, and the remembered latest receive state is trimmed to those remaining paths for follow-up actions.

Windows receive-folder imports, including oversized direct SSH transfers, are staged before final placement so failed or interrupted payloads do not leave partial files in the visible receive folder. Stale hidden staging folders from interrupted older transfers are cleaned up when the Windows agent starts or the next receive-folder import begins.

For Windows to Mac transfer, copy files in Windows Explorer. The Windows agent exports that file clipboard payload over the Windows-to-Mac TCP channel when it fits the clipboard payload limit, and current Mac receivers acknowledge the import before the Windows agent treats TCP delivery as complete. The Windows agent accepts longer acknowledgement response lines for file-name summaries while keeping incoming TCP headers tightly bounded, so long received names do not unnecessarily leave the SSH fallback ZIP in place. Oversized file copies can still be exposed as the existing SSH fallback ZIP, and failed or unacknowledged TCP sends keep that fallback available, so the Mac sync agent pulls files into the configured Mac receive folder even when they are too large for the live TCP clipboard channel or TCP confirmation is unavailable. The Mac receiver places received files on the macOS clipboard, records the latest received Mac file paths, and notifies macOS with the received file names and total size so you can paste into Finder. Mac receive-folder imports are staged before final placement, and stale hidden staging folders from interrupted older receives are cleaned up when the next Mac receive-folder import begins. When `MOONLIGHT_TRANSFER_REVEAL_MAC_DIR` is enabled, Finder reveals the newly received files directly instead of only opening the receive folder. If a Windows file clipboard points at a missing or unreadable Windows path, the Windows agent records that stale source and the Mac sync agent mirrors it into a macOS notification and the Companion status line; the open Companion status line clears after the Windows clipboard issue is resolved. If Companion is open, its status line also updates when new Mac files arrive; receives that arrive while another GUI operation is busy are shown after that operation finishes. The GUI can reveal the last received Mac files again if the notification was missed or Finder moved behind other windows, or copy the latest received files back onto the Mac clipboard if another clipboard action replaced them before you pasted. If only some remembered Mac receive items are still available, the GUI keeps the usable actions enabled, reports how many items remain, and trims the remembered latest receive state to those remaining items after reveal or copy so follow-up actions stop retrying missing files. That clipboard restore also refreshes the local sync state so it does not get mirrored back to Windows as a new send.

Receive folders never overwrite an existing file with the same name. Repeated same-name transfers use suffixes such as `-2` before the extension.

Files received from Windows are marked as the current Mac clipboard state, so the background sync does not immediately echo them back to Windows.

Mac-to-Windows file clipboard exports validate all source file paths before packaging and discard partial payloads after copy failures, so stale Finder file clipboards do not turn into broken partial transfers.

When a background Mac file clipboard points at a missing or unreadable local path, the sync log records the stale source once per distinct failure instead of silently doing nothing or flooding repeated errors. The sync agent also posts a macOS notification for that distinct failure when transfer notifications are enabled. If Companion is open, the same stale Mac file clipboard failure is shown in the status line once the current operation is idle, then cleared from the status line after the clipboard issue is resolved.

If the TCP channel is unavailable, the fallback polling path keeps the same receive-folder import and file-detail notifications.

The default setting keeps Finder reveal off so received Windows files do not interrupt your current Mac workspace. Use `Reveal Last Mac Receive` or enable `MOONLIGHT_TRANSFER_REVEAL_MAC_DIR` when you want Finder to jump to new files automatically.

Use `Test File Transfer` in the GUI to refresh the Windows agent, start the Mac transfer services, stream the current test step into the status line, create small temporary and empty files, PNG image files, Korean file names, Windows-safe Mac file and folder name conversion, file names with spaces, apostrophes, and newline-safe state encoding, multi-item selections, nested folders, empty subfolders, the background Finder-style Mac file clipboard path, stale Windows file clipboard failure state, oversized background file clipboards, oversized direct multi-item drops, Windows-to-Mac SSH fallback multi-item pulls, and latest Mac receive clipboard restores, verify both directions, confirm the Mac-to-Windows receive-folder import, check same-name collision handling, and clean up the test payloads without opening Terminal. Supported Mac clipboard contents are restored after the test, including file clipboards that point at original local paths; while the test runs, background Mac-to-Windows clipboard polling is paused except for its dedicated clipboard-path checks, so test clipboard mutations and the final restore are not mirrored as ordinary user clipboard changes.

## Zero-Base Setup

These steps assume a fresh Mac client and a fresh Windows Sunshine host.

### 1. Prepare The Windows Host

For guided setup and later troubleshooting, use the portable [Windows deployment and diagnostic tool](windows/companion-tool/README.md). It builds a single EXE using Windows system components, embeds the Companion agent, and provides explicit SSH setup, LAN firewall repair, public-key import, agent deployment, read-only diagnosis, live selectable logs, redacted reports, and a CLI. Build on Windows with `windows/companion-tool/build.ps1`; no additional runtime installation is needed on supported Windows 10/11 desktops. Sunshine remains a separate installation. The existing manual steps below are also supported.

Install and configure:

- Tailscale, logged into the same tailnet as the Mac.
- Sunshine, configured to stream the Windows desktop.
- OpenSSH Server for Windows.

Enable SSH from an elevated PowerShell window:

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
Set-Service sshd -StartupType Automatic
Start-Service sshd
```

Get the Windows Tailscale IP:

```powershell
tailscale ip -4
```

Keep the Windows user logged into the GUI desktop. The clipboard agent must run in the interactive desktop session, not only in a service session.

### 2. Prepare The Mac Client

Install and configure:

- Tailscale, logged into the same tailnet as the Windows host.
- Moonlight at `/Applications/Moonlight.app`.
- Xcode Command Line Tools for `swiftc`.

Install Xcode Command Line Tools if needed:

```bash
xcode-select --install
```

Generate a dedicated SSH key:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519_moonlight_windows -C "moonlight-companion"
```

Add the public key to the Windows user's SSH authorized keys:

```bash
pbcopy < ~/.ssh/id_ed25519_moonlight_windows.pub
```

On Windows, paste that public key into:

```text
%USERPROFILE%\.ssh\authorized_keys
```

Create or update the Mac SSH config:

```sshconfig
Host moonlight-windows
  HostName 100.x.y.z
  User windows-user
  IdentityFile ~/.ssh/id_ed25519_moonlight_windows
  IdentitiesOnly yes
  StrictHostKeyChecking accept-new
```

Test passwordless SSH:

```bash
ssh moonlight-windows "cmd.exe /c echo ssh-ok"
```

### 3. Configure Moonlight Companion

1. Copy `config/moonlight-companion.conf.example` to `config/moonlight-companion.conf`.
2. Edit `MOONLIGHT_HOST`, `WINDOWS_SSH`, resolution, bitrate, and display mode.

Example:

```bash
cp config/moonlight-companion.conf.example config/moonlight-companion.conf
```

```bash
WINDOWS_SSH="moonlight-windows"
MOONLIGHT_HOST="100.x.y.z"
MOONLIGHT_STREAM_APP="Desktop"
MOONLIGHT_RESOLUTION="3456x2234"
MOONLIGHT_FPS="60"
MOONLIGHT_BITRATE="60000"
MOONLIGHT_DISPLAY_MODE="windowed"
MOONLIGHT_DISPLAY_INDEX="default"
MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS="180"
MOONLIGHT_VIDEO_CODEC="HEVC"
MOONLIGHT_HDR="no"
MOONLIGHT_AUDIO_ON_HOST="no"
MOONLIGHT_ABSOLUTE_MOUSE="yes"
MOONLIGHT_QUIT_EXISTING="yes"
MOONLIGHT_COMPANION_SHOW_WINDOW_ON_LAUNCH="no"
MOONLIGHT_COMPANION_ACTIVATE_ON_LAUNCH="no"
MOONLIGHT_ACTIVATE_ON_LAUNCH="no"
MOONLIGHT_CAPSLOCK_HANGUL="yes"
MOONLIGHT_SHORTCUT_REMAP="yes"
MOONLIGHT_CLIPBOARD_TCP="yes"
MOONLIGHT_TRANSFER_MAC_DIR="${HOME}/Downloads/Moonlight Companion"
MOONLIGHT_TRANSFER_WINDOWS_DIR="%USERPROFILE%\\Downloads\\Moonlight Companion"
MOONLIGHT_TRANSFER_DROP_OVERLAY="yes"
MOONLIGHT_TRANSFER_OVERSIZE_DIRECT="yes"
MOONLIGHT_TRANSFER_SCREEN_DROP_AUTO_PASTE="yes"
MOONLIGHT_TRANSFER_ACTIVATE_MOONLIGHT_FOR_PASTE="no"
MOONLIGHT_TRANSFER_AUTO_PASTE="no"
MOONLIGHT_TRANSFER_NOTIFY="yes"
MOONLIGHT_TRANSFER_REVEAL_MAC_DIR="no"
MOONLIGHT_TRANSFER_REVEAL_WINDOWS_DIR="no"
```

Build the wrapper app:

```bash
scripts/build-mac-app.sh
```

Open it quietly:

```bash
scripts/open-mac-app-background.sh "dist/Moonlight Companion.app"
```

The app bundle includes the Mac scripts, Windows agent scripts, and config files needed by the launcher. If `config/moonlight-companion.conf` exists when the app is built, it is copied into the local `dist/` app bundle.

## Release Packaging

Create a public release ZIP and checksum:

```bash
scripts/package-release.sh
```

This writes:

```text
dist/release/Moonlight-Companion-v0.3.0.zip
dist/release/Moonlight-Companion-v0.3.0.zip.sha256
```

Release packages intentionally include only `config/moonlight-companion.conf.example`. The ignored local config file is skipped so private hostnames, Tailscale IPs, usernames, and stream settings stay out of public artifacts.

## Architecture

```mermaid
flowchart LR
  subgraph Mac["Mac client"]
    App["Moonlight Companion.app"]
    Moonlight["Moonlight.app"]
    Sync["launchd clipboard sync"]
    Receiver["clipboard TCP receiver"]
    Keyboard["keyboard helper"]
    MacClip["macOS clipboard"]
  end

  subgraph Network["Tailscale + SSH"]
    Stream["Moonlight stream"]
    ClipTunnel["clipboard TCP tunnel"]
    CapsTunnel["Caps Lock TCP tunnel"]
    Fallback["SCP fallback"]
  end

  subgraph Windows["Windows Sunshine host"]
    Sunshine["Sunshine"]
    Agent["Windows GUI agent"]
    Payloads["fallback ZIP payloads"]
    WinClip["Windows clipboard"]
    IME["Korean IME"]
  end

  App -->|"deploy/restart"| Agent
  App -->|"start services"| Sync
  App -->|"launch"| Moonlight
  Moonlight <-->|"video/input"| Stream
  Stream <-->|"Sunshine protocol"| Sunshine

  Sync <-->|"read/write"| MacClip
  Agent <-->|"read/write"| WinClip
  Sync -->|"Mac -> Windows ZIP frame"| ClipTunnel
  ClipTunnel -->|"loopback TCP 47331"| Agent
  Agent -->|"Windows -> Mac ZIP frame"| ClipTunnel
  ClipTunnel -->|"loopback TCP 47332"| Receiver
  Receiver -->|"import"| MacClip
  Sync <-->|"fallback ZIP polling"| Fallback
  Fallback <-->|"archives"| Payloads
  Agent <-->|"fallback import/export"| Payloads
  Keyboard -->|"Command shortcuts -> Control"| Moonlight
  Keyboard -->|"Caps Lock toggle"| CapsTunnel
  CapsTunnel -->|"loopback TCP 47321"| Agent
  Agent -->|"toggle mode"| IME
```

See [docs/architecture.md](docs/architecture.md) for the full runtime and clipboard sync diagrams.

## Release History

Release notes are tracked in [CHANGELOG.md](CHANGELOG.md) and mirrored to [GitHub Releases](https://github.com/Lunamana00/moonlight-companion/releases).

## Notes

The clipboard bridge stores transient payloads under:

- macOS: `~/Library/Application Support/MoonlightClipboardSync`
- Windows: `%USERPROFILE%\.moonlight-clipboard-sync`

Transferred file payloads are copied into durable receive folders:

- macOS default: `~/Downloads/Moonlight Companion`
- Windows default: `%USERPROFILE%\Downloads\Moonlight Companion`

Mac-to-Windows drops can be made by dropping onto the Moonlight window overlay, the floating Moonlight drop strip, or the fallback Companion drop target. These drop targets accept ordinary file URLs, multi-file URL strings, plain-text file URL or absolute-path lists whose paths exist and are readable, Finder filename entries, and macOS file promises. The GUI can ask Windows to open the configured receive folder in Explorer, reveal the latest confirmed received item again, or copy the latest received paths back onto the Windows clipboard, and `MOONLIGHT_TRANSFER_REVEAL_WINDOWS_DIR` can open the latest receive result automatically after Windows confirms a Mac-to-Windows send, selecting the single received item when possible and opening the folder for multi-item sends. Automatic paste after Moonlight window or strip drops avoids stealing focus by default; `MOONLIGHT_TRANSFER_ACTIVATE_MOONLIGHT_FOR_PASTE=yes` restores the older behavior that brings Moonlight forward before sending `Ctrl+V`. Windows-to-Mac file copies notify macOS, can reveal the newly received files in Finder on demand, keep a latest-receive state for the GUI reveal action, and leave the received files ready to paste in Finder. The default clipboard payload limit is 50 MiB. When `MOONLIGHT_TRANSFER_OVERSIZE_DIRECT` is enabled, larger Mac-to-Windows drops bypass the ZIP clipboard payload limit and are copied directly into the Windows receive folder, while larger Windows-to-Mac file clipboards are made available through the SSH fallback pull path.

All receive-folder imports are collision-safe and staged before final placement, and stale hidden staging folders are removed on the next relevant import; oversized direct Mac-to-Windows copies use a hidden Windows staging folder before the final move.

If Caps Lock Han/Eng switching does not respond, check:

```bash
mac/status-moonlight-clipboard-sync.sh
```

Then grant Accessibility permission to the keyboard helper if macOS reports that the event tap cannot be created. The permission entry must be for `Moonlight Caps Lock Hangul`, not only the main Companion app. Use the GUI `Permissions` button to start the helper permission request and open the Accessibility settings pane. Launch display placement is best-effort because Moonlight does not expose a native monitor-selection CLI flag; macOS may require window-control permission for Moonlight Companion/System Events before it can move the Moonlight window. If Moonlight takes a long time to create its stream window, increase `MOONLIGHT_DISPLAY_PLACEMENT_TIMEOUT_SECONDS`.
