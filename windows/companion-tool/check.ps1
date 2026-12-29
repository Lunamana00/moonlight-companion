param([string]$OutputDirectory = (Join-Path $PSScriptRoot '..\..\dist\windows-tool'))
$ErrorActionPreference = 'Stop'
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
foreach ($file in @('CompanionTool.ps1','build.ps1','check.ps1')) {
    $tokens=$null; $errors=$null
    [Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot $file),[ref]$tokens,[ref]$errors) | Out-Null
    if ($errors.Count) { throw ($file+': '+(($errors | ForEach-Object Message) -join '; ')) }
}
& (Join-Path $PSScriptRoot 'build.ps1') -OutputDirectory $OutputDirectory
$exe=Join-Path $OutputDirectory 'Moonlight-Companion-Windows-Tool.exe'
$verification=Join-Path $OutputDirectory 'verification'
New-Item -ItemType Directory -Force -Path $verification | Out-Null
foreach ($case in @('self-test','ui-self-test')) {
    $output=Join-Path $verification ($case+'.json')
    $arguments=if($case -eq 'self-test'){'self-test --json'}else{'--ui-self-test --screenshot "'+(Join-Path $verification 'ui.png')+'"'}
    $arguments+=' --output "'+$output+'"'
    $process=Start-Process -FilePath $exe -ArgumentList $arguments -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "${case} failed: $([IO.File]::ReadAllText($output))" }
    $result=ConvertFrom-Json ([IO.File]::ReadAllText($output))
    if (-not $result.ok) { throw "${case} failed" }
    Write-Output ("{0}: {1} checks passed" -f $case,$result.passed.Count)
}
$admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($admin) {
    # Exercise the admin worker transport with a deliberately wrong SID. The account
    # guard must reject the request before any system action is reached.
    $name='MoonlightCompanionTool-'+[guid]::NewGuid().ToString('N')
    $pipe=New-Object IO.Pipes.NamedPipeServerStream($name,[IO.Pipes.PipeDirection]::In,1,[IO.Pipes.PipeTransmissionMode]::Byte,[IO.Pipes.PipeOptions]::Asynchronous)
    try {
        $pending=$pipe.BeginWaitForConnection($null,$null)
        $request=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('{"expectedSid":"S-1-0-0"}'))
        $worker=Start-Process -FilePath $exe -ArgumentList "--worker install-ssh --pipe $name --request $request" -PassThru
        if (-not $pending.AsyncWaitHandle.WaitOne(15000)) { throw 'Worker did not connect.' }
        $pipe.EndWaitForConnection($pending)
        $reader=New-Object IO.StreamReader($pipe,[Text.Encoding]::UTF8)
        $response=$reader.ReadToEnd()
        $worker.WaitForExit()
        $line=@($response -split '\r?\n' | Where-Object { $_.StartsWith('R:') })
        if ($line.Count -ne 1) { throw 'Worker response missing.' }
        $result=ConvertFrom-Json $line[0].Substring(2)
        if ($result.ok -or $worker.ExitCode -ne 1 -or $result.message -notmatch 'UAC') { throw 'Cross-account guard did not reject request.' }
        Write-Output 'worker: named-pipe transport and cross-account rejection passed'
    } finally { $pipe.Dispose() }
}
Write-Output 'All checks passed. No system configuration, agent processes, or credentials were changed.'
