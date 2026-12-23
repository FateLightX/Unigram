param(
    [Parameter(Mandatory = $true)]
    [string] $Root,

    [switch] $Force,
    [switch] $CheckOnly,
    [switch] $Offline
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Repository = 'FateLightX/Unigram'
$ReleasePattern = '^portable-auto-(\d+(?:\.\d+){1,3})$'
$CheckIntervalHours = 6

$Root = [System.IO.Path]::GetFullPath($Root)
$DataRoot = Join-Path $Root 'Data'
$StatePath = Join-Path $DataRoot 'update-state.json'
$LogPath = Join-Path $DataRoot 'update.log'
$AppDirectory = Join-Path $Root 'app'
$AppExecutable = Join-Path $AppDirectory 'Telegram.exe'
$VersionPath = Join-Path $AppDirectory 'version.json'
$OldAppDirectory = Join-Path $Root 'app.old'
$WorkDirectory = Join-Path $Root '.update'
$WebViewFolderName = 'Telegram.exe.WebView2'
$WebViewBackup = Join-Path $Root '.webview2-backup'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Write-UpdateLog {
    param([string] $Message)

    try {
        [System.IO.Directory]::CreateDirectory($DataRoot) | Out-Null
        $line = '{0:o} {1}{2}' -f [DateTime]::UtcNow, $Message, [Environment]::NewLine
        [System.IO.File]::AppendAllText($LogPath, $line, $Utf8NoBom)
    }
    catch { }
}

function Read-JsonFile {
    param([string] $Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return $null
    }

    try {
        return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    }
    catch {
        return $null
    }
}

function Get-MetadataVersion {
    param($Metadata)

    if ($null -eq $Metadata -or [string]::IsNullOrWhiteSpace([string]$Metadata.version)) {
        return $null
    }

    try {
        return [version]$Metadata.version
    }
    catch {
        return $null
    }
}

function Get-MetadataScheme {
    param($Metadata)

    if ($null -eq $Metadata) {
        return ''
    }

    return [string]$Metadata.scheme
}

function Save-UpdateState {
    param([version] $Version)

    try {
        [System.IO.Directory]::CreateDirectory($DataRoot) | Out-Null
        $state = [ordered]@{
            lastCheckedUtc = [DateTime]::UtcNow.ToString('o')
            version        = $Version.ToString()
        }
        [System.IO.File]::WriteAllText($StatePath, ($state | ConvertTo-Json -Compress), $Utf8NoBom)
    }
    catch { }
}

function Get-Sha256 {
    param([string] $Path)

    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Test-AppRunning {
    $target = [System.IO.Path]::GetFullPath($AppExecutable)

    foreach ($process in @(Get-Process -Name Telegram -ErrorAction SilentlyContinue)) {
        try {
            $path = $process.Path
            if ($path -and [string]::Equals([System.IO.Path]::GetFullPath($path), $target, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
        catch { }
    }

    return $false
}

function Repair-PreviousUpdate {
    if (-not (Test-Path -LiteralPath $AppDirectory) -and (Test-Path -LiteralPath $OldAppDirectory)) {
        Move-Item -LiteralPath $OldAppDirectory -Destination $AppDirectory
        Write-UpdateLog 'Restored app directory left by an interrupted update.'
    }

    $webViewCurrent = Join-Path $AppDirectory $WebViewFolderName
    if ((Test-Path -LiteralPath $AppDirectory) -and
        -not (Test-Path -LiteralPath $webViewCurrent) -and
        (Test-Path -LiteralPath $WebViewBackup)) {
        Move-Item -LiteralPath $WebViewBackup -Destination $webViewCurrent
        Write-UpdateLog 'Restored WebView2 profile left by an interrupted update.'
    }
}

if (-not $CheckOnly -and -not $Offline) {
    Repair-PreviousUpdate
}

$localMetadata = Read-JsonFile $VersionPath
$localVersion = Get-MetadataVersion $localMetadata
$localScheme = Get-MetadataScheme $localMetadata
$localVersionCommit = [string]$localMetadata.commit
if ($null -eq $localVersion) {
    $localVersion = [version]'0.0.0.0'
}

if ($CheckOnly -and $Offline) {
    Write-Output "local=$localVersion scheme=$localScheme"
    exit 0
}

if (-not $CheckOnly -and -not $Force) {
    $state = Read-JsonFile $StatePath
    if ($null -ne $state -and -not [string]::IsNullOrWhiteSpace([string]$state.lastCheckedUtc)) {
        try {
            $stored = $state.lastCheckedUtc
            if ($stored -is [DateTime]) {
                $lastChecked = $stored.ToUniversalTime()
            }
            else {
                $lastChecked = [DateTime]::Parse(
                    [string]$stored,
                    [System.Globalization.CultureInfo]::InvariantCulture,
                    [System.Globalization.DateTimeStyles]::RoundtripKind).ToUniversalTime()
            }

            if (([DateTime]::UtcNow - $lastChecked).TotalHours -lt $CheckIntervalHours) {
                exit 0
            }
        }
        catch { }
    }
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $headers = @{ 'User-Agent' = 'UnigramPortableUpdater/1.0' }
    $releases = @(Invoke-RestMethod `
        -Uri "https://api.github.com/repos/$Repository/releases?per_page=20" `
        -Headers $headers `
        -TimeoutSec 20)

    $candidate = $null
    foreach ($release in $releases) {
        if ($release.draft -or $release.prerelease) {
            continue
        }

        $match = [regex]::Match([string]$release.tag_name, $ReleasePattern)
        if (-not $match.Success) {
            continue
        }

        try {
            $candidateVersion = [version]$match.Groups[1].Value
        }
        catch {
            continue
        }

        $candidateCommit = ''
        if ($null -ne $release.target_commitish -and [string]$release.target_commitish -match '^[0-9a-fA-F]{40}$') {
            $candidateCommit = [string]$release.target_commitish
        }

        if ($null -eq $candidate -or $candidateVersion -gt $candidate.Version -or
            ($candidateVersion -eq $candidate.Version -and $candidateCommit -eq $localVersionCommit)) {
            $candidate = [pscustomobject]@{
                Release = $release
                Version = $candidateVersion
                Commit  = $candidateCommit
            }
        }
    }

    if ($null -eq $candidate) {
        if ($CheckOnly) { Write-Output "local=$localVersion remote=none" }
        else { Save-UpdateState $localVersion }
        exit 0
    }

    $release = $candidate.Release
    $assets = @($release.assets)
    $versionAsset = $assets | Where-Object { $_.name -eq 'version.json' -and $_.state -eq 'uploaded' } | Select-Object -First 1
    $packageAsset = $assets | Where-Object { $_.name -eq 'Unigram-Portable-x64.zip' -and $_.state -eq 'uploaded' } | Select-Object -First 1
    $checksumAsset = $assets | Where-Object { $_.name -eq 'Unigram-Portable-x64.zip.sha256' -and $_.state -eq 'uploaded' } | Select-Object -First 1

    if ($null -eq $versionAsset -or $null -eq $packageAsset -or $null -eq $checksumAsset) {
        if ($CheckOnly) { Write-Output "local=$localVersion remote=incomplete tag=$($release.tag_name)" }
        else { Save-UpdateState $localVersion }
        exit 0
    }

    $remoteMetadata = Invoke-RestMethod `
        -Uri $versionAsset.browser_download_url `
        -Headers $headers `
        -TimeoutSec 20
    $remoteVersion = Get-MetadataVersion $remoteMetadata
    $remoteScheme = Get-MetadataScheme $remoteMetadata

    if ($null -eq $remoteVersion -or $remoteVersion -ne $candidate.Version -or $remoteScheme -ne 'upstream') {
        if ($CheckOnly) { Write-Output "local=$localVersion remote=invalid tag=$($release.tag_name)" }
        else { Save-UpdateState $localVersion }
        exit 0
    }

    if ($CheckOnly) {
        Write-Output "local=$localVersion remote=$remoteVersion tag=$($release.tag_name)"
        exit 0
    }

    if ($localScheme -eq 'upstream') {
        $localCommit = [string]$localMetadata.commit
        $remoteCommit = [string]$remoteMetadata.commit
        if ($remoteVersion -le $localVersion -and $remoteCommit -eq $localCommit) {
            Save-UpdateState $localVersion
            exit 0
        }
    }

    if ($localScheme -ne 'upstream' -and $remoteVersion -eq $localVersion -and
        ([string]$remoteMetadata.commit -eq [string]$localMetadata.commit)) {
        Save-UpdateState $localVersion
        exit 0
    }

    if (Test-AppRunning) {
        Write-UpdateLog "Deferred update to $remoteVersion because Unigram is already running."
        exit 0
    }

    $expectedHash = [string]$remoteMetadata.sha256
    if ([string]::IsNullOrWhiteSpace($expectedHash)) {
        $checksumText = (Invoke-WebRequest `
            -Uri $checksumAsset.browser_download_url `
            -Headers $headers `
            -UseBasicParsing `
            -TimeoutSec 20).Content
        $expectedHash = (($checksumText -split '\s+')[0])
    }
    $expectedHash = $expectedHash.Trim().ToLowerInvariant()

    if ($expectedHash -notmatch '^[0-9a-f]{64}$') {
        throw "Release $($release.tag_name) has an invalid SHA256 checksum."
    }

    if (Test-Path -LiteralPath $WorkDirectory) {
        Remove-Item -LiteralPath $WorkDirectory -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $WorkDirectory | Out-Null

    $packagePath = Join-Path $WorkDirectory 'package.zip'
    $stagedDirectory = Join-Path $WorkDirectory 'staged'

    Write-UpdateLog "Downloading Unigram $remoteVersion from $($release.tag_name)."
    Invoke-WebRequest `
        -Uri $packageAsset.browser_download_url `
        -Headers $headers `
        -OutFile $packagePath `
        -UseBasicParsing `
        -TimeoutSec 600

    $actualHash = Get-Sha256 $packagePath
    if ($actualHash -ne $expectedHash) {
        throw "Downloaded package hash $actualHash does not match $expectedHash."
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($packagePath, $stagedDirectory)

    $stagedApp = Join-Path $stagedDirectory 'app'
    if (-not (Test-Path -LiteralPath (Join-Path $stagedApp 'Telegram.exe')) -or
        -not (Test-Path -LiteralPath (Join-Path $stagedApp 'update.ps1'))) {
        throw 'Downloaded package does not contain the expected app payload.'
    }

    $stagedMetadata = Read-JsonFile (Join-Path $stagedApp 'version.json')
    $stagedVersion = Get-MetadataVersion $stagedMetadata
    if ($null -eq $stagedVersion -or $stagedVersion -ne $remoteVersion -or (Get-MetadataScheme $stagedMetadata) -ne 'upstream') {
        throw 'Downloaded package version or scheme does not match the release metadata.'
    }

    if (Test-Path -LiteralPath $OldAppDirectory) {
        Remove-Item -LiteralPath $OldAppDirectory -Recurse -Force
    }
    if (Test-Path -LiteralPath $WebViewBackup) {
        Remove-Item -LiteralPath $WebViewBackup -Recurse -Force
    }

    $appMoved = $false
    Move-Item -LiteralPath $AppDirectory -Destination $OldAppDirectory
    $appMoved = $true

    try {
        $oldWebView = Join-Path $OldAppDirectory $WebViewFolderName
        $hasWebView = Test-Path -LiteralPath $oldWebView
        if ($hasWebView) {
            Move-Item -LiteralPath $oldWebView -Destination $WebViewBackup
        }

        Move-Item -LiteralPath $stagedApp -Destination $AppDirectory

        if ($hasWebView) {
            $newWebView = Join-Path $AppDirectory $WebViewFolderName
            if (Test-Path -LiteralPath $newWebView) {
                Remove-Item -LiteralPath $newWebView -Recurse -Force
            }
            Move-Item -LiteralPath $WebViewBackup -Destination $newWebView
        }

        $stagedReadme = Join-Path $stagedDirectory 'PORTABLE-README.txt'
        if (Test-Path -LiteralPath $stagedReadme) {
            Copy-Item -LiteralPath $stagedReadme -Destination (Join-Path $Root 'PORTABLE-README.txt') -Force
        }

        Remove-Item -LiteralPath $OldAppDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }
    catch {
        if ($appMoved) {
            if (Test-Path -LiteralPath $AppDirectory) {
                Remove-Item -LiteralPath $AppDirectory -Recurse -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $OldAppDirectory) {
                Move-Item -LiteralPath $OldAppDirectory -Destination $AppDirectory
            }
            if (Test-Path -LiteralPath $WebViewBackup) {
                $restoredWebView = Join-Path $AppDirectory $WebViewFolderName
                if (-not (Test-Path -LiteralPath $restoredWebView)) {
                    Move-Item -LiteralPath $WebViewBackup -Destination $restoredWebView
                }
                else {
                    Remove-Item -LiteralPath $WebViewBackup -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
        throw
    }

    Save-UpdateState $remoteVersion
    Write-UpdateLog "Updated Unigram from $localVersion to $remoteVersion."
    exit 0
}
catch {
    Write-UpdateLog "Update check failed: $($_.Exception.Message)"

    if ($CheckOnly) {
        throw
    }

    if (-not $Force) {
        Save-UpdateState $localVersion
    }
    exit 0
}
finally {
    if (-not $CheckOnly -and (Test-Path -LiteralPath $WorkDirectory)) {
        Remove-Item -LiteralPath $WorkDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }
}
