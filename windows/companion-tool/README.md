# Windows 部署与诊断工具

`Moonlight-Companion-Windows-Tool.exe` 是便携式单文件工具。双击即可运行，不需要另外安装 Python、Node.js、PowerShell 7 或 .NET SDK / 运行时。目标环境是自带 Windows PowerShell 5.1 和 .NET Framework 4.8 的 Windows 10 / 11 桌面系统；移除了这些系统组件的精简系统不在支持范围内。当前版本为中文界面。

工具内置同一源码版本的 Windows 辅助服务。它负责 Windows 一侧的部署与检查，Moonlight、Sunshine 和 Mac Companion 仍需分别安装。

## 新用户使用

1. 用实际要串流的 Windows 账户登录桌面，再双击 EXE。概览会自动进行只读诊断。
2. 在“部署与修复”点击“安装 / 修复 SSH”。此操作安装缺少的 OpenSSH Server 可选功能，启动 `sshd` 并设为自动启动。Windows Update 不可用或系统要求重启时会显示错误或后续步骤。
3. 检查网络与防火墙。如果是自己信任的局域网，可以选择对应网卡并设为专用网络，再点击“修复局域网 SSH 规则”。工具创建的规则仅限专用 / 域网络、来源 `LocalSubnet`，不会开放公共网络。
4. 点击“部署 / 更新辅助服务”。可选择登录 Windows 后自动启动。已有 `windows-agent-settings.ps1` 原样保留；更新期间辅助服务会短暂重启。
5. 使用 SSH 密钥认证时，在“导入 Mac 公钥”选择 `.pub` 文件或粘贴公钥。工具会验证格式、去重、解析管理员 / 普通用户的有效公钥文件，并按 SID 设置权限。已有密钥保留；不修改密码认证设置。自定义或多个 `AuthorizedKeysFile` 会明确提示手动处理，避免写错位置。
6. 在 Mac 上验证 `ssh 用户名@Windows地址`，自定义端口用 `ssh -p 端口 用户名@Windows地址`。确认主机指纹；成功后将相同连接交给 Mac Companion 使用。

如果使用现有密码认证，可以跳过导入公钥。Windows Hello PIN 不能直接作为 SSH 密码。工具不会创建或保存账户密码。

双击启动界面时会自动请求 UAC，无需右键“以管理员身份运行”；允许后会在管理员权限下完成完整诊断，标题显示“管理员”。取消 UAC 会退出本次启动。CLI 的 `diagnose` 仍可在普通终端运行；系统修改命令会自动单独请求 UAC。为防止部署到其他账户，使用不同账户凭据提升权限时会拒绝执行。请使用目标账户操作，或让管理员按具体配置手动处理。

互联网 / VPN 的路由、端口映射、组织策略和外部防火墙需要另外配置。工具会检测当前 SSH 端口，不直接改写已有 `sshd_config`，也不会关闭防火墙或自动开放公网端口。辅助服务 `47321` / `47331` / `47332` 通过 SSH 隧道使用，不应直接映射到公网。

## 后续诊断

“概览与诊断”检查 SSH 安装、启动类型、实际监听端口、网络类型、匹配的防火墙规则、当前用户桌面会话、辅助服务进程及端口所属进程、启动项、接收目录、公钥文件路径与权限，以及 Sunshine 进程。已有设置只按已知的简单赋值解析，诊断不会执行设置脚本。

点击检查项可查看完整原因和建议。进程或端口存在不等于 Mac 端已连通；防火墙存在允许规则也不能证明路由、来源地址、组织策略和认证全部正确，仍应从 Mac 验证。

“日志与控制台”每秒读取辅助服务日志的新内容，初始加载末尾 256 KiB；完整历史保留在日志目录。工具操作的实时进度也会显示在控制台。文本可自由选择、复制；追加日志时保留选区和滚动位置。可以打开日志目录或另存当前控制台。

诊断报告默认隐藏 Windows 用户目录、账户、主机名、SID 和 IPv4 地址，不包含原始日志、公钥 / 私钥或剪贴板内容。需要完整连接信息时可勾选保留主机名与地址。人工分享报告前仍应检查自定义路径中的个人信息。控制台另存是用户主动导出原始日志，可能包含文件名和路径。

## CLI

GUI 和 CLI 使用相同的操作后端。脚本调用 GUI EXE 时建议使用 `Start-Process -Wait -PassThru`，通过 `--output` 取得 UTF-8 结果；这样不依赖终端对 GUI 子进程等待和输出的处理差异。

```powershell
$tool = '.\Moonlight-Companion-Windows-Tool.exe'
$process = Start-Process $tool -ArgumentList 'diagnose --json --output diagnosis.json' -Wait -PassThru
$result = Get-Content -Raw -Encoding UTF8 .\diagnosis.json | ConvertFrom-Json
$process.ExitCode

# 当前账户部署 / 更新并设置登录自动启动
Start-Process $tool -ArgumentList 'deploy-agent --autostart --json --output deploy.json' -Wait

# 以下系统命令在普通终端执行时会自动弹出 UAC
Start-Process $tool -ArgumentList 'install-ssh --json --output ssh.json' -Wait
Start-Process $tool -ArgumentList 'repair-firewall --json --output firewall.json' -Wait
Start-Process $tool -ArgumentList 'private-network --interface-index 11 --json --output network.json' -Wait
Start-Process $tool -ArgumentList 'import-key --public-key "C:\path with spaces\id_ed25519.pub" --json --output key.json' -Wait
```

命令：`diagnose`、`install-ssh`、`repair-firewall`、`private-network`、`deploy-agent`、`start-agent`、`restart-agent`、`stop-agent`、`import-key`、`self-test`、`help`。

`deploy-agent` 不带 `--autostart` 时关闭此工具 / Mac 部署器的已知登录启动项。`stop-agent` 只停止当前用户的辅助服务，不关闭 Sunshine 或串流。没有登录桌面时拒绝部署 / 启动；多个桌面会话时拒绝自动选择。

退出码：`0` 成功，`1` 操作失败，`3` 诊断完成但发现需处理项；`--worker` 是内部提权协议，参数错误返回 `2`。JSON `ok` 表示操作本身成功，不表示 Mac 已完成端到端连接。CLI JSON 含原始本机标识信息，分享前需自行脱敏。

## 从源码构建和测试

在 Windows PowerShell 5.1 中，从仓库根目录执行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\windows\companion-tool\build.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\windows\companion-tool\check.ps1
```

使用 Windows 自带的 .NET Framework C# 编译器和 PowerShell 程序集，不下载依赖。输出在 `dist\windows-tool\`，EXE 同目录生成 SHA-256。只需分发 EXE；诊断报告、校验文件和测试截图不是运行依赖。

`check.ps1` 编译、检查 PowerShell 语法，并运行端口 / 网络类型、公钥路径与去重、私钥拒绝、安全解析设置的自测。在临时目录验证部署文件、配置字节保留、启动项迁移与去重、公钥文件幂等写入与 ACL；管理员测试还会验证提权进程的命名管道通信和跨账户拒绝。界面测试覆盖三个窗口尺寸、125% / 150% / 175% / 200% 模拟缩放的文字高度与容器边界检查、日志选区保留和诊断结果渲染。测试不修改系统服务、防火墙、真实凭据或现有辅助服务进程。后台 UI 测试使用屏幕外窗口，不切换串流焦点。

EXE 当前未进行商业代码签名，Windows 可能显示未知发布者。首次可选功能安装及 UAC 的完整流程还需在干净的 Windows 环境中验证；已有 mibook 的只读诊断已实测。

## 文件与清理

- 辅助服务：`%USERPROFILE%\.moonlight-clipboard-sync\`
- 配置：该目录中的 `windows-agent-settings.ps1`
- 日志：该目录中的 `windows-agent.log`
- 启动项：当前用户 Startup 文件夹中的 `Moonlight Clipboard Companion.lnk`；与 Mac 部署器的旧 `.vbs` 项互斥，避免重复启动。

EXE 本身无需安装，删除它即可移除工具界面；已部署的辅助服务和 SSH 不会随 EXE 删除。需要停止辅助服务可使用对应按钮；不再需要登录启动时，取消自动启动后重新部署。系统 SSH、现有密钥与防火墙配置应按实际用途由管理员管理，工具不提供一键卸载以免影响其他 SSH 使用者。

1.0.2 调整：初始内容区域由 1080×770 调大为 1360×960（100% 缩放），保留原有字号和紧凑间距；根据实际屏幕可用区域自动限制窗口大小并居中，避免高 DPI 或小屏幕下窗口超出桌面。

1.0.1 修复：双击界面自动申请管理员权限；标题与说明按内容布局，按钮行自动换行，检查项目列显示完整名称，长结果可在详情中滚动和复制。即使工具已提升权限，辅助服务仍通过当前用户的普通桌面会话启动。
