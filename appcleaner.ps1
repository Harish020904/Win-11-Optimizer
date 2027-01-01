# Require Administrator privileges
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Warning "Please run PowerShell as Administrator to detect all apps and perform deep cleanup."
    break
}

# Initialize timestamped CSV log on the Desktop
$Timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$LogFile = "$env:USERPROFILE\Desktop\AppCleaner_Log_$Timestamp.csv"
$AuditRecords = @()

function Add-AuditEntry {
    param (
        [string]$AppName,
        [string]$ActionType,
        [string]$TargetPath,
        [string]$Status
    )
    $script:AuditRecords += [PSCustomObject]@{
        Timestamp  = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
        AppName    = $AppName
        ActionType = $ActionType
        TargetPath = $TargetPath
        Status     = $Status
    }
}

# Safety blocklist to prevent accidental deletion of core OS/Microsoft/Hardware folders
$ProtectedNames = @(
    "Microsoft", "Windows", "WindowsApps", "Common Files", "Internet Explorer", 
    "Windows Defender", "Windows Mail", "Windows Media Player", "Windows NT", 
    "Windows Photo Viewer", "Windows Portable Devices", "WindowsPowerShell", 
    "Intel", "AMD", "NVIDIA", "Realtek", "Lenovo", "System32", "SysWOW64"
)

# Regex filter to hide shared system runtimes and dependencies from the selection list
$RuntimeFilter = "(?i)(Microsoft Visual C\+\+.*Redistributable|Microsoft \.NET.*(Runtime|Host|Targeting|SDK|Framework)|Microsoft Windows Desktop Runtime|Microsoft ASP\.NET Core|Microsoft Edge WebView2 Runtime|WindowsAppRuntime|VCLibs|UI\.Xaml)"

function Remove-AppLeftovers {
    param (
        [string]$AppName,
        [string]$Publisher,
        [string]$InstallLocation,
        [string]$RegKeyPath
    )

    Write-Host "  -> Scanning for leftover files and registry keys..." -ForegroundColor Cyan

    # Clean up AppName and Publisher strings for safe matching
    $CleanApp = ($AppName -replace '[\d\.]+', '' -replace '\(.*?\)', '').Trim()
    $CleanPub = ($Publisher -replace ', Inc\.|Inc\.|Corporation|Corp\.|Ltd\.|LLC', '').Trim()

    # Skip broad/generic names to avoid false positives
    if ($CleanApp.Length -lt 4 -or $ProtectedNames -contains $CleanApp) {
        Write-Warning "  -> Skipping automated deep scan for '$AppName' to protect system directories."
        Add-AuditEntry -AppName $AppName -ActionType "Leftover Scan" -TargetPath "N/A" -Status "Skipped (Protected/Generic Name)"
        return
    }

    $PathsToCheck = @()

    # 1. Add explicit InstallLocation if recorded in registry
    if (-not [string]::IsNullOrWhiteSpace($InstallLocation) -and (Test-Path $InstallLocation)) {
        $PathsToCheck += $InstallLocation
    }

    # 2. Check standard AppData, ProgramData, and Program Files locations
    $BaseFolders = @(
        "$env:ProgramFiles\$CleanApp",
        "${env:ProgramFiles(x86)}\$CleanApp",
        "$env:ProgramData\$CleanApp",
        "$env:LOCALAPPDATA\$CleanApp",
        "$env:APPDATA\$CleanApp"
    )

    # Also check Publisher\AppName nested folders
    if (-not [string]::IsNullOrWhiteSpace($CleanPub) -and $CleanPub.Length -ge 4 -and ($ProtectedNames -notcontains $CleanPub)) {
        $BaseFolders += @(
            "$env:ProgramFiles\$CleanPub\$CleanApp",
            "${env:ProgramFiles(x86)}\$CleanPub\$CleanApp",
            "$env:ProgramData\$CleanPub\$CleanApp",
            "$env:LOCALAPPDATA\$CleanPub\$CleanApp",
            "$env:APPDATA\$CleanPub\$CleanApp"
        )
    }

    foreach ($Folder in $BaseFolders) {
        if ((Test-Path $Folder) -and ($PathsToCheck -notcontains $Folder)) {
            $PathsToCheck += $Folder
        }
    }

    # 3. Scan for leftover Registry Keys
    $RegLocations = @(
        "HKCU:\SOFTWARE\$CleanApp",
        "HKLM:\SOFTWARE\$CleanApp",
        "HKLM:\SOFTWARE\WOW6432Node\$CleanApp"
    )

    if (-not [string]::IsNullOrWhiteSpace($CleanPub) -and $CleanPub.Length -ge 4 -and ($ProtectedNames -notcontains $CleanPub)) {
        $RegLocations += @(
            "HKCU:\SOFTWARE\$CleanPub\$CleanApp",
            "HKLM:\SOFTWARE\$CleanPub\$CleanApp",
            "HKLM:\SOFTWARE\WOW6432Node\$CleanPub\$CleanApp"
        )
    }

    if (-not [string]::IsNullOrWhiteSpace($RegKeyPath) -and (Test-Path $RegKeyPath)) {
        $RegLocations += $RegKeyPath
    }

    $FoundRegKeys = @()
    foreach ($RegKey in $RegLocations) {
        if ((Test-Path $RegKey) -and ($FoundRegKeys -notcontains $RegKey)) {
            $FoundRegKeys += $RegKey
        }
    }

    # Exit if nothing was found
    if ($PathsToCheck.Count -eq 0 -and $FoundRegKeys.Count -eq 0) {
        Write-Host "  -> Clean! No leftover folders or registry keys detected." -ForegroundColor Green
        Add-AuditEntry -AppName $AppName -ActionType "Leftover Scan" -TargetPath "None" -Status "Clean (No Leftovers)"
        return
    }

    # Display found items for user review
    Write-Host "`n  [LEFTOVERS DETECTED FOR: $AppName]" -ForegroundColor Magenta
    foreach ($Folder in $PathsToCheck) {
        Write-Host "    [FOLDER]   $Folder" -ForegroundColor White
    }
    foreach ($Key in $FoundRegKeys) {
        $CleanKeyDisplay = $Key -replace '^Microsoft\.PowerShell\.Core\\Registry::', ''
        Write-Host "    [REGISTRY] $CleanKeyDisplay" -ForegroundColor White
    }

    # Prompt user for Y/N confirmation
    $Confirm = Read-Host "`n  Delete these leftover items? (Y/N)"
    if ($Confirm -notmatch "^[Yy]$") {
        Write-Host "  -> Skipped leftover deletion for $AppName." -ForegroundColor Yellow
        Add-AuditEntry -AppName $AppName -ActionType "Leftover Cleanup" -TargetPath "$($PathsToCheck.Count) folders, $($FoundRegKeys.Count) keys" -Status "Skipped by User"
        return
    }

    # Delete confirmed folders
    foreach ($TargetFolder in $PathsToCheck) {
        try {
            Remove-Item -Path $TargetFolder -Recurse -Force -ErrorAction Stop
            Write-Host "  [DELETED FOLDER]   $TargetFolder" -ForegroundColor DarkGray
            Add-AuditEntry -AppName $AppName -ActionType "Folder Deleted" -TargetPath $TargetFolder -Status "Success"
        } catch {
            Write-Warning "  [LOCKED FOLDER]    Could not delete $TargetFolder (may require reboot)"
            Add-AuditEntry -AppName $AppName -ActionType "Folder Deleted" -TargetPath $TargetFolder -Status "Failed (Locked/Access Denied)"
        }
    }

    # Delete confirmed registry keys
    foreach ($RegKey in $FoundRegKeys) {
        $CleanKeyLog = $RegKey -replace '^Microsoft\.PowerShell\.Core\\Registry::', ''
        try {
            Remove-Item -Path $RegKey -Recurse -Force -ErrorAction Stop
            Write-Host "  [DELETED REGISTRY] $CleanKeyLog" -ForegroundColor DarkGray
            Add-AuditEntry -AppName $AppName -ActionType "Registry Deleted" -TargetPath $CleanKeyLog -Status "Success"
        } catch {
            Write-Warning "  [LOCKED REGISTRY]  Could not remove $CleanKeyLog"
            Add-AuditEntry -AppName $AppName -ActionType "Registry Deleted" -TargetPath $CleanKeyLog -Status "Failed (Locked/Access Denied)"
        }
    }
}

Write-Host "Scanning system registries and Appx packages (filtering out shared runtimes)..." -ForegroundColor Cyan

$Apps = @()
$HiddenCount = 0

# 1. Scan 64-bit, 32-bit, and Current User Registry Uninstall Paths
$RegPaths = @(
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
    "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
    "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
)

foreach ($Path in $RegPaths) {
    $Items = Get-ItemProperty $Path -ErrorAction SilentlyContinue | Where-Object { 
        $_.DisplayName -and (-not $_.SystemComponent) -and (-not $_.ParentKeyName) 
    }
    foreach ($Item in $Items) {
        $CleanName = $Item.DisplayName.Trim()
        if ($CleanName -match $RuntimeFilter) {
            $HiddenCount++
            continue
        }

        $Apps += [PSCustomObject]@{
            Name            = $CleanName
            Version         = $Item.DisplayVersion
            Publisher       = $Item.Publisher
            InstallLocation = $Item.InstallLocation
            RegKeyPath      = $Item.PSPath
            Type            = if ($Item.UninstallString -match "msiexec") { "MSI" } else { "EXE/Registry" }
            UninstallString = if ($Item.QuietUninstallString) { $Item.QuietUninstallString } else { $Item.UninstallString }
            PackageFullName = $null
        }
    }
}

# 2. Scan Modern Windows / Microsoft Store (Appx) Packages
$AppxPackages = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { 
    -not $_.IsFramework -and $_.SignatureKind -ne "System" 
}
foreach ($Pkg in $AppxPackages) {
    if ($Pkg.Name -match $RuntimeFilter) {
        $HiddenCount++
        continue
    }

    $Apps += [PSCustomObject]@{
        Name            = $Pkg.Name
        Version         = $Pkg.Version
        Publisher       = $Pkg.PublisherId
        InstallLocation = $Pkg.InstallLocation
        RegKeyPath      = $null
        Type            = "Store/Appx"
        UninstallString = $null
        PackageFullName = $Pkg.PackageFullName
    }
}

# Deduplicate and sort alphabetically
$UniqueApps = $Apps | Sort-Object Name -Unique
$IndexedApps = @()
$Counter = 1

foreach ($App in $UniqueApps) {
    $App | Add-Member -MemberType NoteProperty -Name "ID" -Value $Counter
    $IndexedApps += $App
    $Counter++
}

# Display formatted numbered list
$IndexedApps | Format-Table ID, Name, Version, Type, Publisher -AutoSize
Write-Host "($HiddenCount shared system runtimes/dependencies hidden for safety)" -ForegroundColor DarkGray

# Prompt user for selection
$Selection = Read-Host "`nEnter the ID numbers of the apps to uninstall (e.g., 1,2,3) or press Enter to exit"
if ([string]::IsNullOrWhiteSpace($Selection)) { 
    Write-Host "No selection made. Exiting." -ForegroundColor Yellow
    exit 
}

$SelectedIDs = $Selection -split "," | ForEach-Object { $_.Trim() } | Where-Object { $_ -match "^\d+$" }

foreach ($ID in $SelectedIDs) {
    $Target = $IndexedApps | Where-Object { $_.ID -eq [int]$ID }
    if ($Target) {
        Write-Host "`n[$($Target.ID)] Uninstalling: $($Target.Name) ($($Target.Type))..." -ForegroundColor Yellow
        
        if ($Target.Type -eq "Store/Appx") {
            try {
                Remove-AppxPackage -Package $Target.PackageFullName -AllUsers -ErrorAction Stop
                Write-Host "  [UNINSTALLED] Appx package removed." -ForegroundColor Green
                Add-AuditEntry -AppName $Target.Name -ActionType "Uninstall ($($Target.Type))" -TargetPath $Target.PackageFullName -Status "Success"
                Remove-AppLeftovers -AppName $Target.Name -Publisher $Target.Publisher -InstallLocation "" -RegKeyPath ""
            } catch {
                Write-Warning "  Failed to remove $($Target.Name): $_"
                Add-AuditEntry -AppName $Target.Name -ActionType "Uninstall ($($Target.Type))" -TargetPath $Target.PackageFullName -Status "Failed: $_"
            }
        }
        elseif ($Target.Type -eq "MSI") {
            if ($Target.UninstallString -match "\{[A-F0-9-]+\}") {
                $Guid = $Matches[0]
                $Proc = Start-Process "msiexec.exe" -ArgumentList "/x $Guid /qn /norestart" -Wait -PassThru
                Write-Host "  [UNINSTALLED] MSI removal complete (Exit Code: $($Proc.ExitCode))." -ForegroundColor Green
                Add-AuditEntry -AppName $Target.Name -ActionType "Uninstall ($($Target.Type))" -TargetPath $Guid -Status "Completed (Exit Code: $($Proc.ExitCode))"
                Remove-AppLeftovers -AppName $Target.Name -Publisher $Target.Publisher -InstallLocation $Target.InstallLocation -RegKeyPath $Target.RegKeyPath
            }
        }
        else {
            if ($Target.UninstallString) {
                try {
                    Start-Process "cmd.exe" -ArgumentList "/c `"$($Target.UninstallString)`"" -Wait
                    Write-Host "  [UNINSTALLED] Standard uninstaller finished." -ForegroundColor Green
                    Add-AuditEntry -AppName $Target.Name -ActionType "Uninstall ($($Target.Type))" -TargetPath $Target.UninstallString -Status "Executed"
                    Remove-AppLeftovers -AppName $Target.Name -Publisher $Target.Publisher -InstallLocation $Target.InstallLocation -RegKeyPath $Target.RegKeyPath
                } catch {
                    Write-Warning "  Could not launch uninstaller for $($Target.Name): $_"
                    Add-AuditEntry -AppName $Target.Name -ActionType "Uninstall ($($Target.Type))" -TargetPath $Target.UninstallString -Status "Failed: $_"
                }
            } else {
                Write-Warning "  No uninstall command found. Running leftover scan only..."
                Add-AuditEntry -AppName $Target.Name -ActionType "Uninstall ($($Target.Type))" -TargetPath "None" -Status "No Uninstaller Found"
                Remove-AppLeftovers -AppName $Target.Name -Publisher $Target.Publisher -InstallLocation $Target.InstallLocation -RegKeyPath $Target.RegKeyPath
            }
        }
    } else {
        Write-Warning "Invalid ID: $ID"
    }
}

# Export CSV audit log if any actions were recorded
if ($AuditRecords.Count -gt 0) {
    $AuditRecords | Export-Csv -Path $LogFile -NoTypeInformation -Encoding UTF8
    Write-Host "`n[AUDIT LOG SAVED] $LogFile" -ForegroundColor Green
}

Write-Host "All selected operations complete." -ForegroundColor Cyan