# Rebuild InstantReplayChecker.exe from source with the .NET Framework C# compiler.
# Run from the repository root on Windows:
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\build.ps1
#
# The current exe is a .NET Framework 4 WinExe that:
#   - references System.Management.Automation 3.0.0.0
#   - embeds the three PowerShell scripts as public manifest resources named after the files
#   - uses nvidia.ico as the Win32 icon
#   - prefers those embedded scripts at runtime (loose copies next to the exe are a fallback)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $Root

function Find-Csc {
    $candidates = @(
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'),
        (Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    throw 'Could not find the .NET Framework csc.exe. Install .NET Framework 4.x (included with Windows) and try again.'
}

function Find-SmaReference {
    $candidates = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Reference Assemblies\Microsoft\WindowsPowerShell\3.0\System.Management.Automation.dll'),
        (Join-Path $env:ProgramFiles 'Reference Assemblies\Microsoft\WindowsPowerShell\3.0\System.Management.Automation.dll'),
        (Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation\v4.0_3.0.0.0__31bf3856ad364e35\System.Management.Automation.dll'),
        (Join-Path $env:WINDIR 'assembly\GAC_MSIL\System.Management.Automation\1.0.0.0__31bf3856ad364e35\System.Management.Automation.dll')
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c)) { return $c }
    }
    throw 'Could not find System.Management.Automation.dll. Windows PowerShell 5.1 must be installed.'
}

$csc = Find-Csc
$sma = Find-SmaReference
$cs = Join-Path $Root 'source\InstantReplayChecker.cs'
$icon = Join-Path $Root 'nvidia.ico'
$out = Join-Path $Root 'InstantReplayChecker.exe'
$scripts = @(
    'InstantReplayChecker.ps1',
    'InstantReplayWatcher.ps1',
    'InstantReplayNotify.ps1'
)

foreach ($required in @($cs, $icon) + ($scripts | ForEach-Object { Join-Path $Root "source\$_" })) {
    if (-not (Test-Path -LiteralPath $required)) { throw "Missing required file: $required" }
}

$resourceArgs = foreach ($name in $scripts) {
    '/resource:{0},{1}' -f (Join-Path $Root "source\$name"), $name
}

$cscArgs = @(
    '/nologo',
    '/target:winexe',
    '/platform:anycpu',
    '/optimize-',
    "/out:$out",
    "/win32icon:$icon",
    "/reference:$sma"
) + $resourceArgs + @($cs)

Write-Host "Compiler: $csc"
Write-Host "PowerShell reference: $sma"
Write-Host "Output: $out"
& $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "csc.exe failed with exit code $LASTEXITCODE" }

# Confirm the rebuilt exe contains the three scripts under the names the host loads.
$asm = [System.Reflection.Assembly]::LoadFile($out)
foreach ($name in $scripts) {
    $stream = $asm.GetManifestResourceStream($name)
    if (-not $stream) { throw "Rebuilt exe is missing embedded resource $name" }
    $stream.Dispose()
    Write-Host "Embedded resource OK: $name"
}

Write-Host "Built $out"
