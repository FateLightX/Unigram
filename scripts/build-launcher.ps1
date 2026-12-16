param(
    [Parameter(Mandatory = $true)]
    [string] $Source,

    [Parameter(Mandatory = $true)]
    [string] $Output
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$sourcePath = (Resolve-Path -LiteralPath $Source).Path
$outputPath = [System.IO.Path]::GetFullPath($Output)
$outputDirectory = Split-Path -Parent $outputPath
New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path -LiteralPath $vswhere)) {
    throw "vswhere.exe was not found at $vswhere."
}

$visualStudio = & $vswhere -latest -prerelease -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath | Select-Object -First 1
if (-not $visualStudio) {
    throw 'No Visual Studio installation with the x64 C++ build tools was found.'
}

$vcvars = Join-Path $visualStudio 'VC\Auxiliary\Build\vcvars64.bat'
if (-not (Test-Path -LiteralPath $vcvars)) {
    throw "vcvars64.bat was not found at $vcvars."
}

$buildDirectory = Join-Path ([System.IO.Path]::GetTempPath()) "unigram-launcher-build-$PID"
New-Item -ItemType Directory -Force -Path $buildDirectory | Out-Null

$scriptPath = Join-Path $buildDirectory 'build.cmd'
$lines = @(
    '@echo off'
    "call `"$vcvars`" >nul"
    "cl /nologo /O2 /MT /EHsc /std:c++17 /DUNICODE /D_UNICODE `"$sourcePath`" /Fe:`"$outputPath`" /link /SUBSYSTEM:WINDOWS /ENTRY:wWinMainCRTStartup /OUT:`"$outputPath`" shell32.lib user32.lib"
)
[System.IO.File]::WriteAllLines($scriptPath, $lines, [System.Text.Encoding]::ASCII)

Push-Location $buildDirectory
try {
    & cmd.exe /d /c $scriptPath
    if ($LASTEXITCODE -ne 0) {
        throw "Launcher compilation failed with exit code $LASTEXITCODE."
    }
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $buildDirectory -Recurse -Force -ErrorAction SilentlyContinue
}

if (-not (Test-Path -LiteralPath $outputPath)) {
    throw "Launcher compilation reported success but $outputPath was not created."
}

Write-Host "Built portable launcher: $outputPath"
