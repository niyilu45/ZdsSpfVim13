[CmdletBinding()]
param(
    [string]$TargetProfile = $env:USERPROFILE,
    [switch]$SkipIntegrityCheck,
    [switch]$SkipVimValidation,
    [switch]$SkipPathUpdate,
    [switch]$SkipCapsCtrl
)

$ErrorActionPreference = "Stop"
Set-StrictMode -Version 2.0

function Get-Sha256 {
    param([Parameter(Mandatory = $true)][string]$Path)

    $stream = [System.IO.File]::OpenRead($Path)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha256.ComputeHash($stream)
        return ([System.BitConverter]::ToString($bytes)).Replace("-", "")
    }
    finally {
        $sha256.Dispose()
        $stream.Dispose()
    }
}

function Get-ExistingItem {
    param([Parameter(Mandatory = $true)][string]$Path)
    return Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
}

function Get-VimCapability {
    param([Parameter(Mandatory = $true)][string]$Path)

    $statePath = Join-Path ([System.IO.Path]::GetTempPath()) ("spf13-vim-probe-{0}.state" -f [guid]::NewGuid().ToString("N"))
    $statePathForVim = $statePath.Replace("'", "''").Replace("\", "/")
    $probeCommand = "call writefile([string(v:version), string(has('multi_byte')), string(exists('*job_start')), string(exists('*getpid')), string(has('patch-8.2.1066')), string(has('win32unix'))], '$statePathForVim')"
    $previousErrorActionPreference = $ErrorActionPreference
    $probeOutput = @()
    $probeExitCode = -1

    try {
        $ErrorActionPreference = "Continue"
        $probeOutput = @(& $Path "-Nu" "NONE" "-n" "-N" "-es" "-i" "NONE" "-c" $probeCommand "-c" "qa!" 2>&1)
        $probeExitCode = $LASTEXITCODE
    }
    catch {
        $probeOutput = @($_.Exception.Message)
    }
    finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
        return [PSCustomObject]@{
            Path = $Path
            Usable = $false
            Diagnostic = ((@($probeOutput | ForEach-Object { $_.ToString() }) -join " | ").Trim())
        }
    }

    try {
        $values = @(Get-Content -LiteralPath $statePath -Encoding UTF8)
    }
    finally {
        Remove-Item -LiteralPath $statePath -Force -ErrorAction SilentlyContinue
    }

    if ($values.Count -lt 6) {
        return [PSCustomObject]@{
            Path = $Path
            Usable = $false
            Diagnostic = "Vim returned an incomplete capability report (exit code $probeExitCode)."
        }
    }

    return [PSCustomObject]@{
        Path = $Path
        Usable = $true
        Version = [int]([string]$values[0]).Trim()
        MultiByte = ([int]([string]$values[1]).Trim()) -eq 1
        JobStart = ([int]([string]$values[2]).Trim()) -eq 1
        GetPid = ([int]([string]$values[3]).Trim()) -eq 1
        NewVimCompletionFallback = ([int]([string]$values[4]).Trim()) -eq 1
        Win32Unix = ([int]([string]$values[5]).Trim()) -eq 1
        ExitCode = $probeExitCode
    }
}

function Find-Vim {
    param(
        [string]$BundledInstallPath,
        [bool]$RequireCapsCtrl
    )

    $candidates = New-Object System.Collections.Generic.List[string]
    $commands = @(Get-Command vim.exe -All -ErrorAction SilentlyContinue)
    foreach ($command in $commands) {
        if (-not [string]::IsNullOrWhiteSpace($command.Source)) {
            $candidates.Add($command.Source)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($BundledInstallPath)) {
        $candidates.Add((Join-Path $BundledInstallPath "vim.exe"))
    }

    $programRoots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -Unique

    foreach ($programRoot in $programRoots) {
        $vimRoot = Join-Path $programRoot "Vim"
        if (Test-Path -LiteralPath $vimRoot) {
            Get-ChildItem -LiteralPath $vimRoot -Directory -Filter "vim*" -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending |
                ForEach-Object { $candidates.Add((Join-Path $_.FullName "vim.exe")) }
        }
    }

    $seen = @{}
    foreach ($candidate in $candidates) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            continue
        }

        $fullPath = [System.IO.Path]::GetFullPath($candidate)
        $candidateKey = $fullPath.ToUpperInvariant()
        if ($seen.ContainsKey($candidateKey)) {
            continue
        }
        $seen[$candidateKey] = $true

        $capability = Get-VimCapability -Path $fullPath
        if (-not $capability.Usable) {
            $diagnostic = if ([string]::IsNullOrWhiteSpace($capability.Diagnostic)) { "no diagnostic output" } else { $capability.Diagnostic }
            Write-Warning "Skipped Vim candidate (could not inspect): $fullPath -- $diagnostic"
            continue
        }

        $majorVersion = [int][Math]::Floor($capability.Version / 100)
        $minorVersion = $capability.Version % 100
        $features = @(
            $(if ($capability.MultiByte) { "+multi_byte" } else { "-multi_byte" }),
            $(if ($capability.JobStart) { "+job" } else { "-job" })
        ) -join ", "
        $reasons = New-Object System.Collections.Generic.List[string]
        if ($capability.Version -lt 704) {
            $reasons.Add("Vim 7.4 or newer is required by neosnippet")
        }
        if (-not $capability.MultiByte) {
            $reasons.Add("multi-byte/UTF-8 support is missing")
        }
        if ($RequireCapsCtrl -and ((-not $capability.JobStart) -or (-not $capability.GetPid))) {
            $reasons.Add("the default Caps-to-Ctrl helper requires +job and getpid()")
        }

        if ($reasons.Count -eq 0) {
            Write-Host "Selected Vim $majorVersion.$minorVersion ($features): $fullPath"
            return $capability
        }

        Write-Warning "Skipped incompatible Vim $majorVersion.$minorVersion ($features): $fullPath -- $($reasons -join '; ')"
    }

    return $null
}

function Get-StringSha256 {
    param([Parameter(Mandatory = $true)][string]$Value)

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Value)
        $hash = $sha256.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($hash)).Replace("-", "")
    }
    finally {
        $sha256.Dispose()
    }
}

function Write-CommitJournal {
    param(
        [Parameter(Mandatory = $true)][object]$Journal,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $temporaryPath = $Path + ".tmp"
    $json = $Journal | ConvertTo-Json -Depth 8
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($temporaryPath, $json, $encoding)
    Move-Item -LiteralPath $temporaryPath -Destination $Path -Force
}

function Remove-PathIfPresent {
    param([Parameter(Mandatory = $true)][string]$Path)

    if ($null -ne (Get-ExistingItem -Path $Path)) {
        Remove-Item -LiteralPath $Path -Force -Recurse
    }
}

function Test-ExactAllowedPath {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string[]]$AllowedPaths
    )

    $fullPath = [System.IO.Path]::GetFullPath($Path).TrimEnd("\")
    foreach ($allowedPath in $AllowedPaths) {
        if ($fullPath -ieq ([System.IO.Path]::GetFullPath($allowedPath).TrimEnd("\"))) {
            return $true
        }
    }
    return $false
}

function Recover-InterruptedInstall {
    param(
        [Parameter(Mandatory = $true)][string]$TransactionRoot,
        [Parameter(Mandatory = $true)][string]$ExpectedTargetProfile,
        [Parameter(Mandatory = $true)][string[]]$AllowedTargets,
        [Parameter(Mandatory = $true)][bool]$IsCurrentUserProfile
    )

    if (-not (Test-Path -LiteralPath $TransactionRoot)) {
        return
    }

    $completedMarker = Join-Path $TransactionRoot "completed.marker"
    if (Test-Path -LiteralPath $completedMarker -PathType Leaf) {
        Write-Host "Cleaning up files from a previously completed installation..."
        Remove-Item -LiteralPath $TransactionRoot -Force -Recurse
        return
    }

    $commitJournalPath = Join-Path $TransactionRoot "commit.json"
    if (-not (Test-Path -LiteralPath $commitJournalPath -PathType Leaf)) {
        Write-Host "Removing an incomplete staging area from an interrupted installation..."
        Remove-Item -LiteralPath $TransactionRoot -Force -Recurse
        return
    }

    Write-Warning "An interrupted installation was detected. Restoring the previous configuration before continuing..."
    try {
        $journal = Get-Content -LiteralPath $commitJournalPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }
    catch {
        throw "The interrupted-install journal is unreadable. To protect existing data, nothing was changed. Journal: $commitJournalPath"
    }

    if ([System.IO.Path]::GetFullPath([string]$journal.TargetProfile).TrimEnd("\") -ine $ExpectedTargetProfile.TrimEnd("\")) {
        throw "The interrupted-install journal does not belong to this user profile. Journal: $commitJournalPath"
    }

    $backupBase = [System.IO.Path]::GetFullPath((Join-Path $ExpectedTargetProfile "spf13-vim-backups")).TrimEnd("\")
    $backupRoot = [System.IO.Path]::GetFullPath([string]$journal.BackupRoot).TrimEnd("\")
    if (-not $backupRoot.StartsWith($backupBase + "\", [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "The interrupted-install journal contains an unsafe backup path. Journal: $commitJournalPath"
    }

    $entries = @($journal.Entries)
    for ($index = $entries.Count - 1; $index -ge 0; $index--) {
        $entry = $entries[$index]
        $target = [System.IO.Path]::GetFullPath([string]$entry.Target)
        $backup = [System.IO.Path]::GetFullPath([string]$entry.Backup)

        if (-not (Test-ExactAllowedPath -Path $target -AllowedPaths $AllowedTargets)) {
            throw "The interrupted-install journal contains an unsafe target path: $target"
        }
        if (-not $backup.StartsWith($backupRoot + "\", [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "The interrupted-install journal contains an unsafe backup item path: $backup"
        }

        if ([bool]$entry.OriginalExists) {
            if ($null -ne (Get-ExistingItem -Path $backup)) {
                Remove-PathIfPresent -Path $target
                $targetParent = Split-Path -Parent $target
                New-Item -ItemType Directory -Path $targetParent -Force | Out-Null
                Move-Item -LiteralPath $backup -Destination $target -Force
            }
        }
        else {
            Remove-PathIfPresent -Path $target
        }
    }

    if ([bool]$journal.RestoreUserPath -and $IsCurrentUserProfile) {
        [Environment]::SetEnvironmentVariable("Path", [string]$journal.OldUserPath, "User")
    }

    Remove-Item -LiteralPath $TransactionRoot -Force -Recurse
    if (Test-Path -LiteralPath $backupRoot) {
        $backupChildren = @(Get-ChildItem -LiteralPath $backupRoot -Force)
        if ($backupChildren.Count -eq 0) {
            Remove-Item -LiteralPath $backupRoot -Force
        }
    }
    Write-Host "The previous configuration was restored successfully."
    Write-Host ""
}

$packageRoot = $PSScriptRoot
$payloadArchive = Join-Path $packageRoot "payload.zip"
$configRoot = Join-Path $packageRoot "config"
$manifestPath = Join-Path $packageRoot "manifest.sha256"
$conEmuSetupPath = Join-Path $packageRoot "tools\conemu-vim.ps1"

if ([string]::IsNullOrWhiteSpace($TargetProfile)) {
    throw "The target user profile could not be determined."
}
$TargetProfile = [System.IO.Path]::GetFullPath($TargetProfile)

Write-Host "Package: $packageRoot"
Write-Host "Target user profile: $TargetProfile"
Write-Host ""

New-Item -ItemType Directory -Path $TargetProfile -Force | Out-Null

$isCurrentUserProfile = $TargetProfile.TrimEnd("\") -ieq $env:USERPROFILE.TrimEnd("\")
if ($isCurrentUserProfile -and -not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
    $localAppData = $env:LOCALAPPDATA
}
else {
    $localAppData = Join-Path $TargetProfile "AppData\Local"
}
$roamingAppData = if ($isCurrentUserProfile -and $env:APPDATA) { $env:APPDATA } else { Join-Path $TargetProfile "AppData\Roaming" }
$conEmuConfigs = @("ConEmu.xml", ".ConEmu.xml") | ForEach-Object { Join-Path $roamingAppData $_ }

$runtimeTarget = Join-Path $localAppData "Programs\spf13-vim\vim81"
$capsCtrlTarget = Join-Path $localAppData "Programs\spf13-vim\tools\capsctrl.exe"
$vimCapability = Find-Vim -BundledInstallPath $runtimeTarget -RequireCapsCtrl (-not [bool]$SkipCapsCtrl)
$installBundledVim = $null -eq $vimCapability
$vimExe = if ($installBundledVim) { $null } else { $vimCapability.Path }

$pluginTarget = Join-Path $TargetProfile ".vim"
$targetPaths = @(
    (Join-Path $TargetProfile "_vimrc"),
    (Join-Path $TargetProfile ".vimrc"),
    (Join-Path $TargetProfile ".vimrc.before"),
    (Join-Path $TargetProfile ".vimrc.bundles"),
    (Join-Path $TargetProfile ".vimrc.local"),
    $pluginTarget,
    $runtimeTarget,
    $capsCtrlTarget
) + $conEmuConfigs + @(".bashrc", ".bash_profile", ".bash_login", ".profile").ForEach({ Join-Path $TargetProfile $_ })
$transactionRoot = Join-Path $TargetProfile ".spf13-vim-install-transaction"
$stageRoot = Join-Path $transactionRoot "stage"
$commitJournalPath = Join-Path $transactionRoot "commit.json"
$completedMarker = Join-Path $transactionRoot "completed.marker"
$validationLog = Join-Path $TargetProfile "spf13-vim-install-error.log"

$mutexHash = (Get-StringSha256 -Value $TargetProfile.ToUpperInvariant()).Substring(0, 24)
$mutexName = "Local\spf13-vim-installer-$mutexHash"
$installMutex = New-Object System.Threading.Mutex($false, $mutexName)
$mutexAcquired = $false
try {
    $mutexAcquired = $installMutex.WaitOne(0)
}
catch [System.Threading.AbandonedMutexException] {
    $mutexAcquired = $true
}
if (-not $mutexAcquired) {
    $installMutex.Dispose()
    throw "Another spf13-vim installation is already running for this user profile."
}

$backupRoot = $null
$pathChanged = $false
$validationFailureDetailsPrinted = $false
try {
    Recover-InterruptedInstall -TransactionRoot $transactionRoot -ExpectedTargetProfile $TargetProfile -AllowedTargets $targetPaths -IsCurrentUserProfile $isCurrentUserProfile

    $requiredPaths = @(
        (Join-Path $configRoot "main.vimrc"),
        (Join-Path $configRoot ".vimrc.before"),
        (Join-Path $configRoot ".vimrc.bundles"),
        (Join-Path $configRoot ".vimrc.local"),
        (Join-Path $configRoot "spf13-after.vim"),
        $conEmuSetupPath,
        $payloadArchive,
        $manifestPath
    )
    foreach ($requiredPath in $requiredPaths) {
        if (-not (Test-Path -LiteralPath $requiredPath)) {
            throw "The package is incomplete. Missing: $requiredPath"
        }
    }

    if (-not $SkipIntegrityCheck) {
        Write-Host "Checking package integrity..."
        $manifestLines = @(Get-Content -LiteralPath $manifestPath -Encoding UTF8)
        $checked = 0
        foreach ($line in $manifestLines) {
            if ([string]::IsNullOrWhiteSpace($line)) {
                continue
            }

            $parts = $line.Split("`t", 2)
            if ($parts.Count -ne 2 -or $parts[0].Length -ne 64) {
                throw "Invalid manifest entry: $line"
            }

            $expectedHash = $parts[0].ToUpperInvariant()
            $relativePath = $parts[1]
            $filePath = Join-Path $packageRoot $relativePath
            if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
                throw "Package file is missing: $relativePath"
            }

            $actualHash = Get-Sha256 -Path $filePath
            if ($actualHash -ne $expectedHash) {
                throw "Package integrity check failed: $relativePath"
            }

            $checked++
            if (($checked % 250) -eq 0) {
                $percent = [Math]::Min(100, [int](100 * $checked / [Math]::Max(1, $manifestLines.Count)))
                Write-Progress -Activity "Checking package integrity" -Status "$checked files checked" -PercentComplete $percent
            }
        }
        Write-Progress -Activity "Checking package integrity" -Completed
        Write-Host "Integrity check passed ($checked files)."
        Write-Host ""
    }

    Write-Host "Extracting the offline payload..."
    Write-Host "If this is interrupted, run install.bat again to restart safely."
    New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null
    Expand-Archive -LiteralPath $payloadArchive -DestinationPath $stageRoot -Force

    $payloadRoot = Join-Path $stageRoot "payload"
    $pluginSource = Join-Path $payloadRoot ".vim"
    $vimSource = Join-Path $payloadRoot "vim81"
    $capsCtrlSource = Join-Path $payloadRoot "tools\capsctrl.exe"
    $requiredPayloadPaths = @(
        $pluginSource,
        (Join-Path $vimSource "vim.exe")
    )
    if (-not $SkipCapsCtrl) {
        $requiredPayloadPaths += $capsCtrlSource
    }
    foreach ($requiredPayloadPath in $requiredPayloadPaths) {
        if (-not (Test-Path -LiteralPath $requiredPayloadPath)) {
            throw "The payload archive is incomplete. Missing after extraction: $requiredPayloadPath"
        }
    }

    Write-Host "Staging configuration and plugins..."
    Write-Host "The current Vim setup will remain untouched until staging is complete."

    $fileDeployments = @(
        [PSCustomObject]@{ Source = (Join-Path $configRoot "main.vimrc"); Stage = (Join-Path $stageRoot "_vimrc"); Target = (Join-Path $TargetProfile "_vimrc"); BackupName = "_vimrc" },
        [PSCustomObject]@{ Source = (Join-Path $configRoot "main.vimrc"); Stage = (Join-Path $stageRoot ".vimrc"); Target = (Join-Path $TargetProfile ".vimrc"); BackupName = ".vimrc" },
        [PSCustomObject]@{ Source = (Join-Path $configRoot ".vimrc.before"); Stage = (Join-Path $stageRoot ".vimrc.before"); Target = (Join-Path $TargetProfile ".vimrc.before"); BackupName = ".vimrc.before" },
        [PSCustomObject]@{ Source = (Join-Path $configRoot ".vimrc.bundles"); Stage = (Join-Path $stageRoot ".vimrc.bundles"); Target = (Join-Path $TargetProfile ".vimrc.bundles"); BackupName = ".vimrc.bundles" },
        [PSCustomObject]@{ Source = (Join-Path $configRoot ".vimrc.local"); Stage = (Join-Path $stageRoot ".vimrc.local"); Target = (Join-Path $TargetProfile ".vimrc.local"); BackupName = ".vimrc.local" }
    )
    foreach ($deployment in $fileDeployments) {
        [System.IO.File]::Copy($deployment.Source, $deployment.Stage, $true)
    }
    if ($SkipCapsCtrl) {
        $localConfigStage = Join-Path $stageRoot ".vimrc.local"
        $localConfigContents = [System.IO.File]::ReadAllText($localConfigStage)
        [System.IO.File]::WriteAllText(
            $localConfigStage,
            "let g:spf13_disable_caps_ctrl = 1`n$localConfigContents",
            (New-Object System.Text.UTF8Encoding($false))
        )
        Write-Host "Caps Lock to Ctrl mapping: disabled by option."
    }
    else {
        $capsCtrlStage = Join-Path $stageRoot "capsctrl.exe"
        [System.IO.File]::Copy($capsCtrlSource, $capsCtrlStage, $true)
        $fileDeployments += [PSCustomObject]@{
            Source = $capsCtrlSource
            Stage = $capsCtrlStage
            Target = $capsCtrlTarget
            BackupName = "capsctrl.exe"
        }
        Write-Host "Caps Lock to Ctrl mapping: enabled for Vim/gVim only."
    }

    $pluginStage = $pluginSource
    $afterPlugin = Join-Path $pluginStage "after\plugin"
    New-Item -ItemType Directory -Path $afterPlugin -Force | Out-Null
    Copy-Item -LiteralPath (Join-Path $configRoot "spf13-after.vim") -Destination $afterPlugin -Force

    $runtimeStage = $vimSource
    if ($installBundledVim) {
        Write-Host "No compatible existing Vim was found; the bundled Vim runtime will be installed."
    }

    $conEmuDeployments = @()
    if ($installBundledVim -or ($vimCapability.Version -eq 801 -and -not $vimCapability.Win32Unix)) {
        . $conEmuSetupPath
        $conEmuVim = if ($installBundledVim) { Join-Path $runtimeTarget "vim.exe" } else { $vimExe }
        $programRoots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ }
        $hasConEmu = $null -ne ($conEmuConfigs | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1) -or
            ($isCurrentUserProfile -and $null -ne (Get-Process -Name ConEmu,ConEmu64 -ErrorAction SilentlyContinue | Select-Object -First 1)) -or
            $null -ne ($programRoots | Where-Object { Test-Path -LiteralPath (Join-Path $_ "ConEmu\ConEmu.exe") } | Select-Object -First 1)
        if ($hasConEmu) {
            $hasGitBash = $null -ne (@($programRoots) + $localAppData | Where-Object {
                (Test-Path -LiteralPath (Join-Path $_ "Git\bin\bash.exe")) -or
                (Test-Path -LiteralPath (Join-Path $_ "Programs\Git\bin\bash.exe"))
            } | Select-Object -First 1)
            $conEmuDeployments = @(Stage-ConEmuVim -VimPath $conEmuVim -StageRoot $stageRoot -TargetProfile $TargetProfile -ConEmuConfigs $conEmuConfigs -GitBashAvailable $hasGitBash)
            $fileDeployments += $conEmuDeployments
        }
    }

    $oldUserPath = [Environment]::GetEnvironmentVariable("Path", "User")
    $pathParts = @([string]$oldUserPath -split ";" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $pathWithoutRuntime = @($pathParts | Where-Object { $_.TrimEnd("\") -ine $runtimeTarget.TrimEnd("\") })
    $runtimeIsFirstInPath = $pathParts.Count -gt 0 -and $pathParts[0].TrimEnd("\") -ieq $runtimeTarget.TrimEnd("\")
    $willChangePath = $installBundledVim -and $isCurrentUserProfile -and (-not $SkipPathUpdate) -and (-not $runtimeIsFirstInPath)

    $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $backupRoot = Join-Path $TargetProfile "spf13-vim-backups\$timestamp-$PID"
    $commitEntries = New-Object System.Collections.Generic.List[object]
    foreach ($deployment in $fileDeployments) {
        $commitEntries.Add([PSCustomObject]@{
            Stage = $deployment.Stage
            Target = $deployment.Target
            Backup = (Join-Path $backupRoot $deployment.BackupName)
            OriginalExists = ($null -ne (Get-ExistingItem -Path $deployment.Target))
        })
    }
    $commitEntries.Add([PSCustomObject]@{
        Stage = $pluginStage
        Target = $pluginTarget
        Backup = (Join-Path $backupRoot ".vim")
        OriginalExists = ($null -ne (Get-ExistingItem -Path $pluginTarget))
    })

    if ($installBundledVim) {
        $commitEntries.Add([PSCustomObject]@{
            Stage = $runtimeStage
            Target = $runtimeTarget
            Backup = (Join-Path $backupRoot "vim-runtime")
            OriginalExists = ($null -ne (Get-ExistingItem -Path $runtimeTarget))
        })
    }

    $journal = [PSCustomObject]@{
        Version = 1
        TargetProfile = $TargetProfile
        BackupRoot = $backupRoot
        RestoreUserPath = $willChangePath
        OldUserPath = [string]$oldUserPath
        Entries = $commitEntries.ToArray()
    }
    Write-CommitJournal -Journal $journal -Path $commitJournalPath

    Write-Host "Staging completed. Committing the installation..."
    New-Item -ItemType Directory -Path $backupRoot -Force | Out-Null
    foreach ($entry in $commitEntries) {
        if ([bool]$entry.OriginalExists) {
            $backupParent = Split-Path -Parent $entry.Backup
            New-Item -ItemType Directory -Path $backupParent -Force | Out-Null
            Move-Item -LiteralPath $entry.Target -Destination $entry.Backup -Force
            Write-Host "Backed up: $($entry.Target)"
        }

        $targetParent = Split-Path -Parent $entry.Target
        New-Item -ItemType Directory -Path $targetParent -Force | Out-Null
        Move-Item -LiteralPath $entry.Stage -Destination $entry.Target -Force
    }

    if ($installBundledVim) {
        $vimExe = Join-Path $runtimeTarget "vim.exe"
        $vimCapability = Get-VimCapability -Path $vimExe
        if (-not $vimCapability.Usable) {
            $diagnostic = if ([string]::IsNullOrWhiteSpace($vimCapability.Diagnostic)) { "no diagnostic output" } else { $vimCapability.Diagnostic }
            throw "The bundled Vim runtime was installed but could not be inspected: $vimExe -- $diagnostic"
        }
        if ($willChangePath) {
            $newUserPath = ((@($runtimeTarget) + $pathWithoutRuntime) -join ";")
            [Environment]::SetEnvironmentVariable("Path", $newUserPath, "User")
            $pathChanged = $true
            $currentPathWithoutRuntime = @([string]$env:Path -split ";" | Where-Object {
                -not [string]::IsNullOrWhiteSpace($_) -and $_.TrimEnd("\") -ine $runtimeTarget.TrimEnd("\")
            })
            $env:Path = ((@($runtimeTarget) + $currentPathWithoutRuntime) -join ";")
            [System.IO.File]::WriteAllText((Join-Path $backupRoot "user-path-before.txt"), [string]$oldUserPath)
            Write-Host "Placed bundled Vim first in the current user's PATH."
        }
    }
    else {
        Write-Host "Using existing Vim: $vimExe"
    }

    if (-not $SkipVimValidation) {
        Write-Host "Validating Vim startup..."
        $mainConfig = Join-Path $TargetProfile "_vimrc"
        $validationState = Join-Path $transactionRoot "vim-validation.state"
        $validationStateForVim = $validationState.Replace("'", "''").Replace("\", "/")
        # Some plugins and old job implementations leave harmless text in
        # v:errmsg even when startup, encoding and the Caps helper all work.
        # Capture it for the on-screen report, but validate concrete state.
        $validationCommand = "call writefile([&encoding, &termencoding, &fileencodings, &listchars, 'ERR=' . v:errmsg, string(get(g:, 'spf13_caps_ctrl_active', 0))], '$validationStateForVim')"
        $previousErrorActionPreference = $ErrorActionPreference
        $previousHome = $env:HOME
        $previousLocalAppData = $env:LOCALAPPDATA
        try {
            # Some optional plugins write harmless diagnostics to stderr.  The
            # encoding state written by Vim is authoritative; process output is
            # retained only for diagnostics.
            $ErrorActionPreference = "Continue"
            $env:HOME = $TargetProfile
            $env:LOCALAPPDATA = $localAppData
            $validationOutput = @(& $vimExe "-Nu" $mainConfig "-n" "-N" "-es" "-i" "NONE" "-c" "set nomore" "-c" $validationCommand "-c" "qa!" 2>&1)
            $validationExitCode = $LASTEXITCODE
        }
        finally {
            if ($null -eq $previousHome) {
                Remove-Item Env:HOME -ErrorAction SilentlyContinue
            }
            else {
                $env:HOME = $previousHome
            }
            if ($null -eq $previousLocalAppData) {
                Remove-Item Env:LOCALAPPDATA -ErrorAction SilentlyContinue
            }
            else {
                $env:LOCALAPPDATA = $previousLocalAppData
            }
            $ErrorActionPreference = $previousErrorActionPreference
        }

        $validationValues = @()
        if (Test-Path -LiteralPath $validationState -PathType Leaf) {
            $validationValues = @(Get-Content -LiteralPath $validationState -Encoding UTF8)
        }
        $validationDiagnostics = ($validationOutput | ForEach-Object { [string]$_ }) -join "`n"
        $hasForbiddenStartupDiagnostic = $validationDiagnostics -match "(?i)not a git repository|(^|\W)uname(\W|$)"
        $expectedCapsCtrlState = if ($SkipCapsCtrl) { "0" } else { "1" }
        $reportedVimError = if ($validationValues.Count -ge 5) { [string]$validationValues[4] } else { "<missing>" }
        $hasOnlyKnownMsSysJobDiagnostic = $vimCapability.Win32Unix -and
            $expectedCapsCtrlState -eq "1" -and
            $validationValues.Count -ge 6 -and
            $validationValues[5] -eq "1" -and
            $reportedVimError -eq "ERR=E684: list index out of range: 0"
        $vimErrorIsValid = $reportedVimError -eq "ERR=" -or $hasOnlyKnownMsSysJobDiagnostic
        $encodingIsValid = $validationValues.Count -ge 6 -and
            $validationValues[0] -eq "utf-8" -and
            $validationValues[1] -eq "" -and
            @($validationValues[2].Split(",")) -contains "gb18030" -and
            $validationValues[3] -eq "tab:>-,trail:.,extends:>,precedes:<,nbsp:+" -and
            $vimErrorIsValid -and
            $validationValues[5] -eq $expectedCapsCtrlState -and
            -not $hasForbiddenStartupDiagnostic

        if ($encodingIsValid) {
            if (Test-Path -LiteralPath $validationLog -PathType Leaf) {
                Remove-Item -LiteralPath $validationLog -Force -ErrorAction SilentlyContinue
            }
            Write-Host "Vim startup validation passed."
        }
        else {
            $validationReport = New-Object System.Collections.Generic.List[string]
            [void]$validationReport.Add("spf13-vim startup validation failed")
            [void]$validationReport.Add("Time: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')")
            [void]$validationReport.Add("Package: $packageRoot")
            [void]$validationReport.Add("Target profile: $TargetProfile")
            [void]$validationReport.Add("Vim executable: $vimExe")
            [void]$validationReport.Add("Vim exit code: $validationExitCode")
            [void]$validationReport.Add("Validation state file created: $(Test-Path -LiteralPath $validationState -PathType Leaf)")
            [void]$validationReport.Add("")
            [void]$validationReport.Add("Validation values (actual / expected):")

            $validationFields = @(
                [PSCustomObject]@{ Name = "encoding"; Index = 0; Expected = "utf-8" },
                [PSCustomObject]@{ Name = "termencoding"; Index = 1; Expected = "<empty>" },
                [PSCustomObject]@{ Name = "fileencodings"; Index = 2; Expected = "contains gb18030" },
                [PSCustomObject]@{ Name = "listchars"; Index = 3; Expected = "tab:>-,trail:.,extends:>,precedes:<,nbsp:+" },
                [PSCustomObject]@{ Name = "Vim error"; Index = 4; Expected = "ERR=" },
                [PSCustomObject]@{ Name = "Caps-to-Ctrl active"; Index = 5; Expected = $expectedCapsCtrlState }
            )
            foreach ($field in $validationFields) {
                $actualValue = if ($validationValues.Count -gt $field.Index) {
                    [string]$validationValues[$field.Index]
                }
                else {
                    "<missing>"
                }
                if ($field.Name -eq "termencoding" -and $actualValue -eq "") {
                    $actualValue = "<empty>"
                }
                [void]$validationReport.Add("  $($field.Name): $actualValue / $($field.Expected)")
            }

            [void]$validationReport.Add("")
            [void]$validationReport.Add("Vim/plugin output:")
            if ($validationOutput.Count -gt 0) {
                foreach ($outputLine in $validationOutput) {
                    [void]$validationReport.Add("  " + [string]$outputLine)
                }
            }
            else {
                [void]$validationReport.Add("  <no output captured>")
            }

            $validationFailureDetailsPrinted = $true
            Write-Host ""
            Write-Host "================ VIM VALIDATION ERROR ================" -ForegroundColor Red
            foreach ($reportLine in $validationReport) {
                Write-Host $reportLine -ForegroundColor Red
            }
            Write-Host "======================================================" -ForegroundColor Red

            $validationLogSaved = $false
            try {
                [System.IO.File]::WriteAllLines(
                    $validationLog,
                    [string[]]$validationReport,
                    (New-Object System.Text.UTF8Encoding($true))
                )
                $validationLogSaved = $true
                Write-Host "A copy was also saved to: $validationLog" -ForegroundColor Yellow
            }
            catch {
                Write-Warning "The on-screen diagnostics above are complete. The optional log copy could not be saved: $($_.Exception.Message)"
            }

            $failureMessage = "Vim startup or encoding validation failed. Complete diagnostics were printed above."
            if ($validationLogSaved) {
                $failureMessage += " A copy is at: $validationLog"
            }
            throw $failureMessage
        }
    }

    $backupHasContent = (@($commitEntries | Where-Object { [bool]$_.OriginalExists }).Count -gt 0) -or $pathChanged
    if (-not $backupHasContent) {
        Remove-Item -LiteralPath $backupRoot -Force -Recurse
        $backupRoot = $null
    }

    [System.IO.File]::WriteAllText($completedMarker, "completed")
    try {
        Remove-Item -LiteralPath $transactionRoot -Force -Recurse
    }
    catch {
        Write-Warning "Installation completed, but temporary files could not be removed. They will be cleaned automatically next time."
    }

    Write-Host ""
    Write-Host "spf13-vim deployment completed."
    Write-Host "Vim executable: $vimExe"
    if ($null -ne $backupRoot) {
        Write-Host "Previous files backup: $backupRoot"
    }
    if ($pathChanged) {
        Write-Host "Open a new Command Prompt or PowerShell window before using the 'vim' command."
    }
    if ($conEmuDeployments.Count -gt 0) {
        Write-Host "Restart ConEmu. Type vim to use the Vim 8.1 compatibility launcher."
    }
    $installMutex.ReleaseMutex()
    $mutexAcquired = $false
    $installMutex.Dispose()
    exit 0
}
catch {
    $failure = $_
    Write-Host ""
    Write-Warning "Installation failed. Rolling back changes..."

    try {
        Recover-InterruptedInstall -TransactionRoot $transactionRoot -ExpectedTargetProfile $TargetProfile -AllowedTargets $targetPaths -IsCurrentUserProfile $isCurrentUserProfile
    }
    catch {
        Write-Warning "Automatic rollback could not finish: $($_.Exception.Message)"
        Write-Warning "Keep this recovery directory and run install.bat again: $transactionRoot"
    }

    if ($mutexAcquired) {
        $installMutex.ReleaseMutex()
        $mutexAcquired = $false
    }
    $installMutex.Dispose()
    Write-Host ("ERROR: " + $failure.Exception.Message) -ForegroundColor Red
    if (-not $validationFailureDetailsPrinted -and -not [string]::IsNullOrWhiteSpace([string]$failure.ScriptStackTrace)) {
        Write-Host ([string]$failure.ScriptStackTrace) -ForegroundColor DarkGray
    }
    exit 1
}
