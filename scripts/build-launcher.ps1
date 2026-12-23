param(
    [Parameter(Mandatory = $true)]
    [string] $Source,

    [Parameter(Mandatory = $true)]
    [string] $Output,

    [Parameter(Mandatory = $true)]
    [string] $Icon,

    [Parameter(Mandatory = $true)]
    [string] $Version
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$sourcePath = (Resolve-Path -LiteralPath $Source).Path
$iconPath = (Resolve-Path -LiteralPath $Icon).Path
$outputPath = [System.IO.Path]::GetFullPath($Output)
$outputDirectory = Split-Path -Parent $outputPath
New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null

if ($Version -notmatch '^\d+(\.\d+){1,3}$') {
    throw "Invalid launcher version '$Version'. Expected 2 to 4 numeric parts."
}

$parts = @($Version.Split('.') | ForEach-Object { [int]$_ })
while ($parts.Count -lt 4) { $parts += 0 }
$version4 = ($parts -join '.')
$versionComma = ($parts -join ',')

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
$localIcon = Join-Path $buildDirectory 'Telegram.ico'
Copy-Item -LiteralPath $iconPath -Destination $localIcon -Force

$resourcePath = Join-Path $buildDirectory 'launcher.rc'
$resourceSource = @"
1 ICON "Telegram.ico"

1 VERSIONINFO
FILEVERSION $versionComma
PRODUCTVERSION $versionComma
FILEFLAGSMASK 0x3fL
FILEFLAGS 0x0L
FILEOS 0x40004L
FILETYPE 0x1L
FILESUBTYPE 0x0L
BEGIN
    BLOCK "StringFileInfo"
    BEGIN
        BLOCK "040904b0"
        BEGIN
            VALUE "CompanyName", "Unigram"
            VALUE "FileDescription", "Unigram Portable Launcher"
            VALUE "FileVersion", "$version4"
            VALUE "InternalName", "Telegram"
            VALUE "OriginalFilename", "Telegram.exe"
            VALUE "ProductName", "Unigram Portable"
            VALUE "ProductVersion", "$version4"
        END
    END
    BLOCK "VarFileInfo"
    BEGIN
        VALUE "Translation", 0x409, 1200
    END
END
"@
[System.IO.File]::WriteAllText($resourcePath, $resourceSource + [Environment]::NewLine, [System.Text.Encoding]::ASCII)

$compiledResource = Join-Path $buildDirectory 'launcher.res'

$scriptPath = Join-Path $buildDirectory 'build.cmd'
$lines = @(
    '@echo off'
    "call `"$vcvars`" >nul"
    "rc /nologo /fo `"$compiledResource`" `"$resourcePath`" || exit /b 1"
    "cl /nologo /O2 /MT /EHsc /std:c++17 /DUNICODE /D_UNICODE `"$sourcePath`" /Fe:`"$outputPath`" /link /SUBSYSTEM:WINDOWS /ENTRY:wWinMainCRTStartup /OUT:`"$outputPath`" `"$compiledResource`" shell32.lib user32.lib || exit /b 1"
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

$bytes = [System.IO.File]::ReadAllBytes($outputPath)
if ($bytes.Length -lt 0x100 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
    throw "Built launcher is not a valid PE file: $outputPath"
}

$peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
if ([BitConverter]::ToUInt32($bytes, $peOffset) -ne 0x00004550) {
    throw "Built launcher has no valid PE header: $outputPath"
}

$optionalHeader = $peOffset + 24
$magic = [BitConverter]::ToUInt16($bytes, $optionalHeader)
$dataDirectory = if ($magic -eq 0x20B) { $optionalHeader + 112 } elseif ($magic -eq 0x10B) { $optionalHeader + 96 } else { throw 'Unexpected PE optional header magic.' }
$resourceRva = [BitConverter]::ToUInt32($bytes, $dataDirectory + 16)
$resourceSize = [BitConverter]::ToUInt32($bytes, $dataDirectory + 20)
if ($resourceRva -eq 0 -or $resourceSize -eq 0) {
    throw "Built launcher has no embedded icon/version resources: $outputPath"
}

$fileVersion = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($outputPath)
if ($fileVersion.FileVersion -notlike "$version4*") {
    throw "Launcher version resource mismatch: expected $version4, got '$($fileVersion.FileVersion)'."
}

Write-Host "Built portable launcher $version4 with embedded icon: $outputPath"
