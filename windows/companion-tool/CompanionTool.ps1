param(
    [string]$Action = 'diagnose',
    [string]$RequestJson = '{}',
    [string]$AgentScript = '',
    [string]$AgentVbs = '',
    [string]$AgentCmd = ''
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$request = ConvertFrom-Json $RequestJson
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$sid = $identity.User.Value
$root = Join-Path $env:USERPROFILE '.moonlight-clipboard-sync'
$agentPath = Join-Path $root 'windows-clipboard-agent.ps1'
$settingsPath = Join-Path $root 'windows-agent-settings.ps1'
$utf8 = New-Object Text.UTF8Encoding($true)
function Trace([string]$message) { Write-Verbose $message -Verbose }
function Is-Admin { ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) }
function Require-Admin { if (-not (Is-Admin)) { throw '此操作需要管理员权限，请在界面确认 UAC，或从管理员终端运行。' } }
function Assert-User {
    if ($request.expectedSid -and $request.expectedSid -ne $sid) {
        throw 'UAC 使用了其他管理员账户。为避免部署到错误账户，请使用目标 Windows 用户运行本工具；系统操作也需由同一账户提升权限。'
    }
}
function Check($id, $title, $state, $detail, $remedy = '') {
    [pscustomobject]@{ id=$id; title=$title; state=$state; detail=[string]$detail; remedy=$remedy }
}
function Read-Settings([string]$path) {
    $values = @{
        MoonlightClipboardMaxBytes='52428800'; MoonlightCapsLockHangul='yes'; MoonlightCapsLockHangulTcpPort='47321'
        MoonlightClipboardTcp='yes'; MoonlightClipboardMacToWindowsTcpPort='47331'; MoonlightClipboardWindowsToMacTcpPort='47332'
        MoonlightClipboardTcpIoTimeoutMs='8000'; MoonlightTransferOversizeDirect='yes'
        MoonlightTransferWindowsDir='%USERPROFILE%\Downloads\Moonlight Companion'
    }
    # Do not execute an existing user script while diagnosing it.
    if (Test-Path -LiteralPath $path) {
        foreach ($line in [IO.File]::ReadAllLines($path)) {
            if ($line -match '^\s*\$(Moonlight\w+)\s*=\s*["'']([^"''`$]*)["'']\s*$' -and $values.ContainsKey($Matches[1])) {
                $values[$Matches[1]] = $Matches[2]
            }
        }
    }
    return $values
}
function Get-AgentProcesses {
    @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object {
        $_.CommandLine -and $_.CommandLine.IndexOf($agentPath, [StringComparison]::OrdinalIgnoreCase) -ge 0
    })
}
function Get-GuiSessions {
    $result = @()
    foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'")) {
        try {
            $owner = Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid
            if ($owner.Sid -eq $sid) { $result += [int]$p.SessionId }
        } catch { }
    }
    @($result | Sort-Object -Unique)
}
function Get-SshInfo {
    $service = Get-Service sshd -ErrorAction SilentlyContinue
    $binary = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
    $ports = @()
    $config = Join-Path $env:ProgramData 'ssh\sshd_config'
    $keyTemplate = ''
    $configError = ''
    if (Test-Path -LiteralPath $binary) {
        try {
            $out = & $binary -T -C "user=$($env:USERNAME.ToLowerInvariant()),host=localhost,addr=127.0.0.1" 2>&1
            if ($LASTEXITCODE -eq 0) {
                foreach ($line in $out) {
                    if ("$line" -match '^port (\d+)$') { $ports += [int]$Matches[1] }
                    if ("$line" -match '^authorizedkeysfile (.+)$') { $keyTemplate = $Matches[1] }
                }
            } else { $configError = ($out -join "`n") }
        } catch { $configError = $_.Exception.Message }
    }
    $serviceProcess = Get-CimInstance Win32_Service -Filter "Name='sshd'" -ErrorAction SilentlyContinue
    $listen = @()
    if ($serviceProcess -and $serviceProcess.ProcessId) {
        $listen = @(Get-NetTCPConnection -State Listen -OwningProcess $serviceProcess.ProcessId -ErrorAction SilentlyContinue)
        if ($listen.Count) { $ports = @($listen.LocalPort | Sort-Object -Unique) }
    }
    if (-not $ports.Count -and (Test-Path -LiteralPath $config)) {
        foreach ($line in [IO.File]::ReadAllLines($config)) {
            if ($line -match '^\s*Match\s') { break }
            if ($line -match '^\s*Port\s+(\d+)') { $ports += [int]$Matches[1] }
        }
    }
    if (-not $ports.Count) { $ports = @(22) }
    [pscustomobject]@{ service=$service; binary=$binary; ports=$ports; listeners=$listen; keyTemplate=$keyTemplate; configError=$configError }
}
function Test-PortRange($spec, [int]$port) {
    foreach ($part in @($spec)) {
        if ("$part" -eq 'Any' -or "$part" -eq "$port") { return $true }
        if ("$part" -match '^(\d+)-(\d+)$' -and $port -ge [int]$Matches[1] -and $port -le [int]$Matches[2]) { return $true }
    }
    return $false
}
function Test-Profile($ruleProfile, $category) {
    $text = "$ruleProfile"
    if ($text -eq 'Any') { return $true }
    $target = if ("$category" -eq 'DomainAuthenticated') { 'Domain' } else { "$category" }
    return ($text -split ',\s*') -contains $target
}
function Resolve-KeyPath([string]$template) {
    $template=$template.Trim('"')
    $adminPath = Join-Path $env:ProgramData 'ssh\administrators_authorized_keys'
    if ($template -eq '__PROGRAMDATA__/ssh/administrators_authorized_keys' -or $template.Replace('/','\') -ieq $adminPath) {
        return [pscustomobject]@{ path=$adminPath; adminFile=$true }
    }
    if ($template -in @('.ssh/authorized_keys','.ssh\authorized_keys','%h/.ssh/authorized_keys','%h\.ssh\authorized_keys')) {
        return [pscustomobject]@{ path=(Join-Path $env:USERPROFILE '.ssh\authorized_keys'); adminFile=$false }
    }
    throw "无法安全解析自定义或多个 AuthorizedKeysFile：$template。请以管理员身份诊断；如仍无法解析，请按 sshd 配置手动处理。"
}
function Diagnose {
    Trace '检查 SSH、网络、防火墙与当前用户的辅助服务…'
    $checks = New-Object 'Collections.Generic.List[object]'
    $ssh = Get-SshInfo
    $checks.Add((Check 'runtime' '系统组件' 'ok' ("Windows PowerShell {0} · .NET {1}" -f $PSVersionTable.PSVersion, [Environment]::Version)))
    if ($ssh.service) {
        $automatic = "$($ssh.service.StartType)" -eq 'Automatic'
        $state = if ($ssh.service.Status -eq 'Running' -and $automatic) { 'ok' } else { 'error' }
        $checks.Add((Check 'ssh' 'SSH 服务' $state "状态：$($ssh.service.Status)；启动类型：$($ssh.service.StartType)；端口：$($ssh.ports -join ', ')" '使用“安装 / 修复 SSH”启动服务并设为自动启动。'))
    } else { $checks.Add((Check 'ssh' 'SSH 服务' 'error' '未安装 OpenSSH Server。' '使用“安装 / 修复 SSH”；首次安装可能需要 Windows Update。')) }
    $checks.Add((Check 'listener' 'SSH 监听' $(if($ssh.listeners.Count){'ok'}else{'error'}) $(if($ssh.listeners.Count){($ssh.listeners | ForEach-Object {"$($_.LocalAddress):$($_.LocalPort)"}) -join ', '}else{'未检测到 sshd 监听端口。'}) '服务启动后再次检查；自定义端口需同步填写到 Mac 的 SSH 配置。'))
    $profiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)
    $networks = @($profiles | ForEach-Object {
        $p = $_
        $addresses = @(Get-NetIPAddress -InterfaceIndex $p.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '169.254.*' } | Select-Object -ExpandProperty IPAddress)
        [pscustomobject]@{ index=$p.InterfaceIndex; name=$p.InterfaceAlias; category="$($p.NetworkCategory)"; addresses=$addresses }
    })
    $checks.Add((Check 'network' '活动网络' $(if($networks.Count){'ok'}else{'warning'}) (($networks | ForEach-Object {"$($_.name) [$($_.index)] · $($_.category) · $($_.addresses -join ', ')"}) -join "`n") '仅将自己信任的局域网设为专用网络。'))
    try {
        # Query port filters once instead of a CIM round-trip for every firewall rule.
        $portFilters = @(Get-NetFirewallPortFilter -PolicyStore ActiveStore -ErrorAction Stop | Where-Object {
            $candidate = $_
            if ("$($candidate.Protocol)" -in @('TCP','6')) {
                foreach ($port in $ssh.ports) {
                    if (("$($candidate.LocalPort)" -ne 'Any' -and (Test-PortRange $candidate.LocalPort $port)) -or
                        ("$($candidate.LocalPort)" -eq 'Any' -and $candidate.InstanceID -match 'OpenSSH|MoonlightCompanion-SSH')) { $true; break }
                }
            }
        })
        $sshRules = @()
        foreach ($filter in $portFilters) {
            $rule = $filter | Get-NetFirewallRule
            if ($rule.Direction -ne 'Inbound' -or "$($rule.Enabled)" -ne 'True') { continue }
            # Any-port rules are often program-specific; do not claim these allow sshd.
            if ("$($filter.LocalPort)" -eq 'Any' -and $rule.Name -notmatch 'OpenSSH|MoonlightCompanion-SSH') { continue }
            foreach ($port in $ssh.ports) {
                if (Test-PortRange $filter.LocalPort $port) {
                    $appFilter = $rule | Get-NetFirewallApplicationFilter
                    $svcFilter = $rule | Get-NetFirewallServiceFilter
                    if ($appFilter.Program -and $appFilter.Program -ne 'Any' -and $appFilter.Program -ne $ssh.binary -and $appFilter.Program -ne '%SystemRoot%\System32\OpenSSH\sshd.exe') { continue }
                    if ($svcFilter.Service -and $svcFilter.Service -notin @('Any','sshd')) { continue }
                    $addr = $rule | Get-NetFirewallAddressFilter
                    $sshRules += [pscustomobject]@{ name=$rule.DisplayName; profile=$rule.Profile; action="$($rule.Action)"; port=$port; remote=($addr.RemoteAddress -join ',') }
                }
            }
        }
        $lines = @(); $mismatch = $false
        $firewallProfiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore)
        foreach ($n in $networks) {
            $profileName = if($n.category -eq 'DomainAuthenticated'){'Domain'}else{$n.category}
            $policy = $firewallProfiles | Where-Object Name -eq $profileName | Select-Object -First 1
            if ($policy -and "$($policy.Enabled)" -eq 'False') { $lines += "$($n.name)：$profileName 防火墙已关闭，规则不匹配不是当前阻断原因。"; continue }
            if ($policy -and "$($policy.AllowLocalFirewallRules)" -eq 'False') { $lines += "$($n.name)：组织策略禁止本地防火墙规则，请联系管理员。" }
            foreach ($port in $ssh.ports) {
                $applicable = @($sshRules | Where-Object { $_.port -eq $port -and (Test-Profile $_.profile $n.category) })
                if (@($applicable | Where-Object action -eq 'Block').Count) { $mismatch=$true; $lines += "$($n.name)：端口 $port 存在阻止规则。" }
                elseif (-not @($applicable | Where-Object action -eq 'Allow').Count) { $mismatch=$true; $lines += "$($n.name) 为 $($n.category)，端口 $port 未找到匹配的 SSH 允许规则。" }
                else { $lines += "$($n.name)：端口 $port 有匹配的允许规则；远端范围仍需包含 Mac 地址。" }
            }
        }
        $lines += @($sshRules | ForEach-Object {"$($_.name) · $($_.action) · $($_.profile) · TCP $($_.port) · 来源 $($_.remote)"})
        $checks.Add((Check 'firewall' 'SSH 防火墙与网络类型' $(if($mismatch){'error'}else{'warning'}) ($lines -join "`n") '可信局域网：设为专用网络，再创建仅允许专用/域网络且来源为 LocalSubnet 的规则。本机规则检查不能证明端到端连接成功；需从 Mac 验证。'))
    } catch { $checks.Add((Check 'firewall' 'SSH 防火墙与网络类型' 'warning' $_.Exception.Message '以管理员身份重新诊断以读取完整规则。')) }
    $sessions = @(Get-GuiSessions)
    $checks.Add((Check 'session' '交互桌面会话' $(if($sessions.Count){'ok'}else{'error'}) "当前账户：$($identity.Name)；已登录桌面会话：$($sessions -join ', ')" '辅助服务需要目标 Windows 用户已登录桌面；不要在 SYSTEM 或其他用户下部署。'))
    $settings = Read-Settings $settingsPath
    $deployed = Test-Path -LiteralPath $agentPath
    $checks.Add((Check 'agent-files' '辅助服务文件' $(if($deployed){'ok'}else{'error'}) "$root" '使用“部署 / 更新辅助服务”；已有设置会保留。'))
    $processes = @(Get-AgentProcesses)
    $interactive = @($processes | Where-Object { $sessions -contains [int]$_.SessionId })
    $checks.Add((Check 'agent-process' '辅助服务进程' $(if($interactive.Count -eq 1){'ok'}elseif($interactive.Count -gt 1){'warning'}else{'error'}) $(if($processes.Count){($processes | ForEach-Object {"PID $($_.ProcessId) · 会话 $($_.SessionId)"}) -join ', '}else{'未运行。'}) '使用“重启辅助服务”，在当前用户的桌面会话启动。'))
    $allListeners = @(Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue)
    foreach ($item in @(@('caps-port','Caps Lock 输入辅助端口','MoonlightCapsLockHangulTcpPort','MoonlightCapsLockHangul'), @('clipboard-port','剪贴板接收端口','MoonlightClipboardMacToWindowsTcpPort','MoonlightClipboardTcp'))) {
        $port = 0
        $valid = [int]::TryParse($settings[$item[2]], [ref]$port) -and $port -ge 1 -and $port -le 65535
        $hits = @($allListeners | Where-Object { $_.LocalPort -eq $port })
        $owned = @($hits | Where-Object { $interactive.ProcessId -contains $_.OwningProcess -and $_.LocalAddress -in @('127.0.0.1','::1') })
        $exposed = @($hits | Where-Object { $_.LocalAddress -notin @('127.0.0.1','::1') })
        $enabled = $settings[$item[3]] -in @('yes','true','1','on')
        $state = if($exposed.Count){'error'} elseif (-not $enabled) {'warning'} elseif($valid -and $owned.Count){'ok'}else{'error'}
        $checks.Add((Check $item[0] $item[1] $state "127.0.0.1:$port；启用：$enabled；进程匹配监听：$($owned.Count -gt 0)；非本机地址监听：$($exposed.Count -gt 0)" '端口只应监听本机，由 SSH 隧道转发；不要开放辅助服务端口到外网。'))
    }
    $startup = [Environment]::GetFolderPath('Startup')
    $startupPresent = (Test-Path (Join-Path $startup 'Moonlight Clipboard Companion.vbs')) -or (Test-Path (Join-Path $startup 'Moonlight Clipboard Companion.lnk'))
    $checks.Add((Check 'startup' '登录后自动启动' $(if($startupPresent){'ok'}else{'warning'}) $(if($startupPresent){'已设置当前用户登录后启动。'}else{'尚未设置；可在部署时启用。'}) '未登录 Windows 时，剪贴板辅助服务不可用。'))
    $receive = [Environment]::ExpandEnvironmentVariables($settings.MoonlightTransferWindowsDir)
    $checks.Add((Check 'receive' '文件接收目录' $(if([IO.Path]::IsPathRooted($receive)){'ok'}else{'error'}) $receive '目录在收到文件时创建；实际写入权限需通过传输测试验证。'))
    try {
        $keyDestination = Resolve-KeyPath $ssh.keyTemplate
        $keyExists = Test-Path -LiteralPath $keyDestination.path
        $permissions = ''; $unsafe = $false
        if ($keyExists) {
            $acl = Get-Acl -LiteralPath $keyDestination.path
            $allowedSids = @('S-1-5-18','S-1-5-32-544')
            if (-not $keyDestination.adminFile) { $allowedSids += $sid }
            $entries = @($acl.Access | ForEach-Object {
                $entrySid=$_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value
                if ($_.AccessControlType -eq 'Allow' -and $entrySid -notin $allowedSids) { $unsafe=$true }
                "$entrySid : $($_.FileSystemRights) / $($_.AccessControlType)"
            })
            $ownerSid=$acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
            if ($ownerSid -notin $allowedSids) { $unsafe=$true }
            $permissions="`n所有者：$ownerSid`n"+($entries -join "`n")
        }
        $keyState = if(-not $keyExists){'warning'} elseif($unsafe){'error'} else{'ok'}
        $checks.Add((Check 'keys' 'SSH 公钥文件与权限' $keyState ("有效文件：$($keyDestination.path)；存在：$keyExists"+$permissions) '使用“导入 Mac 公钥”追加公钥并设置标准权限。此检查不读取密钥内容；文件存在不代表已包含该 Mac 的公钥，需从 Mac 验证认证。'))
    } catch { $checks.Add((Check 'keys' 'SSH 公钥文件与权限' 'warning' $_.Exception.Message '以管理员身份诊断以解析有效公钥路径；使用“导入 Mac 公钥”配置认证，或沿用已有密码认证。')) }
    $sunshine = @(Get-Process sunshine -ErrorAction SilentlyContinue)
    $checks.Add((Check 'sunshine' 'Sunshine（串流服务）' $(if($sunshine.Count){'ok'}else{'warning'}) $(if($sunshine.Count){'检测到 Sunshine 进程。'}else{'未检测到 Sunshine 进程；它与 Companion 辅助服务分别部署。'}) '本工具不安装 Sunshine，也不修改其配对或串流设置。'))
    [pscustomobject]@{ ok=$true; action='diagnose'; timestamp=(Get-Date).ToString('o'); computer=$env:COMPUTERNAME; user=$identity.Name; sid=$sid; networks=$networks; sshPorts=$ssh.ports; checks=$checks.ToArray(); errors=@($checks | Where-Object state -eq 'error').Count; warnings=@($checks | Where-Object state -eq 'warning').Count }
}
function Install-Ssh {
    Require-Admin
    $svc = Get-Service sshd -ErrorAction SilentlyContinue
    if (-not $svc) {
        Trace '安装 OpenSSH Server（Windows 可选功能，可能需要数分钟）…'
        $result = Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
        if ($result.RestartNeeded) { throw 'OpenSSH 安装已完成，但 Windows 要求重新启动。请重启后再次运行安装 / 修复 SSH。' }
    }
    $ssh = Get-SshInfo
    $config = Join-Path $env:ProgramData 'ssh\sshd_config'
    if (-not (Test-Path -LiteralPath $config)) {
        $defaultConfig = Join-Path (Split-Path $ssh.binary) 'sshd_config_default'
        if (-not (Test-Path -LiteralPath $defaultConfig)) { throw '找不到 OpenSSH 默认配置，请修复 Windows OpenSSH Server 可选功能。' }
        New-Item -ItemType Directory -Force -Path (Split-Path $config) | Out-Null
        Copy-Item -LiteralPath $defaultConfig -Destination $config
    }
    # A fresh optional-feature install may not yet have generated host keys.
    $keygen = Join-Path (Split-Path $ssh.binary) 'ssh-keygen.exe'
    $generated = & $keygen -A 2>&1
    if ($LASTEXITCODE -ne 0) { throw "无法生成缺失的 SSH 主机密钥：$($generated -join ' ')" }
    $test = & $ssh.binary -t 2>&1
    if ($LASTEXITCODE -ne 0) { throw "sshd 配置验证失败，保留原配置：$($test -join ' ')" }
    Set-Service sshd -StartupType Automatic
    Start-Service sshd
    'SSH 服务已启动并设为自动启动。保留现有 sshd_config 和认证方式。'
}
function Repair-Firewall {
    Require-Admin
    $ssh = Get-SshInfo
    if (-not $ssh.service -or $ssh.service.Status -ne 'Running') { throw '请先安装并启动 SSH 服务。' }
    foreach ($port in $ssh.ports) {
        $name = "MoonlightCompanion-SSH-$port-Private"
        $existing = Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue
        if ($existing) { Remove-NetFirewallRule -Name $name }
        New-NetFirewallRule -Name $name -DisplayName "Moonlight Companion SSH ($port, private LAN)" -Direction Inbound -Action Allow -Protocol TCP -LocalPort $port -Program $ssh.binary -Profile Private,Domain -RemoteAddress LocalSubnet | Out-Null
    }
    '已创建仅允许专用 / 域网络、来源为 LocalSubnet 的 SSH 规则。公共网络仍不开放；请从 Mac 实测。'
}
function Set-PrivateNetwork {
    Require-Admin
    $index = 0
    if (-not [int]::TryParse("$($request.interfaceIndex)", [ref]$index) -or $index -le 0) { throw '请选择一个活动网络接口。' }
    $profile = Get-NetConnectionProfile -InterfaceIndex $index
    if ($profile.NetworkCategory -eq 'DomainAuthenticated') { throw '域网络由系统管理，无需设为专用网络。' }
    Set-NetConnectionProfile -InterfaceIndex $index -NetworkCategory Private
    "已将 $($profile.InterfaceAlias) [$index] 设为专用网络。"
}
function Stop-Agent {
    $sessions = @(Get-GuiSessions)
    foreach ($p in @(Get-AgentProcesses)) {
        $owner = Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid
        if ($owner.Sid -eq $sid) { Stop-Process -Id $p.ProcessId -Force; Trace "已停止辅助服务 PID $($p.ProcessId)。" }
    }
}
function Start-Agent {
    if (-not (Test-Path -LiteralPath $agentPath)) { throw '尚未部署辅助服务。' }
    $sessions = @(Get-GuiSessions)
    if (-not $sessions.Count) { throw '当前账户没有已登录的桌面会话。请登录 Windows 桌面后重试。' }
    if ($sessions.Count -gt 1) { throw '当前账户有多个桌面会话，请在目标桌面内运行工具，或先注销其他会话。' }
    $running = @(Get-AgentProcesses | Where-Object { $sessions -contains [int]$_.SessionId })
    if (-not $running.Count) {
        $psExe = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $arguments = '-NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $agentPath + '"'
        if (-not (Is-Admin) -and $sessions -contains [Diagnostics.Process]::GetCurrentProcess().SessionId) {
            Start-Process -FilePath $psExe -ArgumentList $arguments -WindowStyle Hidden | Out-Null
        } else {
            $taskName = 'MoonlightCompanionTool-Start-' + [guid]::NewGuid().ToString('N')
            try {
                $taskAction = New-ScheduledTaskAction -Execute $psExe -Argument $arguments
                $principal = New-ScheduledTaskPrincipal -UserId $sid -LogonType Interactive -RunLevel Limited
                Register-ScheduledTask -TaskName $taskName -Action $taskAction -Principal $principal | Out-Null
                Start-ScheduledTask -TaskName $taskName
                Start-Sleep -Seconds 2
            } finally { Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue }
        }
    }
    $settings = Read-Settings $settingsPath
    $port = [int]$settings.MoonlightClipboardMacToWindowsTcpPort
    for ($i=0; $i -lt 30; $i++) {
        $running = @(Get-AgentProcesses | Where-Object { $sessions -contains [int]$_.SessionId })
        $listen = @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue | Where-Object { $running.ProcessId -contains $_.OwningProcess })
        if ($running.Count -and ($listen.Count -or $settings.MoonlightClipboardTcp -notin @('yes','true','1','on'))) { return '辅助服务已在当前用户桌面启动，并验证了接收端口。' }
        Start-Sleep -Milliseconds 500
    }
    throw '启动后未能验证辅助服务接收端口。请查看日志，检查会话、端口占用或现有设置。'
}
function Write-AgentFiles([string]$folder) {
    if ([string]::IsNullOrWhiteSpace($AgentScript)) { throw 'EXE 中缺少辅助服务资源，请重新构建。' }
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $folder 'windows-clipboard-agent.ps1'), $AgentScript, $utf8)
    [IO.File]::WriteAllText((Join-Path $folder 'start-windows-clipboard-agent.vbs'), $AgentVbs, [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText((Join-Path $folder 'start-windows-clipboard-agent.cmd'), $AgentCmd, [Text.Encoding]::ASCII)
    $settings = Join-Path $folder 'windows-agent-settings.ps1'
    if (-not (Test-Path -LiteralPath $settings)) {
        $defaults = Read-Settings $settings
        $lines = @($defaults.Keys | Sort-Object | ForEach-Object { '$' + $_ + ' = "' + $defaults[$_] + '"' })
        [IO.File]::WriteAllLines($settings, $lines, $utf8)
    }
}
function Set-AgentStartup([string]$startup, [string]$folder, [bool]$enabled) {
    if ($enabled) {
        New-Item -ItemType Directory -Path $startup -Force | Out-Null
        # Same name as the Mac deployer; avoid multiple startup entries.
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut((Join-Path $startup 'Moonlight Clipboard Companion.lnk'))
        $shortcut.TargetPath = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $shortcut.Arguments = '-NoProfile -Sta -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $folder 'windows-clipboard-agent.ps1') + '"'
        $shortcut.WindowStyle = 7
        $shortcut.WorkingDirectory = $folder
        $shortcut.Save()
        foreach ($old in @('Moonlight Clipboard Sync.vbs','Moonlight Clipboard Companion.vbs')) { Remove-Item -LiteralPath (Join-Path $startup $old) -Force -ErrorAction SilentlyContinue }
    } else {
        foreach ($old in @('Moonlight Clipboard Sync.vbs','Moonlight Clipboard Companion.vbs','Moonlight Clipboard Companion.lnk')) { Remove-Item -LiteralPath (Join-Path $startup $old) -Force -ErrorAction SilentlyContinue }
    }
}
function Deploy-Agent {
    if ([string]::IsNullOrWhiteSpace($AgentScript)) { throw 'EXE 中缺少辅助服务资源，请重新构建。' }
    $sessions = @(Get-GuiSessions)
    if (-not $sessions.Count) { throw '请使用目标账户登录 Windows 桌面后再部署。' }
    if ($sessions.Count -gt 1) { throw '当前账户有多个桌面会话，请先注销其他会话后再部署。' }
    Trace '部署当前用户的辅助服务，保留已有设置…'
    Stop-Agent
    Write-AgentFiles $root
    Set-AgentStartup ([Environment]::GetFolderPath('Startup')) $root ($request.autostart -eq $true)
    Start-Agent
}
function Validate-Key([string]$text) {
    $lines = @($text -split '\r?\n' | Where-Object { $_.Trim() })
    if ($lines.Count -ne 1 -or $text -match 'PRIVATE KEY') { throw '仅接受一行 OpenSSH 公钥（.pub），不要选择或粘贴私钥。' }
    $parts = $lines[0].Trim() -split '\s+'
    if ($parts.Length -lt 2 -or $parts[0] -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh.com|sk-ecdsa-sha2-nistp256@openssh.com)$') { throw '不支持的公钥格式；请提供标准 OpenSSH 公钥。' }
    try { $bytes = [Convert]::FromBase64String($parts[1]) } catch { throw '公钥 Base64 无效。' }
    if ($bytes.Length -lt 12) { throw '公钥长度无效。' }
    $n = [int]$bytes[0]*16777216 + [int]$bytes[1]*65536 + [int]$bytes[2]*256 + [int]$bytes[3]
    if ($n -lt 1 -or $n -gt ($bytes.Length-4) -or [Text.Encoding]::ASCII.GetString($bytes,4,$n) -ne $parts[0]) { throw '公钥算法与数据不匹配。' }
    [pscustomobject]@{ algorithm=$parts[0]; data=$parts[1]; line=($parts[0] + ' ' + $parts[1]) }
}
function Merge-Key([string]$existing, $key) {
    foreach ($line in ($existing -split '\r?\n')) {
        if ($line.TrimStart().StartsWith('#')) { continue }
        if ($line -match ('(?:^|\s)' + [regex]::Escape($key.algorithm) + '\s+' + [regex]::Escape($key.data) + '(?:\s|$)')) { return $existing }
    }
    return ($existing.TrimEnd("`r","`n") + "`r`n" + $key.line + "`r`n").TrimStart("`r","`n")
}
function Write-KeyFile([string]$destination, [bool]$adminFile, $key) {
    New-Item -ItemType Directory -Path (Split-Path $destination) -Force | Out-Null
    $originalBytes = if (Test-Path -LiteralPath $destination) { [IO.File]::ReadAllBytes($destination) } else { $null }
    $existing = if (Test-Path -LiteralPath $destination) { [IO.File]::ReadAllText($destination) } else { '' }
    $merged = Merge-Key $existing $key
    # Preserve the previous file and ACL until the replacement succeeds; no key text in logs.
    $oldAcl = if (Test-Path -LiteralPath $destination) { Get-Acl -LiteralPath $destination } else { $null }
    try {
        [IO.File]::WriteAllText($destination, $merged, (New-Object Text.UTF8Encoding($false)))
        $acl = New-Object Security.AccessControl.FileSecurity
        $acl.SetAccessRuleProtection($true, $false)
        $owner = New-Object Security.Principal.SecurityIdentifier($(if($adminFile){'S-1-5-32-544'}else{$sid}))
        $acl.SetOwner($owner)
        $sids = @('S-1-5-18','S-1-5-32-544')
        if (-not $adminFile) { $sids += $sid }
        foreach ($allowed in $sids) {
            $principal = New-Object Security.Principal.SecurityIdentifier($allowed)
            $rule = New-Object Security.AccessControl.FileSystemAccessRule($principal,'FullControl','Allow')
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $destination -AclObject $acl
    } catch {
        if ($oldAcl) { [IO.File]::WriteAllBytes($destination,$originalBytes); Set-Acl -LiteralPath $destination -AclObject $oldAcl }
        else { Remove-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue }
        throw
    }
}
function Import-Key {
    Require-Admin
    $key = Validate-Key "$($request.publicKey)"
    $keygen = Join-Path $env:WINDIR 'System32\OpenSSH\ssh-keygen.exe'
    if (-not (Test-Path $keygen)) { throw '请先安装 OpenSSH Server。' }
    $temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N') + '.pub')
    try {
        [IO.File]::WriteAllText($temp, $key.line, [Text.Encoding]::ASCII)
        $validation = & $keygen -l -f $temp 2>&1
        if ($LASTEXITCODE -ne 0) { throw 'ssh-keygen 拒绝此公钥；请检查文件是否完整。' }
    } finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    $ssh = Get-SshInfo
    $resolved=Resolve-KeyPath $ssh.keyTemplate
    $destination=$resolved.path
    Write-KeyFile $destination $resolved.adminFile $key
    "公钥已导入并去重，已设置 SID 权限。有效文件：$destination。请从 Mac 测试 SSH；没有修改密码认证设置。"
}
function Self-Test {
    $passed = New-Object 'Collections.Generic.List[string]'
    function Assert($condition, [string]$name) { if (-not $condition) { throw "自测失败：$name" }; $passed.Add($name) }
    Assert (Test-PortRange @('2200-2300') 2222) 'custom port range'
    Assert (-not (Test-PortRange @('22') 2222)) 'port mismatch'
    Assert (-not (Test-Profile 'Private' 'Public')) 'public/private mismatch'
    Assert (Test-Profile 'Private, Domain' 'DomainAuthenticated') 'domain profile'
    Assert ((Resolve-KeyPath '__PROGRAMDATA__/ssh/administrators_authorized_keys').adminFile) 'administrator authorized keys path'
    Assert (-not (Resolve-KeyPath '.ssh/authorized_keys').adminFile) 'standard user authorized keys path'
    $rejected=$false; try { Resolve-KeyPath '/custom/file .ssh/authorized_keys' | Out-Null } catch { $rejected=$true }; Assert $rejected 'refuse ambiguous custom key paths'
    $algorithm = 'ssh-ed25519'; $nameBytes=[Text.Encoding]::ASCII.GetBytes($algorithm)
    $bytes = New-Object byte[] (4+$nameBytes.Length+4+32)
    $bytes[3]=$nameBytes.Length; [Array]::Copy($nameBytes,0,$bytes,4,$nameBytes.Length); $bytes[7+$nameBytes.Length]=32
    $key = Validate-Key ($algorithm+' '+[Convert]::ToBase64String($bytes))
    Assert ((Merge-Key ($key.line+' first-comment') $key) -eq ($key.line+' first-comment')) 'key deduplication'
    Assert ((Merge-Key '# existing comment' $key).Contains('# existing comment')) 'preserve existing keys'
    Assert ((Merge-Key ('# '+$key.line) $key) -ne ('# '+$key.line)) 'comment is not an authorized key'
    $rejected=$false; try { Validate-Key '-----BEGIN OPENSSH PRIVATE KEY-----' | Out-Null } catch { $rejected=$true }; Assert $rejected 'reject private key'
    $temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')+'.ps1')
    try {
        [IO.File]::WriteAllText($temp, '$MoonlightCapsLockHangulTcpPort = "49999"' + "`n" + 'throw "must not execute"')
        $settings=Read-Settings $temp
        Assert ($settings.MoonlightCapsLockHangulTcpPort -eq '49999') 'parse existing settings without execution'
        Assert ($settings.MoonlightClipboardMacToWindowsTcpPort -eq '47331') 'missing settings defaults'
    } finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    $sandbox=Join-Path ([IO.Path]::GetTempPath()) ('CompanionToolTest-'+[guid]::NewGuid().ToString('N'))
    try {
        $folder=Join-Path $sandbox 'agent with spaces'
        Write-AgentFiles $folder
        Assert (([IO.File]::ReadAllText((Join-Path $folder 'windows-clipboard-agent.ps1'))) -eq $AgentScript) 'embedded agent deployed intact'
        $settings=Join-Path $folder 'windows-agent-settings.ps1'
        Assert ((Read-Settings $settings).MoonlightClipboardMacToWindowsTcpPort -eq '47331') 'fresh deployment settings'
        $custom='$MoonlightClipboardMacToWindowsTcpPort = "49999"' + "`r`n# custom settings"
        [IO.File]::WriteAllText($settings,$custom,$utf8)
        $before=[Convert]::ToBase64String([IO.File]::ReadAllBytes($settings))
        Write-AgentFiles $folder
        Assert ([Convert]::ToBase64String([IO.File]::ReadAllBytes($settings)) -eq $before) 'update preserves settings bytes'
        $startup=Join-Path $sandbox 'startup'
        New-Item -ItemType Directory -Path $startup | Out-Null
        [IO.File]::WriteAllText((Join-Path $startup 'Moonlight Clipboard Companion.vbs'),'fixture')
        Set-AgentStartup $startup $folder $true
        Set-AgentStartup $startup $folder $true
        Assert (@(Get-ChildItem -LiteralPath $startup).Count -eq 1) 'startup migration and deduplication'
        $shell=New-Object -ComObject WScript.Shell
        $link=$shell.CreateShortcut((Join-Path $startup 'Moonlight Clipboard Companion.lnk'))
        Assert ($link.Arguments.Contains('"'+(Join-Path $folder 'windows-clipboard-agent.ps1')+'"')) 'startup path with spaces is quoted'
        Set-AgentStartup $startup $folder $false
        Assert (@(Get-ChildItem -LiteralPath $startup).Count -eq 0) 'disable startup'
        $keyFile=Join-Path $sandbox 'synthetic_authorized_keys'
        Write-KeyFile $keyFile $false $key
        Write-KeyFile $keyFile $false $key
        Assert (@([IO.File]::ReadAllLines($keyFile) | Where-Object { $_ -eq $key.line }).Count -eq 1) 'key file import idempotence'
        $acl=Get-Acl -LiteralPath $keyFile
        $actualSids=@($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value })
        Assert ($acl.AreAccessRulesProtected -and $actualSids.Count -eq 3 -and $actualSids -contains $sid) 'standard user key ACL'
        if (Is-Admin) {
            Write-KeyFile $keyFile $true $key
            $acl=Get-Acl -LiteralPath $keyFile
            $actualSids=@($acl.Access | ForEach-Object { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value })
            Assert ($acl.AreAccessRulesProtected -and $actualSids.Count -eq 2 -and $actualSids -notcontains $sid) 'administrator key ACL'
        }
    } finally { Remove-Item -LiteralPath $sandbox -Recurse -Force -ErrorAction SilentlyContinue }
    [pscustomobject]@{ ok=$true; action='self-test'; passed=$passed.ToArray() }
}
try {
    Assert-User
    $result = switch ($Action) {
        'diagnose' { Diagnose }
        'self-test' { Self-Test }
        'install-ssh' { Install-Ssh }
        'repair-firewall' { Repair-Firewall }
        'private-network' { Set-PrivateNetwork }
        'deploy-agent' { Deploy-Agent }
        'start-agent' { Start-Agent }
        'restart-agent' { Stop-Agent; Start-Agent }
        'stop-agent' { Stop-Agent; '辅助服务已停止。' }
        'import-key' { Import-Key }
        default { throw "未知操作：$Action" }
    }
    if ($result -is [string]) { $result = [pscustomobject]@{ ok=$true; action=$Action; message=$result } }
    ConvertTo-Json -InputObject $result -Depth 10 -Compress
} catch {
    ConvertTo-Json -InputObject ([pscustomobject]@{ ok=$false; action=$Action; message=$_.Exception.Message }) -Compress
}
