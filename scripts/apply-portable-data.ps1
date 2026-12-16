param(
    [Parameter(Mandatory = $true)]
    [string] $SourceRoot,

    [switch] $VerifyOnly
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$managedPath = Join-Path $SourceRoot 'Telegram\Common\AppPaths.cs'
$nativePath = Join-Path $SourceRoot 'Telegram.Native\AppModelPaths.h'

foreach ($path in @($managedPath, $nativePath)) {
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Portable data check failed: expected file not found at $path."
    }
}

function Read-NormalizedText {
    param([string] $Path)

    return [System.IO.File]::ReadAllText($Path).Replace("`r`n", "`n").Replace("`r", "`n")
}

function Write-NormalizedText {
    param([string] $Path, [string] $Text)

    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}

function Assert-Contains {
    param([string] $Text, [string] $Needle, [string] $Message)

    if (-not $Text.Contains($Needle, [System.StringComparison]::Ordinal)) {
        throw $Message
    }
}

function Assert-NotContains {
    param([string] $Text, [string] $Needle, [string] $Message)

    if ($Text.Contains($Needle, [System.StringComparison]::Ordinal)) {
        throw $Message
    }
}

$managedOld = @'
            var path = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                RootName,
                name);
'@

$managedNew = @'
#if DEBUG
            var path = Path.Combine(InstalledPath, "Data.Debug", name);
#else
            var path = Path.Combine(InstalledPath, "Data", name);
#endif
'@

$nativeOld = @'
            inline hstring ContainerFolder(std::wstring_view name)
            {
                wchar_t* local;
                check_hresult(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local));

                std::wstring path(local);
                CoTaskMemFree(local);

                // A debug build's own profile: see AppPaths.RootName.
#ifdef _DEBUG
                path.append(L"\\TelegramFZ-LLC.Windows.Debug\\").append(name);
#else
                path.append(L"\\TelegramFZ-LLC.Windows\\").append(name);
#endif

                // The managed half creates these on the way up and gets there first, but this
                // must not depend on the order the two halves happen to start in.
                SHCreateDirectoryEx(nullptr, path.c_str(), nullptr);

                return hstring(path);
            }
'@

$nativeNew = @'
            inline hstring ContainerFolder(std::wstring_view name)
            {
                std::wstring path(ModuleFolder().c_str());

#ifdef _DEBUG
                path.append(L"\\Data.Debug\\").append(name);
#else
                path.append(L"\\Data\\").append(name);
#endif

                // The managed half creates these on the way up and gets there first, but this
                // must not depend on the order the two halves happen to start in.
                SHCreateDirectoryEx(nullptr, path.c_str(), nullptr);

                return hstring(path);
            }
'@

$managed = Read-NormalizedText $managedPath
$native = Read-NormalizedText $nativePath

if (-not $VerifyOnly) {
    if (-not $managed.Contains($managedOld, [System.StringComparison]::Ordinal)) {
        throw 'Portable data patch no longer applies to Telegram/Common/AppPaths.cs. Inspect EnsureFolder and update scripts/apply-portable-data.ps1.'
    }

    if (-not $native.Contains($nativeOld, [System.StringComparison]::Ordinal)) {
        throw 'Portable data patch no longer applies to Telegram.Native/AppModelPaths.h. Inspect ContainerFolder and update scripts/apply-portable-data.ps1.'
    }

    $managed = $managed.Replace($managedOld, $managedNew, [System.StringComparison]::Ordinal)
    $native = $native.Replace($nativeOld, $nativeNew, [System.StringComparison]::Ordinal)

    Write-NormalizedText $managedPath $managed
    Write-NormalizedText $nativePath $native
}

# These assertions are the per-build guard requested for upstream changes. They fail the build
# rather than silently publishing a portable package that writes back into LocalAppData.
Assert-Contains $managed 'Path.Combine(InstalledPath, "Data.Debug", name);' 'Managed debug data root was not moved beside the executable.'
Assert-Contains $managed 'Path.Combine(InstalledPath, "Data", name);' 'Managed release data root was not moved beside the executable.'
Assert-Contains $managed 'EnsureFolder("LocalState")' 'Managed LocalState root is missing or was renamed upstream.'
Assert-Contains $managed 'EnsureFolder("LocalCache")' 'Managed LocalCache root is missing or was renamed upstream.'
Assert-Contains $managed 'EnsureFolder("TempState")' 'Managed TempState root is missing or was renamed upstream.'
Assert-NotContains $managed 'Environment.SpecialFolder.LocalApplicationData' 'Managed code still resolves data through LocalApplicationData.'

Assert-Contains $native 'std::wstring path(ModuleFolder().c_str());' 'Native data root is not anchored to the executable folder.'
Assert-Contains $native 'path.append(L"\\Data.Debug\\").append(name);' 'Native debug data root was not moved beside the executable.'
Assert-Contains $native 'path.append(L"\\Data\\").append(name);' 'Native release data root was not moved beside the executable.'
Assert-Contains $native 'details::ContainerFolder(L"LocalState")' 'Native LocalState root is missing or was renamed upstream.'
Assert-Contains $native 'details::ContainerFolder(L"TempState")' 'Native TempState root is missing or was renamed upstream.'
Assert-NotContains $native 'FOLDERID_LocalAppData' 'Native code still resolves data through LocalAppData.'
Assert-NotContains $native 'TelegramFZ-LLC.Windows' 'Native code still contains the old LocalAppData folder name.'

Write-Host 'Portable data patch verified: LocalState, LocalCache and TempState resolve beside Telegram.exe under Data.'
