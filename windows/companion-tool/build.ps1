param([string]$OutputDirectory = (Join-Path $PSScriptRoot '..\..\dist\windows-tool'))
$ErrorActionPreference = 'Stop'
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Force -Path $OutputDirectory | Out-Null
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $compiler)) { $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $compiler)) { throw '找不到系统 .NET Framework C# 编译器。' }
$automation = [System.Management.Automation.PSObject].Assembly.Location
$out = Join-Path $OutputDirectory 'Moonlight-Companion-Windows-Tool.exe'
# Use a hand-drawn crescent icon, independent of external image packages.
Add-Type -AssemblyName System.Drawing
$bitmap = New-Object Drawing.Bitmap(256,256)
$g = [Drawing.Graphics]::FromImage($bitmap)
$g.SmoothingMode = 'AntiAlias'
$background = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(20,35,67))
$moon = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(207,227,255))
$accent = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(88,157,255))
$g.FillEllipse($background,0,0,256,256)
$g.FillEllipse($moon,43,35,177,177)
$g.FillEllipse($background,93,15,151,154)
$g.FillEllipse($accent,53,184,30,30)
$g.Dispose(); $background.Dispose(); $moon.Dispose(); $accent.Dispose()
$icon = Join-Path $OutputDirectory 'companion-tool.ico'
$png = New-Object IO.MemoryStream
$bitmap.Save($png,[Drawing.Imaging.ImageFormat]::Png)
$data=$png.ToArray()
$writer=New-Object IO.BinaryWriter([IO.File]::Create($icon))
$writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]1)
$writer.Write([byte]0); $writer.Write([byte]0); $writer.Write([byte]0); $writer.Write([byte]0)
$writer.Write([uint16]1); $writer.Write([uint16]32); $writer.Write([uint32]$data.Length); $writer.Write([uint32]22); $writer.Write($data)
$writer.Dispose(); $bitmap.Dispose(); $png.Dispose()
$compileArgs = @('/nologo','/target:winexe','/platform:anycpu','/optimize+','/warnaserror+',"/out:$out","/win32manifest:$(Join-Path $PSScriptRoot 'app.manifest')","/win32icon:$icon",
    '/reference:System.dll','/reference:System.Core.dll','/reference:System.Drawing.dll','/reference:System.Windows.Forms.dll','/reference:System.Web.Extensions.dll',"/reference:$automation",
    "/resource:$(Join-Path $PSScriptRoot 'CompanionTool.ps1'),backend.ps1",
    "/resource:$(Join-Path $repo 'windows\windows-clipboard-agent.ps1'),agent.ps1",
    "/resource:$(Join-Path $repo 'windows\start-windows-clipboard-agent.vbs'),agent.vbs",
    "/resource:$(Join-Path $repo 'windows\start-windows-clipboard-agent.cmd'),agent.cmd",
    (Join-Path $PSScriptRoot 'CompanionTool.cs'))
& $compiler @compileArgs
if ($LASTEXITCODE -ne 0) { throw 'C# 编译失败。' }
Remove-Item -LiteralPath $icon
$hash = (Get-FileHash -Algorithm SHA256 $out).Hash.ToLowerInvariant()
[IO.File]::WriteAllText(($out+'.sha256'), ($hash+'  '+[IO.Path]::GetFileName($out)+"`n"),(New-Object Text.UTF8Encoding($false)))
Write-Output $out
