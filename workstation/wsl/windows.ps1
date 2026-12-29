#Requires -Version 5.1
<#
.SYNOPSIS
  Read-only check of the Windows side of a dotfiles-wsl machine.

.DESCRIPTION
  Reports whether Windows can run the NixOS-WSL distribution of this repository, and with -NotesConfig
  whether the Windows notes setup can be deployed. It reads the registry, CIM and files only: it
  installs nothing, writes nothing, starts no WSL instance and uses no network. Every WARN and FAIL
  names the manual next step; docs/windows.md is the procedure.

  -NotesConfig FILE also check the roles and locations in the host's UTF-8 notes.json
  -DistroName NAME  WSL distribution name, dotfiles.workstation.wsl.distroName (default NixOS)
  -Image PATH       verify a downloaded nixos.wsl against the pinned release before import
  -Location DIR     check that DIR is unused before importing into it

  INFO shows free space on the Windows volume, not a verdict on a job's requirements.
  PASS, WARN or FAIL report required state. OPT is for optional apps, never a failure.
  Exit status: 0 no FAIL, 1 at least one FAIL, 2 invalid arguments or the check itself broke.

.EXAMPLE
  powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File .\windows.ps1
.EXAMPLE
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\windows.ps1 -Image .\nixos.wsl -Location D:\WSL\NixOS
#>

$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 otherwise sends localized paths to WSL in the legacy code page.
if ([Console]::IsOutputRedirected) { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) }
trap {
  [Console]::Error.WriteLine("windows.ps1: check error: $_")
  exit 2
}
# Arguments are parsed by hand: PowerShell parameter binding errors exit 1, which would read as a FAIL.
function Usage([string]$Problem) {
  [Console]::Error.WriteLine("windows.ps1: $Problem")
  [Console]::Error.WriteLine('Usage: windows.ps1 [-NotesConfig FILE] [-DistroName NAME] [-Image PATH] [-Location DIR]')
  exit 2
}
$NotesConfig = $null
$DistroName = 'NixOS'
$Image = $null
$Location = $null
$argv = $args
for ($i = 0; $i -lt $argv.Count; $i++) {
  switch ($argv[$i]) {
    { $_ -in '-NotesConfig', '-DistroName', '-Image', '-Location' } {
      if (++$i -ge $argv.Count -or -not $argv[$i] -or $argv[$i] -like '-*') { Usage "$_ needs a value" }
      Set-Variable -Name $_.TrimStart('-') -Value $argv[$i]
    }
    default { Usage "unknown argument: $_" }
  }
}
if ($DistroName -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { Usage "invalid distribution name: $DistroName" }

# NixOS-WSL release of the same series as flake input nixos-wsl (release-26.05). Update both together.
$release = '2605.7.2'
$imageUrl = "https://github.com/nix-community/NixOS-WSL/releases/download/$release/nixos.wsl"
$imageSha256 = 'e7180ad555fdcb8e1e057e2ef056de467603a5e502ff8531053738371be3f6b9'

# Read the same four paths as obsidian-scripts. A null destination opts out of that task.
if ($NotesConfig) {
  $layout = Get-Content -LiteralPath $NotesConfig -Raw -Encoding UTF8 | ConvertFrom-Json
  $keys = 'notes', 'tools', 'drive', 'repository'
  if (Compare-Object $keys @($layout.PSObject.Properties.Name) -CaseSensitive) {
    Usage 'expected a notes.json object with notes, tools, drive and repository'
  }
  $roots = foreach ($key in $keys) {
    $value = $layout.$key
    if ($null -eq $value -and $key -in 'drive', 'repository') { continue }
    if ($value -isnot [string] -or $value -notmatch '^[a-z]:(\\[^\\/:*?"<>|%\p{Cc}]+)+\z' -or
        $value -match '[. ](\\|$)') { Usage "invalid Windows directory: $key" }
    "$value\"
  }
  # As in notes.nix, each directory must be a prefix of itself only.
  foreach ($root in $roots) {
    if ($roots.Where({ $_.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) }).Count -gt 1) {
      Usage 'notes directories must not overlap'
    }
  }
}

$script:failures = 0
$script:warnings = 0
function Pass([string]$Text) { Write-Output "PASS  $Text" }
function Warn([string]$Text, [string]$Next) { Write-Output "WARN  $Text"; Write-Output "      -> $Next"; $script:warnings++ }
function Fail([string]$Text, [string]$Next) { Write-Output "FAIL  $Text"; Write-Output "      -> $Next"; $script:failures++ }
function Optional([string]$Name, [string]$Found, [string]$Install) {
  if ($Found) { Write-Output "OPT   ${Name}: $Found" }
  else { Write-Output "OPT   ${Name}: not installed"; Write-Output "      -> $Install" }
}
function First([string[]]$Paths) {
  foreach ($path in $Paths) { if ($path -and (Test-Path -LiteralPath $path)) { return $path } }
}

$programFiles = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles }
$installWsl = 'elevated: wsl.exe --install --no-distribution, then reboot after approval (docs/windows.md)'

# 1. Windows: 64-bit x64 (the image and this repository are x86_64), build 19041 or later for WSL 2.
$arch = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment').PROCESSOR_ARCHITECTURE
$build = [Environment]::OSVersion.Version.Build
if ($arch -ne 'AMD64') { Fail "Windows architecture is $arch" 'use an x64 PC; NixOS-WSL here is x86_64 only' }
elseif ($build -lt 19041) { Fail "Windows build $build is older than 19041" 'update Windows (WSL 2 needs Windows 10 2004 or Windows 11)' }
else { Pass "Windows x64 build $build" }

# 2. Hardware virtualization. A running hypervisor hides the firmware flag, so check it first.
if ((Get-CimInstance Win32_ComputerSystem).HypervisorPresent) { Pass 'hypervisor is running' }
elseif (@(Get-CimInstance Win32_Processor | Where-Object VirtualizationFirmwareEnabled).Count -gt 0) {
  Warn 'virtualization is enabled in firmware but no hypervisor is running' $installWsl
}
else { Fail 'virtualization is disabled in firmware' 'enable Intel VT-x or AMD SVM in the UEFI settings' }

# 3. Virtual Machine Platform optional feature (InstallState 1 = enabled).
$vmp = Get-CimInstance Win32_OptionalFeature -Filter "Name = 'VirtualMachinePlatform'"
if ($vmp -and $vmp.InstallState -eq 1) { Pass 'Virtual Machine Platform is enabled' }
else { Fail 'Virtual Machine Platform is not enabled' $installWsl }

# 4. The WSL package (Store/MSI); the inbox wsl.exe in System32 alone is not enough.
$wslExe = Join-Path $programFiles 'WSL\wsl.exe'
if (Test-Path -LiteralPath $wslExe) { Pass "WSL package $((Get-Item -LiteralPath $wslExe).VersionInfo.ProductVersion)" }
else { Fail 'the WSL package is not installed' "$installWsl; or: winget install --exact --id Microsoft.WSL" }

# 5. Pending reboot. Rebooting interrupts WSL sessions, so it is the user's decision.
$rebootKeys = @(
  'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
  'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
)
if (First $rebootKeys) { Warn 'Windows has a pending reboot' 'reboot only after approval, when no WSL session is working' }
else { Pass 'no pending reboot' }

# 6. The distribution. An existing registration is never replaced: wsl --import refuses the name.
# Resolve the volume of the file, not the drive letter of its parent (it may contain a mount point).
function Show-VhdSpace($Registration) {
  $base = $Registration.BasePath -replace '^\\\\\?\\', ''
  $file = $Registration.VhdFileName
  if (-not $file) { $file = 'ext4.vhdx' }
  try {
    if (-not $base) { throw 'missing BasePath' }
    $path = Join-Path $base $file
    $volume = Get-Volume -FilePath $path -ErrorAction Stop
    if (-not $volume.Path -or $null -eq $volume.SizeRemaining) { throw 'no volume information' }
    $name = if ($volume.DriveLetter -match '^[A-Z]$') { "$($volume.DriveLetter):" } else { $volume.Path }
    Write-Output "INFO  Windows volume $name for $path has $($volume.SizeRemaining) bytes free (job requirements not assessed)"
  }
  catch {
    $reason = if ($_.CategoryInfo.Category -eq 'PermissionDenied' -or $_.Exception -is [UnauthorizedAccessException]) { 'access denied' } else { 'volume lookup failed' }
    Warn "Windows VHDX free space unknown ($reason)" 'check the registered VHDX path and Get-Volume -FilePath permissions before a large job'
  }
}

try {
  $lxss = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
  $distros = @(if (Test-Path -LiteralPath $lxss) {
    Get-ChildItem -LiteralPath $lxss | ForEach-Object { Get-ItemProperty -LiteralPath $_.PSPath } | Where-Object DistributionName
  })
}
catch {
  Fail 'cannot read WSL registrations; Windows VHDX free space unknown' 'check access to the Lxss registry key as the Windows user'
  exit 1
}
$distro = $distros | Where-Object { $_.DistributionName -eq $DistroName } | Select-Object -First 1
if ($distro -and $Location) { Fail "distribution $DistroName is already registered" 'use the existing distribution or choose a different name for a new import' }
elseif ($distro -and $distro.Version -eq 2) {
  Pass "distribution $DistroName is registered (WSL 2) at $($distro.BasePath)"
  Show-VhdSpace $distro
}
elseif ($distro) { Fail "distribution $DistroName is registered as WSL $($distro.Version)" 'WSL 1 is unsupported; import a new distribution under another name' }
elseif (-not $Location) { Warn "distribution $DistroName is not registered" 'verify nixos.wsl and import it (docs/windows.md); -Image and -Location check both first' }

# Relative paths resolve against the PowerShell location, so the printed import command is absolute.
function Resolve([string]$Path) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path).TrimEnd('\') }
if ($Image) {
  $Image = Resolve $Image
  if (-not (Test-Path -LiteralPath $Image -PathType Leaf)) { Fail "image $Image does not exist" "download $imageUrl" }
  elseif ((Get-FileHash -LiteralPath $Image -Algorithm SHA256).Hash -ne $imageSha256) {
    Fail "image $Image does not match NixOS-WSL $release" "download $imageUrl again; do not import this file"
  }
  else { Pass "image matches NixOS-WSL $release (SHA-256 $imageSha256)" }
}
if ($Location) {
  $Location = Resolve $Location
  $owner = $distros | Where-Object { $_.BasePath -and ($_.BasePath -replace '^\\\\\?\\', '').TrimEnd('\') -eq $Location } |
    Select-Object -First 1
  if ($owner) { Fail "location $Location belongs to distribution $($owner.DistributionName)" 'choose an unused directory' }
  elseif ((Test-Path -LiteralPath $Location) -and @(Get-ChildItem -LiteralPath $Location -Force).Count -gt 0) {
    Fail "location $Location is not empty" 'choose an unused directory; never import over existing files'
  }
  else { Pass "location $Location is unused" }
}
if (-not $distro -and $Image -and $Location -and $script:failures -eq 0) {
  Write-Output ("NEXT  wsl.exe --import '{0}' '{1}' '{2}' --version 2" -f $DistroName, $Location.Replace("'", "''"), $Image.Replace("'", "''"))
}

# 7. .wslconfig is written by hand from dotfiles-wsl-config; this repository never edits it.
$wslConfig = Join-Path $env:USERPROFILE '.wslconfig'
if (Test-Path -LiteralPath $wslConfig) { Pass "$wslConfig exists (compare it with dotfiles-wsl-config)" }
else { Warn "$wslConfig does not exist" 'run dotfiles-wsl-config in WSL and save its output there by hand, then wsl.exe --shutdown when idle' }

# 8. Optional Windows apps used by agents (docs/tools.md). Missing apps are reported, never failed.
$local = $env:LOCALAPPDATA
Optional 'Orca' (First @("$local\Programs\orca\Orca.exe")) 'winget install --exact --id StablyAI.Orca'
$chrome = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\chrome.exe' -ErrorAction SilentlyContinue |
    Select-Object -First 1).'(default)'
Optional 'Chrome' (First @($chrome)) 'winget install --exact --id Google.Chrome'
$relayKey = 'HKCU:\Software\Google\Chrome\NativeMessagingHosts\sh.omp.browser'
$relayManifest = if (Test-Path -LiteralPath $relayKey) { (Get-Item -LiteralPath $relayKey).GetValue('') }
Optional 'omp browser relay host' (First @($relayManifest)) 'register the native host by hand (docs/windows.md)'
Optional 'Anode' (First @("$local\Programs\Anode\anode.exe")) 'install the pinned release from WSL (docs/tools.md); then anode doctor --json'

# 9. Check only the requested roles. Do not start sync, unlock backups or register tasks.
if ($NotesConfig) {
  $pwsh = First @((Join-Path $programFiles 'PowerShell\7\pwsh.exe'))
  if ($pwsh) { Pass "PowerShell 7 at $pwsh" } else { Fail 'PowerShell 7 is not installed' 'winget install --exact --id Microsoft.PowerShell' }
  $obsidian = First @("$local\Programs\Obsidian\Obsidian.exe", (Join-Path $programFiles 'Obsidian\Obsidian.exe'))
  if ($obsidian) { Pass "Obsidian at $obsidian" } else { Fail 'Obsidian is not installed' 'winget install --exact --id Obsidian.Obsidian' }
  if (Test-Path -LiteralPath $layout.notes -PathType Container) { Pass "notes vault $($layout.notes) exists" }
  else { Fail "notes vault $($layout.notes) does not exist" 'restore notes before activation (obsidian-scripts README)' }
  if ($layout.drive) {
    if (Test-Path -LiteralPath $layout.drive -PathType Container) { Pass "notes sync folder $($layout.drive) exists" }
    else { Fail "notes sync folder $($layout.drive) does not exist" 'sign in to Google Drive and check the sync folder' }
  }
  if ($layout.repository) {
    if (Test-Path -LiteralPath $layout.repository -PathType Container) { Pass "notes backup repository $($layout.repository) exists" }
    else { Fail "notes backup repository $($layout.repository) does not exist" 'connect the backup disk and check the repository path' }
    if (Test-Path -LiteralPath "$($layout.tools)\restic\password.dpapi" -PathType Leaf) { Pass 'restic password file exists' }
    else { Warn 'restic password file does not exist' 'run bash notes prepare as the Windows user (obsidian-scripts README)' }
  }
  if (Test-Path -LiteralPath $layout.tools -PathType Container) { Pass "notes tools folder $($layout.tools) exists" }
  else { Warn "notes tools are not deployed to $($layout.tools)" 'review bash notes prepare existing --what-if after restoring the vaults' }
  if ($layout.drive -or $layout.repository) {
    if (Test-Path -LiteralPath "$($layout.tools)\ScriptTask.exe" -PathType Leaf) { Pass 'notes task runner exists' }
    else { Warn 'notes task runner is missing' 'review bash notes activate --what-if after verifying the restored notes' }
  }
}

Write-Output "windows.ps1: $script:failures failed, $script:warnings warnings (docs/windows.md)"
exit ([int]($script:failures -gt 0))
