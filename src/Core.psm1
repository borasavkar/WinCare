#requires -Version 5.1
<#
    WinCare - Core engine
    ---------------------------------------------------------------------------
    UI-independent maintenance engine. Used by the WPF front end and can be
    used from scripts. This file is intentionally ASCII-only: every
    user-facing string lives in ../lang/*.json and is resolved through T.

    Rules
      * No function writes to the console or asks questions.
      * Long-running functions accept -Notify (scriptblock) for progress.
      * Functions return objects; formatting is the caller's job.
      * Nothing irreversible happens unless the caller passes -Apply.
#>

Set-StrictMode -Off
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'   # no progress records: nothing shows them, and they cost time

# =============================================================================
#  Localization
# =============================================================================
$script:Strings  = @{}
$script:Fallback = @{}
$script:Culture  = [Globalization.CultureInfo]::GetCultureInfo('en-US')
$script:LangCode = 'en'

function Read-LanguageFile {
    param([Parameter(Mandatory)][string]$Path)
    $raw = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    $obj = $raw | ConvertFrom-Json
    $map = @{}
    foreach ($p in $obj.PSObject.Properties) {
        if ($p.Value -is [string]) { $map[$p.Name] = $p.Value }
    }
    [pscustomobject]@{ Strings = $map; Meta = $obj._meta }
}

function Get-AvailableLanguages {
    param([Parameter(Mandatory)][string]$Directory)
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($f in (Get-ChildItem -LiteralPath $Directory -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        try {
            $l = Read-LanguageFile -Path $f.FullName
            $list.Add([pscustomobject]@{
                Code       = [string]$l.Meta.code
                Name       = [string]$l.Meta.name
                NativeName = [string]$l.Meta.nativeName
                Culture    = [string]$l.Meta.culture
                Path       = $f.FullName
            })
        } catch { }
    }
    $list
}

function Get-DefaultLanguageCode {
    param([Parameter(Mandatory)][string]$Directory)
    $code = (Get-UICulture).TwoLetterISOLanguageName
    if (Test-Path -LiteralPath (Join-Path $Directory "$code.json")) { return $code }
    'en'
}

function Initialize-Language {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [string]$Code = 'en'
    )
    $enPath = Join-Path $Directory 'en.json'
    $en = Read-LanguageFile -Path $enPath
    $script:Fallback = $en.Strings
    $script:Strings  = $en.Strings
    $culture = 'en-US'
    $script:LangCode = 'en'

    $path = Join-Path $Directory "$Code.json"
    if ($Code -ne 'en' -and (Test-Path -LiteralPath $path)) {
        $l = Read-LanguageFile -Path $path
        $script:Strings  = $l.Strings
        $script:LangCode = $Code
        if ($l.Meta.culture) { $culture = [string]$l.Meta.culture }
    }
    try { $script:Culture = [Globalization.CultureInfo]::GetCultureInfo($culture) } catch { }
}

function T {
    <# Returns the localized string for Key, formatted with the remaining arguments. #>
    param(
        [Parameter(Position = 0)][string]$Key,
        [Parameter(Position = 1, ValueFromRemainingArguments = $true)]$Rest
    )
    $s = $script:Strings[$Key]
    if (-not $s) { $s = $script:Fallback[$Key] }
    if (-not $s) { return $Key }
    if ($null -ne $Rest -and @($Rest).Count -gt 0) {
        try { return [string]::Format($script:Culture, $s, [object[]]@($Rest)) } catch { return $s }
    }
    $s
}

function Get-AppCulture { $script:Culture }

# =============================================================================
#  Helpers
# =============================================================================
function Send-Progress {
    param(
        [scriptblock]$Notify,
        [string]$Text,
        [ValidateSet('info','ok','warn','error','step')][string]$Kind = 'info'
    )
    if ($null -eq $Notify) { return }
    try { & $Notify ([pscustomobject]@{ Text = $Text; Kind = $Kind; Time = Get-Date }) } catch { }
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -lt 0) { $Bytes = 0 }
    $c = $script:Culture
    if     ($Bytes -ge 1TB) { return ($Bytes / 1TB).ToString('N2', $c) + ' TB' }
    elseif ($Bytes -ge 1GB) { return ($Bytes / 1GB).ToString('N2', $c) + ' GB' }
    elseif ($Bytes -ge 1MB) { return ($Bytes / 1MB).ToString('N1', $c) + ' MB' }
    elseif ($Bytes -ge 1KB) { return ($Bytes / 1KB).ToString('N0', $c) + ' KB' }
    ($Bytes).ToString('N0', $c) + ' B'
}

function Get-FolderSize {
    <#
        Files and bytes below a folder, hidden and system files included. Plain .NET
        enumeration: much faster than Get-ChildItem on folders with thousands of
        files. Links (junctions, symbolic links) are not followed; folders that
        cannot be read are skipped.
    #>
    param([string]$Path)
    $r = [pscustomobject]@{ Count = 0; Bytes = [double]0 }
    if ([string]::IsNullOrWhiteSpace($Path)) { return $r }
    try { if (-not [IO.Directory]::Exists($Path)) { return $r } } catch { return $r }
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Path)
    $count = 0; $bytes = [double]0
    while ($stack.Count -gt 0) {
        $dir = New-Object IO.DirectoryInfo ($stack.Pop())
        try { foreach ($f in $dir.EnumerateFiles()) { $count++; $bytes += $f.Length } } catch { }
        try {
            foreach ($d in $dir.EnumerateDirectories()) {
                if (-not ($d.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $stack.Push($d.FullName) }
            }
        } catch { }
    }
    $r.Count = $count; $r.Bytes = $bytes
    $r
}

function Test-SafePath {
    <# Safety lock: drive roots, Windows and profile roots can never be cleaned. #>
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    # A bare drive ("C:") is refused BEFORE normalizing: GetFullPath would turn it
    # into the current folder of that drive. Only absolute local paths are accepted.
    if ($Path.Trim().TrimEnd('\') -match '^[A-Za-z]:$') { return $false }
    if ($Path -notmatch '^[A-Za-z]:\\') { return $false }
    try { $Path = [IO.Path]::GetFullPath($Path) } catch { return $false }   # resolves ".."
    $p = $Path.TrimEnd('\')
    if ($p -match '^[A-Za-z]:$') { return $false }
    if ($p.Length -lt 8) { return $false }
    # Comparisons are ORDINAL on purpose. -ieq / -like use the current culture,
    # and on Turkish Windows "WINDOWS" lower-cases to "w?ndows" with a dotless i (U+0131), so
    # "C:\WINDOWS\Prefetch" would NOT match "\Windows\Prefetch".
    $oic = [StringComparison]::OrdinalIgnoreCase
    foreach ($k in @($env:SystemRoot, $env:SystemDrive, $env:USERPROFILE,
                     $env:ProgramData, $env:LOCALAPPDATA, $env:APPDATA, $env:ProgramFiles,
                     ${env:ProgramFiles(x86)}, $env:PUBLIC)) {
        if ($k -and [string]::Equals($p, $k.TrimEnd('\'), $oic)) { return $false }
    }
    foreach ($frag in $script:ProtectedFragments) { if ($p.IndexOf($frag, $oic) -ge 0) { return $false } }
    $true
}

# Caches that make Windows and games FASTER. Deleting them only forces a slow
# rebuild (thumbnails, icons, GPU shaders, Prefetch). WinCare never touches them.
$script:ProtectedFragments = @(
    '\Microsoft\Windows\Explorer'     # thumbcache_*.db, iconcache_*.db
    '\D3DSCache'                       # DirectX shader cache
    '\NVIDIA\DXCache'
    '\NVIDIA\GLCache'
    '\NVIDIA\ComputeCache'
    '\NVIDIA Corporation\NV_Cache'
    '\AMD\DxCache'
    '\AMD\DxcCache'
    '\AMD\GLCache'
    '\AMD\VkCache'
    '\Intel\ShaderCache'
    '\ShaderCache'
    '\Windows\Prefetch'
    '\Windows\Fonts'
    '\FontCache'
)
function Get-ProtectedFragments { $script:ProtectedFragments }

function Test-IsAdmin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# =============================================================================
#  Running Windows tools
# =============================================================================
function Get-PercentFromText {
    <#
        Progress percentage in a tool's output line, or $null.
        Digits are language independent: "45%" (English) and "%45" (Turkish)
        both work. chkdsk prints "Stage: 45%; Total: 12%": the LAST value wins.
    #>
    param([string]$Text)
    $all = [regex]::Matches($Text, '(?<a>\d{1,3}(?:[.,]\d+)?)\s?%|%\s?(?<b>\d{1,3}(?:[.,]\d+)?)')
    if (-not $all.Count) { return $null }
    $m = $all[$all.Count - 1]
    $v = if ($m.Groups['a'].Success) { $m.Groups['a'].Value } else { $m.Groups['b'].Value }
    $d = [double]::Parse($v.Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture)
    [math]::Max(0.0, [math]::Min(100.0, $d))   # double literals: Max(0, x) would pick the int overload and round
}

function Send-Live {
    <# Live progress for the output panel; not written to the activity log. #>
    param([scriptblock]$Notify, [string]$Command, $Percent, [string]$Line)
    if ($null -eq $Notify) { return }
    try { & $Notify ([pscustomobject]@{ Text = $Line; Kind = 'live'; Time = Get-Date; Command = $Command; Percent = $Percent }) } catch { }
}

function Invoke-WindowsTool {
    <#
        Runs a built-in Windows tool and STREAMS its output while it runs:
          - progress lines (DISM's "[=== 42.0% ]", "Verification 45% complete")
            become live percentage updates, rate limited
          - every other line is reported once, as it appears
        Output is read character by character because DISM and SFC redraw
        their progress with a bare carriage return (no new line).
        Results are judged by exit code only: the text is in the OS language.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$Arguments = @(),
        [string]$InputText,
        [switch]$Unicode,          # sfc.exe writes UTF-16
        [switch]$Quiet,            # lines go to the live panel only, not the log
        [switch]$Stoppable,        # read-only: the Stop button may end it
        [scriptblock]$Notify
    )
    $name = [IO.Path]::GetFileNameWithoutExtension($FilePath)
    $display = (@($name) + $Arguments) -join ' '
    Send-Progress $Notify "> $display" 'step'

    $lines = New-Object System.Collections.Generic.List[string]
    $state = @{ Pct = -1.0; Sent = [datetime]::MinValue; Seen = @{} }
    $code = -1

    function Read-Segment([string]$Segment) {
        $t = $Segment.Trim()
        if (-not $t) { return }
        $pct = Get-PercentFromText $t
        if ($null -ne $pct) {
            $now = Get-Date
            if ([math]::Abs($pct - $state.Pct) -ge 0.1 -and ($now - $state.Sent).TotalMilliseconds -ge 200) {
                $state.Pct = $pct; $state.Sent = $now
                Send-Live $Notify $display $pct $t
            }
            return
        }
        if ($t -match '^\[[=\s\d.,%]*\]$') { return }       # empty DISM bar
        if ($state.Seen.ContainsKey($t)) { return }
        $state.Seen[$t] = $true
        $lines.Add($t)
        if ($Quiet) { Send-Live $Notify $display $null $t } else { Send-Progress $Notify "    $t" 'info' }
    }

    $quoted = @($Arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $psi = New-Object System.Diagnostics.ProcessStartInfo $FilePath, $quoted
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = [bool]$InputText
    # Without a visible console (WinCare.exe starts PowerShell with no window) the
    # console code page is unreliable; redirected tools then write in the OEM code
    # page of the system locale (857 on Turkish Windows), so that is used directly.
    $enc = if ($Unicode) { [Text.Encoding]::Unicode } else {
        [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage) }
    $psi.StandardOutputEncoding = $enc
    $psi.StandardErrorEncoding = $enc

    $proc = $null
    try {
        $proc = [Diagnostics.Process]::Start($psi)
        # The UI needs the process to stop it: stopping the runspace alone would
        # leave the tool running (and holding its locks) in the background
        if ($Notify) { try { & $Notify ([pscustomobject]@{ Kind = 'proc'; Pid = $proc.Id; Stoppable = [bool]$Stoppable; Command = $display; Text = ''; Time = Get-Date }) } catch { } }
        if ($InputText) { $proc.StandardInput.Write($InputText); $proc.StandardInput.Close() }
        $errTask = $proc.StandardError.ReadToEndAsync()     # drained in parallel: no pipe deadlock
        $buf = New-Object char[] 2048
        $sb = New-Object System.Text.StringBuilder
        while (($n = $proc.StandardOutput.Read($buf, 0, $buf.Length)) -gt 0) {
            for ($i = 0; $i -lt $n; $i++) {
                $c = $buf[$i]
                if ($c -eq "`r" -or $c -eq "`n") {
                    if ($sb.Length) { Read-Segment $sb.ToString(); [void]$sb.Clear() }
                } elseif ($c -ne [char]0) {
                    [void]$sb.Append($c)
                }
            }
        }
        if ($sb.Length) { Read-Segment $sb.ToString() }
        $proc.WaitForExit()
        $code = $proc.ExitCode
        foreach ($l in ($errTask.Result -split "[`r`n]+")) { Read-Segment $l }
    } catch {
        $lines.Add($_.Exception.Message)
        Send-Progress $Notify $_.Exception.Message 'error'
    } finally {
        if ($proc) { $proc.Dispose() }
        if ($Notify) { try { & $Notify ([pscustomobject]@{ Kind = 'proc'; Pid = 0; Stoppable = $true; Command = ''; Text = ''; Time = Get-Date }) } catch { } }
    }
    [pscustomobject]@{ Command = $display; ExitCode = $code; Lines = $lines; Ok = ($code -eq 0) }
}

# =============================================================================
#  System information
# =============================================================================
function Get-SystemInfo {
    $r = [pscustomobject]@{
        OsName = ''; DisplayVersion = ''; Build = ''
        Model = ''; RamBytes = [double]0; MemoryPercent = 0
        Uptime = [timespan]::Zero
        ComputerName = $env:COMPUTERNAME; UserName = $env:USERNAME
        Firmware = [string]$env:firmware_type
    }
    try {
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $r.OsName = $os.Caption
        $r.Uptime = (Get-Date) - $os.LastBootUpTime
        if ($os.TotalVisibleMemorySize -gt 0) {
            $r.MemoryPercent = [int](100 - ($os.FreePhysicalMemory / $os.TotalVisibleMemorySize * 100))
        }
    } catch { }
    # Note: registry ProductName says "Windows 10" even on Windows 11, so the
    # name comes from Win32_OperatingSystem; only version/build come from here.
    try {
        $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        if ($cv.PSObject.Properties['DisplayVersion']) { $r.DisplayVersion = $cv.DisplayVersion }
        $ubr = if ($cv.PSObject.Properties['UBR']) { ".$($cv.UBR)" } else { '' }
        $r.Build = "$($cv.CurrentBuild)$ubr"
    } catch { }
    try {
        $cs = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
        $r.Model = ("{0} {1}" -f $cs.Manufacturer, $cs.Model).Trim()
        $r.RamBytes = [double]$cs.TotalPhysicalMemory
    } catch { }
    $r
}

# =============================================================================
#  Disks
# =============================================================================
function Get-CimRaw {
    <#
        Value of a CIM property as Windows stores it. The Storage cmdlets show names
        ("Healthy", "SSD", "Fixed") only through the module's type data; when that is
        not loaded they return bare numbers, and comparing those with names once made
        every healthy disk look bad. Numbers are always there, so they are used.
    #>
    param($Object, [string]$Name)
    try { $p = $Object.CimInstanceProperties[$Name]; if ($p) { return $p.Value } } catch { }
    $null
}

function ConvertTo-MediaName   { param($Raw) switch ("$Raw") { '3' { 'HDD' } '4' { 'SSD' } '5' { 'SCM' } default { 'Unknown' } } }
function ConvertTo-HealthName  { param($Raw) switch ("$Raw") { '0' { 'Healthy' } '1' { 'Warning' } '2' { 'Unhealthy' } default { 'Unknown' } } }

function Get-DiskHealth {
    $list = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($d in (Get-PhysicalDisk -ErrorAction Stop | Sort-Object DeviceId)) {
            $item = [pscustomobject]@{
                Id = $d.DeviceId; Name = $d.FriendlyName; Media = (ConvertTo-MediaName (Get-CimRaw $d 'MediaType'))
                Bus = [string]$d.BusType; Size = [double]$d.Size; Health = (ConvertTo-HealthName (Get-CimRaw $d 'HealthStatus'))
                Temperature = $null; Wear = $null; PowerOnHours = $null; Errors = 0
                Problem = $false; Warnings = @()
            }
            # Only a real "Warning" / "Unhealthy" from Windows is a problem; a status that
            # cannot be read is shown as unknown, never as a bad disk
            if ($item.Health -in 'Warning', 'Unhealthy') { $item.Problem = $true; $item.Warnings = @(T "disk.warn.$($item.Health)") }
            try {
                $rc = $d | Get-StorageReliabilityCounter -ErrorAction Stop
                if ($rc) {
                    if ($rc.PSObject.Properties['Temperature']  -and $rc.Temperature -gt 0)      { $item.Temperature  = [int]$rc.Temperature }
                    if ($rc.PSObject.Properties['Wear']         -and $null -ne $rc.Wear)         { $item.Wear         = [int]$rc.Wear }
                    if ($rc.PSObject.Properties['PowerOnHours'] -and $null -ne $rc.PowerOnHours) { $item.PowerOnHours = [int]$rc.PowerOnHours }
                    $e = 0
                    foreach ($f in 'ReadErrorsUncorrected', 'WriteErrorsUncorrected') {
                        if ($rc.PSObject.Properties[$f] -and $null -ne $rc.$f) { $e += [int]$rc.$f }
                    }
                    $item.Errors = $e
                    $w = @()
                    if ($e -gt 0)                                                  { $w += (T 'disk.warn.errors' $e) }
                    if ($null -ne $item.Wear        -and $item.Wear -ge 80)        { $w += (T 'disk.warn.wear' $item.Wear) }
                    if ($null -ne $item.Temperature -and $item.Temperature -ge 70) { $w += (T 'disk.warn.temp' $item.Temperature) }
                    if ($w.Count) { $item.Problem = $true }
                    $item.Warnings = @($item.Warnings) + $w
                }
            } catch { }
            $list.Add($item)
        }
    } catch { }
    $list
}

function Get-MediaType {
    param([string]$Letter)
    try {
        $part = Get-Partition -DriveLetter $Letter -ErrorAction Stop
        $pd = Get-PhysicalDisk -ErrorAction Stop | Where-Object { $_.DeviceId -eq $part.DiskNumber }
        if ($pd) { return [pscustomobject]@{ Media = (ConvertTo-MediaName (Get-CimRaw $pd 'MediaType')); Name = $pd.FriendlyName; Bus = [string]$pd.BusType; DiskId = [string]$pd.DeviceId } }
    } catch { }
    [pscustomobject]@{ Media = 'Unknown'; Name = ''; Bus = ''; DiskId = '' }
}

function Get-VolumeInfo {
    $list = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($v in (Get-Volume -ErrorAction Stop |
                        Where-Object { $_.DriveLetter -and (Get-CimRaw $_ 'DriveType') -eq 3 -and $_.Size -gt 0 } |      # 3 = fixed
                        Sort-Object DriveLetter)) {
            $free = $v.SizeRemaining / $v.Size * 100
            $mt = Get-MediaType -Letter $v.DriveLetter
            $list.Add([pscustomobject]@{
                Letter = [string]$v.DriveLetter; Label = $v.FileSystemLabel
                Free = [double]$v.SizeRemaining; Total = [double]$v.Size
                FreePercent = [math]::Round($free, 1); UsedPercent = [math]::Round(100 - $free, 1)
                FileSystem = [string](Get-CimRaw $v 'FileSystem'); Media = $mt.Media; DiskId = $mt.DiskId; Low = ($free -lt 10)
                IsSystem = ([string]$v.DriveLetter -ieq $env:SystemDrive.TrimEnd(':'))
            })
        }
    } catch { }
    $list
}

function Get-FreeSpace {
    param([string]$Letter = $env:SystemDrive.TrimEnd(':'))
    try { [double](Get-Volume -DriveLetter $Letter -ErrorAction Stop).SizeRemaining } catch { [double]0 }
}

# =============================================================================
#  Security / state
# =============================================================================
function Get-PendingRestart {
    <#
        Why a restart is pending, from strong signals only. PendingFileRenameOperations
        is reported separately by Get-SecurityStatus: some apps leave permanent
        entries there that never clear after a reboot.
    #>
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { 'CBS' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { 'Windows Update' }
}

function Get-SecurityStatus {
    $r = [pscustomobject]@{
        ProtectionOn = $null; SignatureAge = $null
        RebootRequired = $false; RebootReasons = @(); PendingFiles = @()
        UnexpectedShutdowns = 0
    }
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        $r.ProtectionOn = [bool]$mp.RealTimeProtectionEnabled
        $r.SignatureAge = [int]$mp.AntivirusSignatureAge
    } catch { }

    $reasons = @(Get-PendingRestart)
    $r.RebootReasons = $reasons
    $r.RebootRequired = ($reasons.Count -gt 0)

    try {
        $pfr = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction Stop
        $r.PendingFiles = @($pfr.PendingFileRenameOperations | Where-Object { $_ -and $_.Trim() } |
                            ForEach-Object { Split-Path ($_ -replace '^[\*\d]*\\\?\?\\', '') -Leaf })
    } catch { }

    try {
        # Kernel-Power 41: the system restarted without shutting down cleanly
        $r.UnexpectedShutdowns = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41
                                                                    StartTime = (Get-Date).AddDays(-7) } -ErrorAction Stop).Count
    } catch { }
    $r
}

function Get-OutdatedApps {
    <#
        winget upgrade, started directly (not as a PowerShell job): quicker, and on a
        timeout the winget process itself is ended. Counting does not depend on the
        language: a package row reaches the last column of the table header, the
        summary sentence under the table ("2 upgrades available.") does not.
    #>
    param([int]$TimeoutSeconds = 45)
    $r = [pscustomobject]@{ Supported = $false; Count = 0; TimedOut = $false }
    $cmd = Get-Command winget -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $cmd) { return $r }
    $r.Supported = $true
    $proc = $null
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo $cmd.Source, 'upgrade --include-unknown --disable-interactivity --accept-source-agreements'
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
        $proc = [Diagnostics.Process]::Start($psi)
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $null = $proc.StandardError.ReadToEndAsync()          # drained so winget never blocks
        if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
            $r.TimedOut = $true
            try { $proc.Kill() } catch { }
            return $r
        }
        $r.Count = Get-WingetRowCount $outTask.GetAwaiter().GetResult()
    } catch {
    } finally {
        if ($proc) { $proc.Dispose() }
    }
    $r
}

function Get-WingetRowCount {
    <# Package rows in winget's table output (see Get-OutdatedApps). #>
    param([string]$Text)
    # Progress spinners redraw with a bare carriage return: keep only what follows the last one
    $lines = @($Text -split "`r?`n" | ForEach-Object { $_.Split("`r")[-1] })
    $n = 0; $lastCol = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -match '^\s*-{5,}\s*$') {
            # header = the line above the dashes; its last word starts the last column
            $h = if ($i -gt 0) { $lines[$i - 1].TrimEnd() } else { '' }
            $m = [regex]::Match($h, '\S+$')
            $lastCol = if ($m.Success -and $m.Index -gt 0) { $m.Index } else { -1 }
            continue
        }
        if ($lastCol -lt 0 -or [string]::IsNullOrWhiteSpace($l)) { continue }
        $t = $l.TrimEnd()
        if ($t.Length -gt $lastCol -and $t[$lastCol - 1] -eq ' ' -and $t[$lastCol] -ne ' ') { $n++ }
    }
    $n
}

# =============================================================================
#  Cleanup
# =============================================================================
function Test-NameLike {
    <# Culture-invariant wildcard match (see the Turkish "I" note in Test-SafePath). #>
    param([string]$Name, [string]$Pattern)
    $opt = [System.Management.Automation.WildcardOptions]'IgnoreCase, CultureInvariant'
    (New-Object System.Management.Automation.WildcardPattern($Pattern, $opt)).IsMatch($Name)
}

function Get-CleanupTargets {
    <# Folder-based targets. None of them contain user documents. #>
    @(
        [pscustomobject]@{ Key = 'UserTemp';  Path = $env:TEMP;                                                             Days = 0;  Pattern = '' }
        [pscustomobject]@{ Key = 'WinTemp';   Path = (Join-Path $env:SystemRoot 'Temp');                                    Days = 0;  Pattern = '' }
        [pscustomobject]@{ Key = 'WUCache';   Path = (Join-Path $env:SystemRoot 'SoftwareDistribution\Download');           Days = 0;  Pattern = '' }
        [pscustomobject]@{ Key = 'WerArchive';Path = (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive');    Days = 0;  Pattern = '' }
        [pscustomobject]@{ Key = 'WerQueue';  Path = (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue');      Days = 0;  Pattern = '' }
        [pscustomobject]@{ Key = 'CrashDumps';Path = (Join-Path $env:LOCALAPPDATA 'CrashDumps');                            Days = 0;  Pattern = '' }
        [pscustomobject]@{ Key = 'INetCache'; Path = (Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\INetCache');           Days = 0;  Pattern = '' }
        # Only rotated archives older than 14 days. The live CBS.log is never touched:
        # SFC/DISM write their results there.
        [pscustomobject]@{ Key = 'CbsLogs';   Path = (Join-Path $env:SystemRoot 'Logs\CBS');                                Days = 14; Pattern = 'CbsPersist_*' }
    )
}

function Invoke-CleanupTarget {
    <#
        Without -Apply: measures only.
        With -Apply: removes the CONTENT of the folder (the folder itself stays).
        Each item is measured BEFORE deletion and counted only if it is really
        gone - measuring afterwards would count files created meanwhile.
    #>
    param(
        [Parameter(Mandatory)]$Target,
        [switch]$Apply,
        [scriptblock]$Notify
    )
    $r = [pscustomobject]@{ Key = $Target.Key; Count = 0; Bytes = [double]0; Kept = 0; Locked = 0; State = 'skipped' }

    if (-not (Test-SafePath $Target.Path)) {
        $r.State = 'refused'
        Send-Progress $Notify (T 'msg.clean.refused' (T "clean.$($Target.Key).name")) 'warn'
        return $r
    }
    if (-not (Test-Path -LiteralPath $Target.Path)) { $r.State = 'missing'; return $r }

    if (-not $Apply) {
        if ($Target.Pattern -or $Target.Days -gt 0) {
            # Measure exactly what would be removed
            $limit = if ($Target.Days -gt 0) { (Get-Date).AddDays(-$Target.Days) } else { $null }
            foreach ($f in (Get-ChildItem -LiteralPath $Target.Path -Force -File -ErrorAction SilentlyContinue)) {
                if ($Target.Pattern -and -not (Test-NameLike $f.Name $Target.Pattern)) { continue }
                if ($limit -and $f.LastWriteTime -gt $limit) { continue }
                $r.Count++; $r.Bytes += $f.Length
            }
        } else {
            $m = Get-FolderSize $Target.Path
            $r.Count = $m.Count; $r.Bytes = $m.Bytes
        }
        $r.State = 'measured'
        return $r
    }

    $limit = if ($Target.Days -gt 0) { (Get-Date).AddDays(-$Target.Days) } else { $null }
    try {
        foreach ($item in (Get-ChildItem -LiteralPath $Target.Path -Force -ErrorAction SilentlyContinue)) {
            # A link (junction / symbolic link) points elsewhere: it is left alone
            if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { $r.Kept++; continue }
            if ($Target.Pattern -and -not (Test-NameLike $item.Name $Target.Pattern)) { $r.Kept++; continue }
            if ($limit) {
                # With an age filter, folders are never touched: an old folder
                # can contain new files that -Recurse would remove.
                if ($item.PSIsContainer) { $r.Kept++; continue }
                if ($item.LastWriteTime -gt $limit) { $r.Kept++; continue }
            }
            if ($item.PSIsContainer) {
                $before = Get-FolderSize $item.FullName
                Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction SilentlyContinue
                $after = Get-FolderSize $item.FullName
                $r.Bytes  += [math]::Max(0, $before.Bytes - $after.Bytes)
                $r.Count  += [math]::Max(0, $before.Count - $after.Count)
                $r.Locked += $after.Count
            } else {
                $b = [double]$item.Length
                Remove-Item -LiteralPath $item.FullName -Force -ErrorAction SilentlyContinue
                if (Test-Path -LiteralPath $item.FullName) { $r.Locked++ } else { $r.Bytes += $b; $r.Count++ }
            }
        }
    } catch { }
    $r.State = 'cleaned'
    Send-Progress $Notify (T 'msg.clean.done' (T "clean.$($Target.Key).name") $r.Count (Format-Size $r.Bytes)) 'ok'
    $r
}

function Get-RecycleBinSize {
    $bytes = [double]0; $count = 0
    try {
        foreach ($v in (Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and (Get-CimRaw $_ 'DriveType') -eq 3 })) {
            $m = Get-FolderSize ("{0}:\`$Recycle.Bin" -f $v.DriveLetter)
            $bytes += $m.Bytes; $count += $m.Count
        }
    } catch { }
    [pscustomobject]@{ Count = $count; Bytes = $bytes }
}

function Clear-RecycleBinSafe {
    param([scriptblock]$Notify)
    $before = Get-RecycleBinSize
    try {
        Clear-RecycleBin -Force -ErrorAction Stop
        Send-Progress $Notify (T 'msg.recycle.done' (Format-Size $before.Bytes)) 'ok'
        [pscustomobject]@{ Ok = $true; Count = $before.Count; Bytes = $before.Bytes }
    } catch {
        Send-Progress $Notify (T 'msg.recycle.fail') 'warn'
        [pscustomobject]@{ Ok = $false; Count = 0; Bytes = [double]0 }
    }
}

function Get-DeliveryCacheSize {
    Get-FolderSize (Join-Path $env:SystemRoot 'ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization')
}

function Clear-DeliveryCache {
    <# Uses Windows' own cmdlet, which is safer than deleting files by hand. #>
    param([scriptblock]$Notify)
    $m = Get-DeliveryCacheSize
    try {
        Delete-DeliveryOptimizationCache -Force -ErrorAction Stop
        Send-Progress $Notify (T 'msg.clean.done' (T 'clean.Delivery.name') $m.Count (Format-Size $m.Bytes)) 'ok'
        [pscustomobject]@{ Count = $m.Count; Bytes = $m.Bytes }
    } catch {
        [pscustomobject]@{ Count = 0; Bytes = [double]0 }
    }
}

function Stop-UpdateServices {
    <# sc.exe does not block like "net stop"; we wait at most 20 seconds. #>
    param([scriptblock]$Notify)
    try {
        $null = sc.exe stop wuauserv 2>&1
        $null = sc.exe stop bits 2>&1
        $until = (Get-Date).AddSeconds(20)
        while ((Get-Date) -lt $until) {
            if (-not (Get-Service wuauserv, bits -ErrorAction SilentlyContinue | Where-Object { $_.Status -ne 'Stopped' })) { break }
            Start-Sleep -Milliseconds 500
        }
        Send-Progress $Notify (T 'msg.services.stopped') 'info'
        $true
    } catch { $false }
}

function Start-UpdateServices {
    param([scriptblock]$Notify)
    try {
        $null = sc.exe start bits 2>&1
        $null = sc.exe start wuauserv 2>&1
        Send-Progress $Notify (T 'msg.services.started') 'info'
    } catch { }
}

# =============================================================================
#  System file integrity (DISM / SFC / WMI)
# =============================================================================
$script:Dism = Join-Path $env:SystemRoot 'System32\dism.exe'
$script:Sfc  = Join-Path $env:SystemRoot 'System32\sfc.exe'
$script:Wmi  = Join-Path $env:SystemRoot 'System32\wbem\winmgmt.exe'

function Test-ComponentStore {
    <# DISM /CheckHealth - instant, reads the corruption flag only. #>
    param([scriptblock]$Notify)
    $r = Invoke-WindowsTool $script:Dism @('/Online','/Cleanup-Image','/CheckHealth') -Stoppable -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.check.ok') 'ok' } else { Send-Progress $Notify (T 'msg.check.bad' $r.ExitCode) 'warn' }
    [pscustomobject]@{ Healthy = $r.Ok; Code = $r.ExitCode }
}

function Invoke-ScanHealth {
    <# DISM /ScanHealth - full scan, read-only. #>
    param([scriptblock]$Notify)
    $r = Invoke-WindowsTool $script:Dism @('/Online','/Cleanup-Image','/ScanHealth') -Stoppable -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.scan.ok') 'ok' } else { Send-Progress $Notify (T 'msg.scan.bad') 'warn' }
    [pscustomobject]@{ Healthy = $r.Ok; Code = $r.ExitCode }
}

function Repair-ComponentStore {
    <# DISM /RestoreHealth - repairs the component store, may use Windows Update. #>
    param([scriptblock]$Notify)
    $r = Invoke-WindowsTool $script:Dism @('/Online','/Cleanup-Image','/RestoreHealth') -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.repair.ok') 'ok' } else { Send-Progress $Notify (T 'msg.repair.bad' $r.ExitCode) 'error' }
    [pscustomobject]@{ Ok = $r.Ok; Code = $r.ExitCode }
}

function Get-ComponentStoreAnalysis {
    <# DISM /AnalyzeComponentStore - output is returned as-is, never parsed. #>
    param([scriptblock]$Notify)
    $r = Invoke-WindowsTool $script:Dism @('/Online','/Cleanup-Image','/AnalyzeComponentStore') -Stoppable -Notify $Notify -Quiet
    @($r.Lines | Where-Object { $_ -match '^\S.*:\s*\S' -and $_.Length -lt 90 -and $_ -notmatch '^(Deployment Image|Version|Image Version)' })
}

function Invoke-ComponentCleanup {
    <#
        DISM /StartComponentCleanup - removes superseded update files.
        /ResetBase is never used: it would make installed updates permanent.
    #>
    param([scriptblock]$Notify)
    $before = Get-FreeSpace
    $r = Invoke-WindowsTool $script:Dism @('/Online','/Cleanup-Image','/StartComponentCleanup') -Notify $Notify
    # Free-space difference of the drive: Windows Update or other apps may write
    # or delete at the same time, so it is reported as such, never as "freed by cleanup".
    $gain = [math]::Max(0, (Get-FreeSpace) - $before)
    if (-not $r.Ok) { Send-Progress $Notify (T 'msg.comp.bad' $r.ExitCode) 'warn' }
    elseif ($gain -ge 1MB) { Send-Progress $Notify (T 'msg.comp.ok' (Format-Size $gain)) 'ok' }
    else { Send-Progress $Notify (T 'msg.comp.none') 'ok' }
    [pscustomobject]@{ Ok = $r.Ok; Code = $r.ExitCode; Bytes = $gain }
}

function Invoke-Sfc {
    <# sfc /scannow (verify + repair) or sfc /verifyonly (check only). #>
    param([ValidateSet('scannow','verifyonly')][string]$Mode = 'scannow', [scriptblock]$Notify)
    $r = Invoke-WindowsTool $script:Sfc @("/$Mode") -Unicode -Stoppable:($Mode -eq 'verifyonly') -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.sfc.ok') 'ok' } else { Send-Progress $Notify (T 'msg.sfc.bad' $r.ExitCode) 'warn' }
    [pscustomobject]@{ Ok = $r.Ok; Code = $r.ExitCode; Mode = $Mode }
}

function Invoke-SfcScanFile {
    <# sfc /scanfile=<path> - verifies and repairs a single protected file. #>
    param([Parameter(Mandatory)][string]$Path, [scriptblock]$Notify)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        Send-Progress $Notify (T 'msg.scanfile.missing' $Path) 'warn'
        return [pscustomobject]@{ Ok = $false; Code = -2; Path = $Path }
    }
    $full = (Resolve-Path -LiteralPath $Path).ProviderPath
    $r = Invoke-WindowsTool $script:Sfc @("/scanfile=$full") -Unicode -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.scanfile.ok' $full) 'ok' } else { Send-Progress $Notify (T 'msg.scanfile.bad' $full $r.ExitCode) 'warn' }
    [pscustomobject]@{ Ok = $r.Ok; Code = $r.ExitCode; Path = $full }
}

function Test-WmiRepository {
    <# winmgmt /verifyrepository - read-only consistency check. #>
    param([scriptblock]$Notify)
    $r = Invoke-WindowsTool $script:Wmi @('/verifyrepository') -Stoppable -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.wmi.ok') 'ok' } else { Send-Progress $Notify (T 'msg.wmi.bad' $r.ExitCode) 'warn' }
    [pscustomobject]@{ Consistent = $r.Ok; Code = $r.ExitCode }
}

function Repair-WmiRepository {
    <# winmgmt /salvagerepository - rebuilds an inconsistent repository, keeps consistent data. #>
    param([scriptblock]$Notify)
    $r = Invoke-WindowsTool $script:Wmi @('/salvagerepository') -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.wmifix.ok') 'ok' } else { Send-Progress $Notify (T 'msg.wmifix.bad' $r.ExitCode) 'error' }
    [pscustomobject]@{ Ok = $r.Ok; Code = $r.ExitCode }
}

# =============================================================================
#  File system
# =============================================================================
function Test-VolumeHealth {
    <# Repair-Volume -Scan: online and read-only. #>
    param([string]$Letter = $env:SystemDrive.TrimEnd(':'), [scriptblock]$Notify)
    Send-Progress $Notify (T 'msg.vol.running' $Letter) 'step'
    try {
        $res = "$(Repair-Volume -DriveLetter $Letter -Scan -ErrorAction Stop)"
        $clean = ($res -eq 'NoErrorsFound')
        if ($clean) { Send-Progress $Notify (T 'msg.vol.ok' $Letter) 'ok' } else { Send-Progress $Notify (T 'msg.vol.bad' $Letter) 'warn' }
        [pscustomobject]@{ Clean = $clean; Result = $res }
    } catch {
        Send-Progress $Notify (T 'msg.vol.fail' $Letter) 'error'
        [pscustomobject]@{ Clean = $null; Result = $_.Exception.Message }
    }
}

function Repair-VolumeSpotFix {
    <#
        Targeted spot fix, runs at next boot and takes seconds.
        "fsutil dirty set" is NOT used: it does not clear the NTFS corruption
        record and leads to an endless "disk error" loop.
    #>
    param([string]$Letter = $env:SystemDrive.TrimEnd(':'), [scriptblock]$Notify)
    try { $null = Repair-Volume -DriveLetter $Letter -SpotFix -ErrorAction Stop }
    catch {
        Send-Progress $Notify (T 'msg.spotfix.fail' $_.Exception.Message) 'error'
        return [pscustomobject]@{ Ok = $false; Error = $_.Exception.Message }
    }
    Send-Progress $Notify (T 'msg.spotfix.scheduled') 'ok'
    [pscustomobject]@{ Ok = $true; Error = '' }
}

function Invoke-Chkdsk {
    <#
        chkdsk X: /f | /r | /f /r /x
          /f        fix file system errors
          /r        /f + locate bad sectors (reads the whole drive - hours on large disks)
          /f /r /x  same, and force the volume to dismount first
        The system drive cannot be locked while Windows runs, so chkdsk asks to
        schedule the check for the next restart; "Y" is answered automatically.
        On other drives "Y" answers the dismount question: open files on that
        drive lose their handles.
    #>
    param(
        [Parameter(Mandatory)][string]$Letter,
        [ValidateSet('f','r','frx')][string]$Mode = 'f',
        [scriptblock]$Notify
    )
    $args2 = switch ($Mode) { 'f' { @('/f') } 'r' { @('/r') } 'frx' { @('/f','/r','/x') } }
    $isSystem = ($Letter.TrimEnd(':') -ieq $env:SystemDrive.TrimEnd(':'))
    $exe = Join-Path $env:SystemRoot 'System32\chkdsk.exe'
    $r = Invoke-WindowsTool $exe (@("$($Letter.TrimEnd(':')):") + $args2) -InputText "Y`r`nY`r`n" -Notify $Notify
    if ($isSystem) { Send-Progress $Notify (T 'msg.chkdsk.scheduled' $Letter.TrimEnd(':')) 'ok' }
    elseif ($r.ExitCode -le 1) { Send-Progress $Notify (T 'msg.chkdsk.done' $Letter.TrimEnd(':')) 'ok' }
    else { Send-Progress $Notify (T 'msg.chkdsk.bad' $Letter.TrimEnd(':') $r.ExitCode) 'warn' }
    [pscustomobject]@{ Letter = $Letter.TrimEnd(':'); Mode = $Mode; Code = $r.ExitCode; Scheduled = $isSystem }
}

# =============================================================================
#  Optimization
# =============================================================================
function Get-TaskLastRun {
    <# Last run time of a scheduled task, or $null. Task Scheduler's COM API is far
       quicker than the ScheduledTasks cmdlets, which load a CIM module first. #>
    param([string]$Folder, [string]$Name)
    try {
        $svc = New-Object -ComObject Schedule.Service
        $svc.Connect()
        $t = $svc.GetFolder($Folder).GetTask($Name).LastRunTime
        if ($t -and $t -gt [datetime]'2000-01-01') { return [datetime]$t }
    } catch { }
    $null
}

function Get-OptimizeStatus {
    $t = Get-TaskLastRun '\Microsoft\Windows\Defrag' 'ScheduledDefrag'
    if ($t) { return [pscustomobject]@{ Known = $true; LastRun = $t; DaysAgo = ((Get-Date) - $t).Days } }
    [pscustomobject]@{ Known = $false; LastRun = $null; DaysAgo = -1 }
}

function Invoke-Optimize {
    <#
        SSD / NVMe -> TRIM only (no wear). HDD -> defrag only if -Defrag.
        An SSD is NEVER defragmented.
    #>
    param([Parameter(Mandatory)][string]$Letter, [switch]$Defrag, [scriptblock]$Notify)
    $mt = Get-MediaType -Letter $Letter
    if ($mt.Media -eq 'SSD') {
        Send-Progress $Notify (T 'msg.opt.trim' $Letter) 'step'
        try { Optimize-Volume -DriveLetter $Letter -ReTrim -ErrorAction Stop; Send-Progress $Notify (T 'msg.opt.trimok' $Letter) 'ok'; return [pscustomobject]@{ Ok = $true; Media = 'SSD'; Action = 'trim' } }
        catch { return [pscustomobject]@{ Ok = $false; Media = 'SSD'; Action = 'trim' } }
    }
    if ($mt.Media -eq 'HDD') {
        if (-not $Defrag) { return [pscustomobject]@{ Ok = $true; Media = 'HDD'; Action = 'skipped' } }
        Send-Progress $Notify (T 'msg.opt.defrag' $Letter) 'step'
        try { Optimize-Volume -DriveLetter $Letter -Defrag -ErrorAction Stop; Send-Progress $Notify (T 'msg.opt.defragok' $Letter) 'ok'; return [pscustomobject]@{ Ok = $true; Media = 'HDD'; Action = 'defrag' } }
        catch { return [pscustomobject]@{ Ok = $false; Media = 'HDD'; Action = 'defrag' } }
    }
    [pscustomobject]@{ Ok = $true; Media = 'Unknown'; Action = 'skipped' }
}

# =============================================================================
#  Network
# =============================================================================
function Get-PrimaryNetAdapter {
    <#
        The physical adapter the internet goes through: the one with the default
        route (lowest metric), else the first physical adapter that is up, else
        any physical adapter. Virtual adapters (Hyper-V, WSL, VPN, Docker) are
        never chosen, whatever their names are in the OS language.
    #>
    try {
        $phys = @(Get-NetAdapter -Physical -ErrorAction Stop)
        if (-not $phys.Count) { return $null }
        $routes = @(Get-NetRoute -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Sort-Object { $_.RouteMetric + $_.InterfaceMetric })
        foreach ($rt in $routes) {
            $a = $phys | Where-Object { $_.ifIndex -eq $rt.ifIndex -and $_.Status -eq 'Up' } | Select-Object -First 1
            if ($a) { return $a }
        }
        $up = $phys | Where-Object Status -eq 'Up' | Sort-Object ifIndex | Select-Object -First 1
        if ($up) { return $up }
        $phys | Sort-Object ifIndex | Select-Object -First 1
    } catch { $null }
}

function Get-DefaultGateway {
    <# IPv4 default gateway of an interface (lowest metric), or ''. #>
    param([int]$InterfaceIndex)
    $rt = Get-NetRoute -DestinationPrefix '0.0.0.0/0' -InterfaceIndex $InterfaceIndex -ErrorAction SilentlyContinue |
          Where-Object { $_.NextHop -and $_.NextHop -ne '0.0.0.0' } | Sort-Object RouteMetric | Select-Object -First 1
    if ($rt) { [string]$rt.NextHop } else { '' }
}

function Test-PingOnce {
    param([string]$Target, [int]$TimeoutMs = 1000)
    $p = New-Object System.Net.NetworkInformation.Ping
    try { for ($i = 0; $i -lt 2; $i++) { try { if ($p.Send($Target, $TimeoutMs).Status -eq 'Success') { return $true } } catch { } } } finally { $p.Dispose() }
    $false
}

function Test-Network {
    <# OK | NoIp | NoGateway | NoInternet | NoAdapter #>
    $r = [pscustomobject]@{ Status = 'NoAdapter'; Adapter = ''; Description = ''; IP = ''; Speed = '' }
    try {
        $a = Get-PrimaryNetAdapter
        if (-not $a -or $a.Status -ne 'Up') { return $r }
        $r.Adapter = $a.Name; $r.Description = $a.InterfaceDescription; $r.Speed = "$($a.LinkSpeed)"
        $ip = Get-NetIPAddress -InterfaceIndex $a.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
              Where-Object { $_.IPAddress -notmatch '^169\.254\.' -and $_.IPAddress -ne '0.0.0.0' } | Select-Object -First 1
        if (-not $ip) { $r.Status = 'NoIp'; return $r }
        $r.IP = $ip.IPAddress
        $gw = Get-DefaultGateway $a.ifIndex
        if ($gw -and -not (Test-PingOnce $gw)) { $r.Status = 'NoGateway'; return $r }
        # Windows' own verdict first (it checks over HTTP, not ping), then pings to
        # several public addresses: one address can be blocked by the provider
        # (1.1.1.1 was, on a working connection) without the internet being down.
        $online = $false
        try { $online = @(Get-NetConnectionProfile -InterfaceIndex $a.ifIndex -ErrorAction Stop | Where-Object { "$($_.IPv4Connectivity)" -eq 'Internet' -or "$($_.IPv6Connectivity)" -eq 'Internet' }).Count -gt 0 } catch { }
        if (-not $online) { $online = [bool](Get-PingTarget) }
        if (-not $online) { $r.Status = 'NoInternet'; return $r }
        $r.Status = 'OK'
    } catch { }
    $r
}

function Get-NetworkAdapterHealth {
    <#
        Read-only health of the adapter that carries the internet connection:
        the adapter's own counters (errors, discards, traffic), the negotiated
        link speed against the fastest the adapter supports, duplex and driver.
        Counters start at zero when the adapter starts (usually the last restart).
    #>
    $r = [pscustomobject]@{
        Found = $false; Name = ''; Description = ''; LinkBps = [double]0; MaxBps = $null; FullDuplex = $null
        RxBytes = [double]0; TxBytes = [double]0; RxPackets = [double]0; TxPackets = [double]0
        RxErrors = [double]0; TxErrors = [double]0; RxDiscards = [double]0; TxDiscards = [double]0
        Driver = ''; DriverDate = $null; Problem = $false; Time = Get-Date
    }
    try {
        $a = Get-PrimaryNetAdapter
        if (-not $a -or $a.Status -ne 'Up') { return $r }
        $r.Found = $true; $r.Name = $a.Name; $r.Description = $a.InterfaceDescription
        $r.LinkBps = [double]$a.Speed; $r.FullDuplex = $a.FullDuplex
        $r.Driver = [string]$a.DriverVersion
        if ($a.DriverDate) { try { $r.DriverDate = [datetime]$a.DriverDate } catch { } }
        $s = Get-NetAdapterStatistics -Name $a.Name -ErrorAction Stop
        $r.RxBytes = [double]$s.ReceivedBytes; $r.TxBytes = [double]$s.SentBytes
        $r.RxPackets = [double]$s.ReceivedUnicastPackets + [double]$s.ReceivedMulticastPackets + [double]$s.ReceivedBroadcastPackets
        $r.TxPackets = [double]$s.SentUnicastPackets + [double]$s.SentMulticastPackets + [double]$s.SentBroadcastPackets
        $r.RxErrors = [double]$s.ReceivedPacketErrors; $r.TxErrors = [double]$s.OutboundPacketErrors
        $r.RxDiscards = [double]$s.ReceivedDiscardedPackets; $r.TxDiscards = [double]$s.OutboundDiscardedPackets
        # Fastest supported speed, from the "Speed & Duplex" choices. The names are
        # localized, but the numbers and units (Mbps / Gbps) are not.
        try {
            $sd = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword '*SpeedDuplex' -ErrorAction Stop
            $max = [double]0
            foreach ($v in @($sd.ValidDisplayValues)) {
                foreach ($m in [regex]::Matches([string]$v, '(\d+(?:[.,]\d+)?)\s*([GM])b')) {
                    $n = [double]::Parse($m.Groups[1].Value.Replace(',', '.'), [Globalization.CultureInfo]::InvariantCulture)
                    $bps = if ($m.Groups[2].Value -eq 'G') { $n * 1e9 } else { $n * 1e6 }
                    if ($bps -gt $max) { $max = $bps }
                }
            }
            if ($max -gt 0) { $r.MaxBps = $max }
        } catch { }
    } catch { }
    $r.Problem = ($r.RxErrors + $r.TxErrors -gt 0) -or ($r.FullDuplex -eq $false)
    $r
}

function Get-NetworkDiagnostics {
    <#
        Read-only detailed network check:
          - ping and packet loss to the router and to the internet: loss already
            at the router means the home network, loss only beyond it means the
            provider or further
          - DNS servers of the connection and how fast they answer (a few
            well-known names, asked directly so the local cache is not used)
          - proxy settings: per user (apps, browsers) and WinHTTP (system services)
          - power saving features enabled on the adapter
        Nothing is changed.
    #>
    param([int]$PingCount = 20, [scriptblock]$Notify)
    $r = [pscustomobject]@{
        Adapter = ''; Gateway = ''; GatewayPing = $null; InternetPing = $null
        Dns = @(); DnsV6 = @(); ProxyUser = ''; ProxyPac = ''; ProxyWinHttp = ''; PowerSaving = @(); TurnOff = $false
        Problems = 0; Ok = $true; Time = Get-Date
    }
    $cfg = $null
    $pa = Get-PrimaryNetAdapter
    if ($pa) {
        $cfg = [pscustomobject]@{ InterfaceIndex = [int]$pa.ifIndex; InterfaceAlias = [string]$pa.Name }
        $r.Adapter = $cfg.InterfaceAlias; $r.Gateway = Get-DefaultGateway $cfg.InterfaceIndex
    }

    $measure = {
        param([string]$Target, [string]$Title)
        Send-Progress $Notify $Title 'step'
        $s = Measure-Ping -Target $Target -Count $PingCount -TimeoutMs 1000 -Notify $Notify -Title $Title
        $st = Get-PingStats $s
        [pscustomobject]@{ Target = $Target; Sent = $PingCount; Received = $s.Count; Lost = $PingCount - $s.Count
                           LossPercent = [int][math]::Round(($PingCount - $s.Count) / $PingCount * 100); PingMs = $st.PingMs; JitterMs = $st.JitterMs }
    }
    if ($r.Gateway) { $r.GatewayPing = & $measure $r.Gateway (T 'msg.netdiag.gw') }
    $target = Get-PingTarget
    $r.InternetPing = & $measure $(if ($target) { $target } else { $script:PingTargets[0] }) (T 'msg.netdiag.inet')

    Send-Progress $Notify (T 'msg.netdiag.dns') 'step'
    if ($cfg) {
        try {
            foreach ($srv in @((Get-DnsClientServerAddress -InterfaceIndex $cfg.InterfaceIndex -AddressFamily IPv4 -ErrorAction Stop).ServerAddresses)) {
                $times = New-Object System.Collections.Generic.List[double]
                foreach ($name in 'www.microsoft.com', 'www.google.com', 'www.wikipedia.org') {
                    $sw = [Diagnostics.Stopwatch]::StartNew()
                    try { $null = Resolve-DnsName -Name $name -Server $srv -DnsOnly -NoHostsFile -QuickTimeout -ErrorAction Stop; $times.Add([double]$sw.ElapsedMilliseconds) } catch { }
                }
                $sorted = @($times | Sort-Object)
                $r.Dns += [pscustomobject]@{ Server = $srv; Ok = ($times.Count -gt 0)
                                             Ms = $(if ($sorted.Count) { [int]$sorted[[int][math]::Floor($sorted.Count / 2)] } else { $null }) }
            }
        } catch { }
        try { $r.DnsV6 = @((Get-DnsClientServerAddress -InterfaceIndex $cfg.InterfaceIndex -AddressFamily IPv6 -ErrorAction Stop).ServerAddresses | Where-Object { $_ }) } catch { }
    }

    # Proxy for apps and browsers (WinINET, per user; WinCare runs as the signed-in user)
    try {
        $ie = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
        if ($ie.PSObject.Properties['ProxyEnable'] -and [int]$ie.ProxyEnable -eq 1 -and $ie.ProxyServer) { $r.ProxyUser = [string]$ie.ProxyServer }
        if ($ie.PSObject.Properties['AutoConfigURL'] -and $ie.AutoConfigURL) { $r.ProxyPac = [string]$ie.AutoConfigURL }
    } catch { }
    # System proxy for services (WinHTTP): DWORD version, DWORD counter, DWORD flags
    # (bit 2 = proxy), DWORD length + ANSI proxy list, then the bypass list
    try {
        $b = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Internet Settings\Connections' -ErrorAction Stop).WinHttpSettings
        if ($b -and $b.Length -ge 16 -and ([BitConverter]::ToInt32($b, 8) -band 2)) {
            $len = [BitConverter]::ToInt32($b, 12)
            if ($len -gt 0 -and $b.Length -ge 16 + $len) { $r.ProxyWinHttp = [Text.Encoding]::ASCII.GetString($b, 16, $len) }
        }
    } catch { }

    # Power saving on the adapter: standard and common vendor keywords, 1 = enabled
    if ($r.Adapter) {
        try {
            $keys = '*EEE', 'AdvancedEEE', 'EnableGreenEthernet', 'GreenEthernet', 'PowerSavingMode', 'GigaLite', '*SelectiveSuspend'
            $r.PowerSaving = @(Get-NetAdapterAdvancedProperty -Name $r.Adapter -ErrorAction Stop |
                               Where-Object { $keys -contains $_.RegistryKeyword -and "$(@($_.RegistryValue)[0])" -eq '1' } |
                               ForEach-Object { $_.DisplayName })
        } catch { }
        try { $r.TurnOff = ("$((Get-NetAdapterPowerManagement -Name $r.Adapter -ErrorAction Stop).AllowComputerToTurnOffDevice)" -eq 'Enabled') } catch { }
    }

    # Loss is judged by traffic that goes THROUGH the router. A router answers pings
    # to itself with low priority and may skip a few while forwarding everything,
    # so router-only loss (internet clean) is information, not a problem.
    $p = 0
    $inet = $r.InternetPing
    if ($inet -and $inet.Received -eq 0) { $p++ }
    elseif ($inet -and $inet.Lost -gt 0) { $p++ }
    $p += @($r.Dns | Where-Object { -not $_.Ok }).Count
    if (-not @($r.Dns).Count) { $p++ }
    $r.Problems = $p; $r.Ok = ($p -eq 0)
    if ($r.Ok) { Send-Progress $Notify (T 'msg.netdiag.ok') 'ok' } else { Send-Progress $Notify (T 'msg.netdiag.issues' $p) 'warn' }
    $r
}

function Format-LinkSpeed {
    param([double]$Bps)
    if ($Bps -ge 1e9) { return (($Bps / 1e9).ToString('0.#', $script:Culture) + ' Gbps') }
    (($Bps / 1e6).ToString('0', $script:Culture) + ' Mbps')
}

function Measure-Ping {
    <#
        ICMP round trips to 1.1.1.1 (Cloudflare's own network), in ms. This is what
        people know as "ping" and is far steadier than HTTP round trips, which
        include server work. Returns the List itself (fewer than half the samples
        means ICMP is blocked).
    #>
    param([int]$Count = 10, [int]$TimeoutMs = 1500, [scriptblock]$Notify, [string]$Title, [string]$Target = '1.1.1.1')
    $samples = New-Object System.Collections.Generic.List[double]
    $icmp = New-Object System.Net.NetworkInformation.Ping
    try {
        for ($i = 0; $i -lt $Count; $i++) {
            try { $x = $icmp.Send($Target, $TimeoutMs); if ($x.Status -eq 'Success') { $samples.Add([double]$x.RoundtripTime) } } catch { }
            Send-Live $Notify $Title ($i / $Count * 100) ''
            Start-Sleep -Milliseconds 100
        }
    } finally { $icmp.Dispose() }
    , $samples          # the comma keeps the List from being unrolled into numbers
}

function Get-PingStats {
    <# Median round trip and jitter (mean difference between consecutive samples); $null without samples. #>
    param($Samples)
    $r = [pscustomobject]@{ PingMs = $null; JitterMs = $null }
    if ($null -eq $Samples -or $Samples.Count -eq 0) { return $r }
    $sorted = @($Samples | Sort-Object)
    $r.PingMs = [math]::Round($sorted[[int][math]::Floor($sorted.Count / 2)], 1)
    $diffs = for ($i = 1; $i -lt $Samples.Count; $i++) { [math]::Abs($Samples[$i] - $Samples[$i - 1]) }
    $r.JitterMs = if (@($diffs).Count) { [math]::Round((@($diffs) | Measure-Object -Average).Average, 1) } else { 0.0 }
    $r
}

$script:PingTargets = @('1.1.1.1', '8.8.8.8', '9.9.9.9')     # Cloudflare, Google, Quad9

function Get-PingTarget {
    <#
        First public address that answers ping, or $null. A provider can block
        one of them (seen: 1.1.1.1 unreachable while the internet worked), so
        internet pings fall back to the next one instead of reporting "no internet".
    #>
    $icmp = New-Object System.Net.NetworkInformation.Ping
    try {
        foreach ($t in $script:PingTargets) {
            for ($i = 0; $i -lt 2; $i++) {
                try { if ($icmp.Send($t, 1000).Status -eq 'Success') { return $t } } catch { }
            }
        }
    } finally { $icmp.Dispose() }
    $null
}

function Test-InternetSpeed {
    <#
        Internet speed test against Cloudflare's public endpoints
        (speed.cloudflare.com, no account or key). Uses only the .NET HTTP stack
        that ships with Windows. Runs only when the user starts it; no personal
        data is sent - only test bytes are downloaded and uploaded.

        Latency: median of ICMP pings to 1.1.1.1 (HTTP round trips if ICMP is
        blocked); jitter is the mean difference between consecutive samples.
        Throughput: 4 parallel connections, the first second is ignored (TCP
        slow start), stops after $Seconds or a data cap.
    #>
    param([scriptblock]$Notify, [int]$Seconds = 8, [int]$Streams = 4,
          [long]$DownCapBytes = 400MB, [long]$UpCapBytes = 100MB)

    Add-Type -AssemblyName System.Net.Http
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if ([Net.ServicePointManager]::DefaultConnectionLimit -lt 16) { [Net.ServicePointManager]::DefaultConnectionLimit = 16 }

    $base = 'https://speed.cloudflare.com'
    $r = [pscustomobject]@{ Ok = $false; PingMs = $null; JitterMs = $null; DownMbps = $null; UpMbps = $null
                            Server = ''; DownBytes = [long]0; UpBytes = [long]0; Error = '' }
    $client = New-Object System.Net.Http.HttpClient
    $client.Timeout = [TimeSpan]::FromSeconds(30)
    [void]$client.DefaultRequestHeaders.UserAgent.TryParseAdd('WinCare')
    $mbps = { param([long]$Bytes, [double]$Ms) if ($Ms -le 0) { 0.0 } else { [math]::Round($Bytes * 8.0 / ($Ms / 1000.0) / 1e6, 1) } }

    try {
        # --- server location (Cloudflare data center code, e.g. IST, FRA) ---
        try {
            $trace = $client.GetStringAsync("$base/cdn-cgi/trace").GetAwaiter().GetResult()
            if ($trace -match '(?m)^colo=(\w+)') { $r.Server = $Matches[1] }
        } catch { }

        # --- latency ---
        Send-Progress $Notify (T 'msg.speed.ping') 'step'
        # Probe first: a provider may block 1.1.1.1, and 10 pings that time out would
        # add about 15 seconds before the HTTP fallback below
        $probe = Measure-Ping -Count 2 -TimeoutMs 1000
        $samples = if ($probe.Count) { Measure-Ping -Notify $Notify -Title (T 'msg.speed.ping') } else { , (New-Object System.Collections.Generic.List[double]) }
        if ($samples.Count -lt 5) {
            # ICMP blocked: fall back to HTTP round trips on a reused connection
            $samples.Clear()
            for ($i = 0; $i -lt 9; $i++) {
                $sw = [Diagnostics.Stopwatch]::StartNew()
                $resp = $client.GetAsync("$base/__down?bytes=0").GetAwaiter().GetResult()
                [void]$resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
                $sw.Stop(); $resp.Dispose()
                if ($i -gt 0) { $samples.Add($sw.Elapsed.TotalMilliseconds) }
            }
        }
        $stats = Get-PingStats $samples
        $r.PingMs = $stats.PingMs; $r.JitterMs = $stats.JitterMs

        # --- download ---
        $title = T 'msg.speed.down'
        Send-Progress $Notify $title 'step'
        $url = "$base/__down?bytes=50000000"
        $bodies = New-Object 'System.IO.Stream[]' $Streams
        $resps  = New-Object 'System.Net.Http.HttpResponseMessage[]' $Streams
        $reads  = New-Object 'System.Threading.Tasks.Task[int][]' $Streams
        $bufs   = @(for ($i = 0; $i -lt $Streams; $i++) { , (New-Object byte[] 65536) })
        $open = {
            param([int]$Index)
            if ($resps[$Index]) { try { $resps[$Index].Dispose() } catch { } }
            $resp = $client.GetAsync($url, [Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            [void]$resp.EnsureSuccessStatusCode()
            $resps[$Index] = $resp
            $bodies[$Index] = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $reads[$Index] = $bodies[$Index].ReadAsync($bufs[$Index], 0, 65536)
        }
        for ($i = 0; $i -lt $Streams; $i++) { & $open $i }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $total = [long]0; $warm = $null; $nextTick = 0
        while ($sw.ElapsedMilliseconds -lt $Seconds * 1000 -and $total -lt $DownCapBytes) {
            $idx = [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]$reads, 200)
            if ($idx -ge 0) {
                $n = $reads[$idx].Result
                if ($n -le 0) { $bodies[$idx].Dispose(); & $open $idx }
                else { $total += $n; $reads[$idx] = $bodies[$idx].ReadAsync($bufs[$idx], 0, 65536) }
            }
            if ($null -eq $warm -and $sw.ElapsedMilliseconds -ge 1000) { $warm = @{ Ms = $sw.Elapsed.TotalMilliseconds; Bytes = $total } }
            if ($sw.ElapsedMilliseconds -ge $nextTick -and $warm) {
                $nextTick = $sw.ElapsedMilliseconds + 250
                $now = & $mbps ($total - $warm.Bytes) ($sw.Elapsed.TotalMilliseconds - $warm.Ms)
                Send-Live $Notify $title ([math]::Min(100, $sw.ElapsedMilliseconds / ($Seconds * 10.0))) (T 'msg.speed.now' (Format-Mbps $now))
            }
        }
        $elapsed = $sw.Elapsed.TotalMilliseconds
        # Close the download completely before measuring upload: cancel reads still in
        # flight, so leftover download traffic cannot slow the upload down
        try { $client.CancelPendingRequests() } catch { }
        foreach ($b in $bodies) { if ($b) { try { $b.Dispose() } catch { } } }
        foreach ($x in $resps)  { if ($x) { try { $x.Dispose() } catch { } } }
        if (-not $warm) { $warm = @{ Ms = 0; Bytes = 0 } }
        $r.DownMbps = & $mbps ($total - $warm.Bytes) ($elapsed - $warm.Ms)
        $r.DownBytes = $total

        # --- upload ---
        $title = T 'msg.speed.up'
        Send-Progress $Notify $title 'step'
        $chunk = New-Object byte[] (512KB)   # small enough for a live figure on slow lines
        (New-Object Random).NextBytes($chunk)                  # random: nothing can compress it
        $posts = New-Object System.Collections.Generic.List[System.Threading.Tasks.Task]
        $post = { $c = New-Object System.Net.Http.ByteArrayContent -ArgumentList (, $chunk); $client.PostAsync("$base/__up", $c) }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 0; $i -lt $Streams; $i++) { $posts.Add((& $post)) }
        $sent = [long]0; $warm = $null; $lastDone = 0.0
        while ($posts.Count -gt 0) {
            $idx = [Threading.Tasks.Task]::WaitAny($posts.ToArray(), 250)
            if ($idx -ge 0) {
                $t = $posts[$idx]; $posts.RemoveAt($idx)
                if ($t.Status -eq 'RanToCompletion') {
                    $t.Result.Dispose()
                    $sent += $chunk.Length; $lastDone = $sw.Elapsed.TotalMilliseconds
                    if ($sw.ElapsedMilliseconds -lt $Seconds * 1000 -and $sent -lt $UpCapBytes) { $posts.Add((& $post)) }
                    $now = & $mbps $sent $lastDone
                    Send-Live $Notify $title ([math]::Min(100, $sw.ElapsedMilliseconds / ($Seconds * 10.0))) (T 'msg.speed.now' (Format-Mbps $now))
                }
            }
            if ($sw.ElapsedMilliseconds -gt ($Seconds + 20) * 1000) { break }        # hard stop on a stalled upload
        }
        # All bytes over the time until the last completed request. (A warm-up mark at
        # the first completion is wrong here: parallel requests finish almost together,
        # which divided most of the data by a tiny interval and overstated upload ~7x.)
        $r.UpMbps = & $mbps $sent $lastDone
        $r.UpBytes = $sent

        $r.Ok = ($r.DownMbps -gt 0)
        Send-Progress $Notify (T 'msg.speed.done' (Format-Mbps $r.DownMbps) (Format-Mbps $r.UpMbps) $r.PingMs) 'ok'
    } catch {
        $msg = if ($_.Exception.InnerException) { $_.Exception.InnerException.Message } else { $_.Exception.Message }
        $r.Error = $msg
        Send-Progress $Notify (T 'msg.speed.fail' $msg) 'error'
    } finally {
        $client.Dispose()
    }
    $r
}

function Format-Mbps {
    param($Value)
    if ($null -eq $Value) { return '-' }
    $v = [double]$Value
    if ($v -ge 100) { return $v.ToString('N0', $script:Culture) }
    $v.ToString('N1', $script:Culture)
}

function Clear-DnsCache {
    param([scriptblock]$Notify)
    $r = Invoke-WindowsTool (Join-Path $env:SystemRoot 'System32\ipconfig.exe') @('/flushdns') -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.dns.ok') 'ok' } else { Send-Progress $Notify (T 'msg.dns.fail') 'warn' }
    $r.Ok
}

function Reset-NetworkStack {
    <#
        netsh winsock reset | netsh int ip reset
        Resets network configuration to defaults (static IP/DNS, VPN and proxy
        layered providers are lost). Requires a restart. Never run automatically.
    #>
    param([ValidateSet('winsock','ip')][string]$Part, [scriptblock]$Notify)
    $netsh = Join-Path $env:SystemRoot 'System32\netsh.exe'
    $a = if ($Part -eq 'winsock') { @('winsock','reset') } else { @('int','ip','reset') }
    $r = Invoke-WindowsTool $netsh $a -Notify $Notify
    if ($r.Ok) { Send-Progress $Notify (T 'msg.netreset.ok') 'ok' } else { Send-Progress $Notify (T 'msg.netreset.bad' $r.ExitCode) 'warn' }
    [pscustomobject]@{ Ok = $r.Ok; Code = $r.ExitCode; Part = $Part }
}

function Restart-NetworkAdapter {
    <# Same as Disable + Enable in Device Manager. Settings are not changed. #>
    param([scriptblock]$Notify)
    try {
        $a = Get-PrimaryNetAdapter
        if (-not $a) { Send-Progress $Notify (T 'msg.adapter.none') 'warn'; return $false }
        Send-Progress $Notify (T 'msg.adapter.restarting' $a.Name) 'step'
        Restart-NetAdapter -Name $a.Name -ErrorAction Stop
        $until = (Get-Date).AddSeconds(30)
        while ((Get-Date) -lt $until) {
            Start-Sleep -Seconds 2
            if ((Test-Network).Status -eq 'OK') { Send-Progress $Notify (T 'msg.adapter.ok') 'ok'; return $true }
        }
        Send-Progress $Notify (T 'msg.adapter.still') 'warn'
        $false
    } catch {
        Send-Progress $Notify (T 'msg.adapter.fail' $_.Exception.Message) 'error'
        $false
    }
}

# =============================================================================
#  Performance: memory and the "before you play" check (read-only)
# =============================================================================
# There is deliberately no "free up RAM" action. Windows keeps spare memory
# filled with a cache of recently used files (the standby list) and hands it
# back the moment a program asks; emptying it only makes Windows read the same
# files from disk again. Likewise no services are stopped and no "game booster"
# tweaks are applied: they change Windows settings for little or no gain.

# Memory is under pressure when little of it can be handed out right away, or
# when programs have reserved almost all that RAM plus the page file can back.
$script:MemLowAvailablePercent = 10
$script:MemHighCommitPercent   = 90
# A program is "busy" when it used this share of the whole processor during
# the sample; programs below ListCpuPercent are not listed at all.
$script:BusyCpuPercent = 15
$script:ListCpuPercent = 2

# Never offered for closing: Windows itself, the shell and hosts of other apps
$script:NeverClose = @(
    'System', 'Idle', 'Registry', 'Memory Compression', 'Secure System', 'smss', 'csrss', 'wininit', 'winlogon',
    'services', 'lsass', 'svchost', 'dwm', 'explorer', 'fontdrvhost', 'sihost', 'ctfmon', 'taskhostw',
    'RuntimeBroker', 'SearchHost', 'StartMenuExperienceHost', 'ShellExperienceHost', 'TextInputHost',
    'ApplicationFrameHost', 'LockApp', 'audiodg', 'conhost', 'dllhost', 'WmiPrvSE', 'SecurityHealthSystray',
    'msedgewebview2'        # a browser engine inside other apps; closing it breaks the app that hosts it
)
# Background work people often do not know about; shown as a hint next to it
$script:AppHints = [ordered]@{
    update   = @('TiWorker', 'TrustedInstaller', 'MoUsoCoreWorker', 'usocoreworker', 'wuauclt', 'WaaSMedicAgent', 'SIHClient')
    defender = @('MsMpEng', 'MpDefenderCoreService', 'NisSrv', 'MpCmdRun')
    onedrive = @('OneDrive', 'OneDrive.Sync.Service')
    search   = @('SearchIndexer', 'SearchProtocolHost', 'SearchFilterHost')
}

function Test-NameIn {
    <# Ordinal, case-insensitive (see the Turkish "I" note in Test-SafePath). #>
    param([string]$Name, [string[]]$List)
    foreach ($x in $List) { if ([string]::Equals($Name, $x, [StringComparison]::OrdinalIgnoreCase)) { return $true } }
    $false
}

function New-AppEntry {
    <#
        One row per program (all processes with the same name): a readable name
        and, when one of its processes has a window, the process WinCare may ask
        to close. Hosts, the shell and Windows itself are never closable.
    #>
    param([string]$Name, [object[]]$Processes, [double]$Bytes, $CpuPercent = $null)
    $title = ''; $closeId = 0
    $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
    foreach ($p in $Processes) {
        if (-not $title) {
            try { $d = $p.MainModule.FileVersionInfo.FileDescription; if ($d -and $d.Trim().Length -le 60) { $title = $d.Trim() } } catch { }
        }
        if (-not $closeId) {
            try { if ($p.MainWindowHandle -ne [IntPtr]::Zero -and $p.SessionId -eq $session) { $closeId = $p.Id } } catch { }
        }
    }
    if (Test-NameIn $Name $script:NeverClose) { $closeId = 0 }
    foreach ($p in $Processes) { if ($p.Id -eq $PID) { $closeId = 0 } }
    $hint = ''
    foreach ($k in $script:AppHints.Keys) { if (Test-NameIn $Name $script:AppHints[$k]) { $hint = $k; break } }
    [pscustomobject]@{
        Name = $Name; Title = $(if ($title) { $title } else { $Name }); Count = @($Processes).Count
        Bytes = $Bytes; CpuPercent = $CpuPercent; CloseId = $closeId; Hint = $hint
    }
}

function Get-MemoryStatus {
    <#
        Read-only memory snapshot. "Available" is free memory plus the standby
        cache: a full cache is good, not a problem. Pressure means little
        available memory or a commit charge close to its limit.
    #>
    param([int]$Top = 5)
    $r = [pscustomobject]@{
        TotalBytes = [double]0; AvailableBytes = [double]0; AvailablePercent = 0.0
        CommitBytes = [double]0; CommitLimitBytes = [double]0; CommitPercent = 0.0
        CacheBytes = $null; DriverBytes = $null
        Modules = @(); SpeedMts = $null; RatedMts = $null
        TopApps = @(); Pressure = $false; PressureReason = ''; Time = Get-Date
    }
    try {
        # Win32_OperatingSystem works even when performance counters are disabled.
        # FreePhysicalMemory is the "available" figure (free + standby cache);
        # the virtual memory pair is the commit limit and what is left of it.
        $os = Get-CimInstance Win32_OperatingSystem -ErrorAction Stop
        $r.TotalBytes       = [double]$os.TotalVisibleMemorySize * 1KB
        $r.AvailableBytes   = [double]$os.FreePhysicalMemory * 1KB
        $r.CommitLimitBytes = [double]$os.TotalVirtualMemorySize * 1KB
        $r.CommitBytes      = [math]::Max(0.0, $r.CommitLimitBytes - [double]$os.FreeVirtualMemory * 1KB)
        if ($r.TotalBytes -gt 0)       { $r.AvailablePercent = [math]::Round($r.AvailableBytes / $r.TotalBytes * 100, 1) }
        if ($r.CommitLimitBytes -gt 0) { $r.CommitPercent    = [math]::Round($r.CommitBytes / $r.CommitLimitBytes * 100, 1) }
    } catch { }
    try {
        $pm = Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory -ErrorAction Stop
        $r.CacheBytes  = [double]$pm.StandbyCacheCoreBytes + [double]$pm.StandbyCacheNormalPriorityBytes + [double]$pm.StandbyCacheReserveBytes
        $r.DriverBytes = [double]$pm.PoolNonpagedBytes
    } catch { }
    try {
        $mods = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction Stop)
        $r.Modules = @($mods | ForEach-Object { [double]$_.Capacity })
        # Speed = what the modules report, ConfiguredClockSpeed = what they run at (MT/s)
        $run  = @($mods | ForEach-Object { [int]$_.ConfiguredClockSpeed } | Where-Object { $_ -gt 0 })
        $rate = @($mods | ForEach-Object { [int]$_.Speed } | Where-Object { $_ -gt 0 })
        if ($run.Count)  { $r.SpeedMts = [int]($run  | Measure-Object -Minimum).Minimum }
        if ($rate.Count) { $r.RatedMts = [int]($rate | Measure-Object -Minimum).Minimum }
    } catch { }
    try {
        # Private bytes: what each program has reserved for itself, without
        # counting shared system files once per process
        $groups = foreach ($g in (Get-Process -ErrorAction Stop | Where-Object { $_.Id -gt 4 } | Group-Object ProcessName)) {
            $sum = [double]0; foreach ($p in $g.Group) { $sum += [double]$p.PrivateMemorySize64 }
            [pscustomobject]@{ Name = $g.Name; Bytes = $sum; Processes = $g.Group }
        }
        $r.TopApps = @($groups | Sort-Object Bytes -Descending | Select-Object -First $Top |
                       ForEach-Object { New-AppEntry -Name $_.Name -Processes $_.Processes -Bytes $_.Bytes })
    } catch { }
    if ($r.TotalBytes -gt 0 -and $r.AvailablePercent -lt $script:MemLowAvailablePercent) { $r.Pressure = $true; $r.PressureReason = 'available' }
    elseif ($r.CommitLimitBytes -gt 0 -and $r.CommitPercent -gt $script:MemHighCommitPercent) { $r.Pressure = $true; $r.PressureReason = 'commit' }
    $r
}

function Get-CpuSample {
    <#
        Processor use per program over a few seconds, from each process's own
        CPU time (language independent, unlike performance counter names).
        Percent = share of the whole processor (all logical cores).
    #>
    param([int]$Seconds = 3, [scriptblock]$Notify, [string]$Title)
    $snap = {
        $h = @{}
        foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
            if ($p.Id -eq 0 -or $p.Id -eq $PID) { continue }
            try { $t = $p.TotalProcessorTime; if ($null -ne $t) { $h[$p.Id] = @($p, $t.Ticks) } } catch { }
        }
        $h
    }
    $t0 = [Diagnostics.Stopwatch]::GetTimestamp()
    $first = & $snap
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $Seconds * 1000) {
        Start-Sleep -Milliseconds 250
        Send-Live $Notify $Title ([math]::Min(100.0, $sw.ElapsedMilliseconds / ($Seconds * 10.0))) ''
    }
    $t1 = [Diagnostics.Stopwatch]::GetTimestamp()
    $second = & $snap
    $capacity = ($t1 - $t0) / [Diagnostics.Stopwatch]::Frequency * 1e7 * [Environment]::ProcessorCount   # in 100 ns ticks
    $byName = @{}; $total = [double]0
    foreach ($id in $second.Keys) {
        if (-not $first.ContainsKey($id)) { continue }
        $delta = [math]::Max(0.0, [double]($second[$id][1] - $first[$id][1]))
        $total += $delta
        $p = $second[$id][0]
        if (-not $byName.ContainsKey($p.ProcessName)) { $byName[$p.ProcessName] = @{ Ticks = [double]0; Processes = New-Object System.Collections.Generic.List[object] } }
        $byName[$p.ProcessName].Ticks += $delta
        $byName[$p.ProcessName].Processes.Add($p)
    }
    $pct = { param([double]$Ticks) if ($capacity -le 0) { 0.0 } else { [math]::Round([math]::Min(100.0, $Ticks / $capacity * 100), 1) } }
    [pscustomobject]@{
        TotalPercent = (& $pct $total)
        Groups = @(foreach ($n in $byName.Keys) {
            [pscustomobject]@{ Name = $n; Percent = (& $pct $byName[$n].Ticks); Processes = $byName[$n].Processes.ToArray() }
        })
    }
}

function Get-GamingReadiness {
    <#
        "Before you play": what can get in the way of a game right now.
        Warnings: programs keeping the processor busy, memory pressure, a pending
        restart, running on battery, nearly full drives. Information only: Game
        Mode, background recording, ping. Read-only; nothing is stopped or changed.
    #>
    param([int]$SampleSeconds = 3, [int]$PingCount = 10, [int]$Top = 5, [scriptblock]$Notify)
    $title = T 'msg.game.cpu'
    Send-Progress $Notify $title 'step'
    $cpu = Get-CpuSample -Seconds $SampleSeconds -Notify $Notify -Title $title
    $apps = @(foreach ($g in ($cpu.Groups | Sort-Object Percent -Descending | Select-Object -First $Top)) {
        if ($g.Percent -lt $script:ListCpuPercent) { continue }
        $bytes = [double]0; foreach ($p in $g.Processes) { try { $bytes += [double]$p.PrivateMemorySize64 } catch { } }
        New-AppEntry -Name $g.Name -Processes $g.Processes -Bytes $bytes -CpuPercent ([int][math]::Round($g.Percent))
    })
    $busy = @($apps | Where-Object { $_.CpuPercent -ge $script:BusyCpuPercent }).Count

    $mem = Get-MemoryStatus -Top $Top
    $reboot = @(Get-PendingRestart)
    $low = @(Get-VolumeInfo | Where-Object { $_.Low })

    # Settings are only READ. WinCare runs elevated with the signed-in user's
    # profile, so HKCU is that user's. A missing value means the Windows default.
    $gameMode = $true
    try {
        $v = (Get-ItemProperty 'HKCU:\Software\Microsoft\GameBar' -Name AutoGameModeEnabled -ErrorAction Stop).AutoGameModeEnabled
        if ($null -ne $v) { $gameMode = ([int]$v -ne 0) }
    } catch { }
    $recording = $false
    try {
        $dvr = Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' -ErrorAction Stop
        $recording = ($dvr.PSObject.Properties['HistoricalCaptureEnabled'] -and [int]$dvr.HistoricalCaptureEnabled -eq 1 -and
                      -not ($dvr.PSObject.Properties['AppCaptureEnabled'] -and [int]$dvr.AppCaptureEnabled -eq 0))
    } catch { }
    $hasBattery = $false; $onBattery = $false
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $ps = [System.Windows.Forms.SystemInformation]::PowerStatus
        $hasBattery = -not ($ps.BatteryChargeStatus -band [System.Windows.Forms.BatteryChargeStatus]::NoSystemBattery)
        $onBattery = $hasBattery -and ($ps.PowerLineStatus -eq [System.Windows.Forms.PowerLineStatus]::Offline)
    } catch { }

    $ping = $null
    if ($PingCount -gt 0) {
        Send-Progress $Notify (T 'msg.speed.ping') 'step'
        $pingTarget = Get-PingTarget
        if ($pingTarget) { $ping = Get-PingStats (Measure-Ping -Target $pingTarget -Count $PingCount -TimeoutMs 1000 -Notify $Notify -Title (T 'msg.speed.ping')) }
    }

    $warn = $low.Count
    if ($busy) { $warn++ }; if ($mem.Pressure) { $warn++ }; if ($reboot.Count) { $warn++ }; if ($onBattery) { $warn++ }
    if ($warn) { Send-Progress $Notify (T 'msg.game.issues' $warn) 'warn' } else { Send-Progress $Notify (T 'msg.game.ok') 'ok' }
    [pscustomobject]@{
        Ok = ($warn -eq 0); Warnings = $warn; Time = Get-Date
        CpuPercent = $cpu.TotalPercent; Apps = $apps; Busy = $busy
        Memory = $mem; RebootReasons = $reboot; LowVolumes = $low
        GameMode = $gameMode; BackgroundRecording = $recording; HasBattery = $hasBattery; OnBattery = $onBattery
        PingMs = $(if ($ping) { $ping.PingMs }); JitterMs = $(if ($ping) { $ping.JitterMs }); PingTarget = $pingTarget
    }
}

function Close-AppGracefully {
    <#
        Asks a program to close with the same request as its X button
        (Process.CloseMainWindow). The program can still ask to save or say no.
        Nothing is ever killed. Windows, the shell and windowless processes are refused.
        State: closed | waiting (still open, e.g. asking to save) | refused | gone
    #>
    param([Parameter(Mandatory)][int]$Id, [string]$Name = '', [int]$WaitSeconds = 5, [scriptblock]$Notify)
    $r = [pscustomobject]@{ Id = $Id; Name = $Name; State = 'gone'; Ok = $false }
    $p = $null
    try { $p = Get-Process -Id $Id -ErrorAction Stop } catch {
        Send-Progress $Notify (T 'msg.close.gone') 'info'
        return $r
    }
    try {
        if (-not $r.Name) { $r.Name = $p.ProcessName }
        $session = [Diagnostics.Process]::GetCurrentProcess().SessionId
        if ($p.Id -eq $PID -or $p.SessionId -ne $session -or (Test-NameIn $p.ProcessName $script:NeverClose) -or
            $p.MainWindowHandle -eq [IntPtr]::Zero) {
            $r.State = 'refused'
            Send-Progress $Notify (T 'msg.close.refused' $r.Name) 'warn'
            return $r
        }
        [void]$p.CloseMainWindow()
        if ($p.WaitForExit($WaitSeconds * 1000)) {
            $r.State = 'closed'; $r.Ok = $true
            Send-Progress $Notify (T 'msg.close.done' $r.Name) 'ok'
        } else {
            $r.State = 'waiting'
            Send-Progress $Notify (T 'msg.close.waiting' $r.Name) 'warn'
        }
    } catch {
        $r.State = 'refused'
        Send-Progress $Notify (T 'msg.close.refused' $r.Name) 'warn'
    } finally { $p.Dispose() }
    $r
}

# =============================================================================
#  Run history (when each command last ran and how it ended)
# =============================================================================
function Get-DataDirectory {
    <#
        Portable: settings and run history live next to the app, in data\, so
        the whole of WinCare is one folder. Only when that folder cannot be
        written does it fall back to %APPDATA%\WinCare (where versions before
        1.7 kept everything). Data of older versions is copied over once.
    #>
    if ($script:DataDir) { return $script:DataDir }
    $legacy = Join-Path $env:APPDATA 'WinCare'
    $portable = Join-Path (Split-Path -Parent $PSScriptRoot) 'data'
    $dir = $legacy
    try {
        if (-not (Test-Path -LiteralPath $portable)) { New-Item -ItemType Directory -Path $portable -Force -ErrorAction Stop | Out-Null }
        $probe = Join-Path $portable ('.write-test-' + [guid]::NewGuid().ToString('N'))
        [IO.File]::WriteAllText($probe, '')
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
        $dir = $portable
        # Copy, not move: an older WinCare folder on this PC keeps working
        $pairs = @(@('settings.json', 'settings.json'), @('history.json', (Get-HistoryFileName)))
        foreach ($pair in $pairs) {
            $from = Join-Path $legacy $pair[0]; $to = Join-Path $portable $pair[1]
            if ((Test-Path -LiteralPath $from) -and -not (Test-Path -LiteralPath $to)) { Copy-Item -LiteralPath $from -Destination $to -ErrorAction SilentlyContinue }
        }
    } catch { }
    $script:DataDir = $dir
    $dir
}

function Get-HistoryFileName {
    # Run history belongs to a PC: when WinCare is carried on a USB stick,
    # each computer keeps its own file and gets advice about itself
    $name = ($env:COMPUTERNAME -replace '[^A-Za-z0-9_-]', '_')
    if (-not $name) { $name = 'pc' }
    "history-$name.json"
}

function Get-RunHistoryPath {
    # WINCARE_HISTORY overrides the location (tests and screenshots use a throwaway file)
    if ($env:WINCARE_HISTORY) { return $env:WINCARE_HISTORY }
    $dir = Get-DataDirectory
    $file = if ($dir -eq (Join-Path $env:APPDATA 'WinCare')) { 'history.json' } else { Get-HistoryFileName }
    Join-Path $dir $file
}

function Read-RunHistory {
    $h = @{}
    try {
        $p = Get-RunHistoryPath
        if (Test-Path -LiteralPath $p) {
            $j = [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json
            foreach ($pr in $j.PSObject.Properties) {
                $v = $pr.Value
                # PowerShell 7 turns ISO dates into DateTime, 5.1 keeps strings
                $t = if ($v.Time -is [datetime]) { $v.Time } else {
                    [datetime]::Parse([string]$v.Time, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) }
                $detail = if ($v.PSObject.Properties['Detail']) { $v.Detail } else { $null }
                $h[$pr.Name] = [pscustomobject]@{ Time = $t.ToLocalTime(); Ok = $v.Ok; Code = $v.Code; Detail = $detail }
            }
        }
    } catch { }
    $h
}

function Write-RunRecord {
    param([Parameter(Mandatory)][string]$Key, $Ok = $null, $Code = $null, $Detail = $null)
    $h = Read-RunHistory
    $h[$Key] = [pscustomobject]@{ Time = Get-Date; Ok = $Ok; Code = $Code; Detail = $Detail }
    $o = [ordered]@{}
    foreach ($k in ($h.Keys | Sort-Object)) {
        $r = $h[$k]
        $o[$k] = [ordered]@{ Time = $r.Time.ToUniversalTime().ToString('o'); Ok = $r.Ok; Code = $r.Code; Detail = $r.Detail }
    }
    try {
        $p = Get-RunHistoryPath
        $d = Split-Path -Parent $p
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
        [IO.File]::WriteAllText($p, ([pscustomobject]$o | ConvertTo-Json -Depth 5), (New-Object Text.UTF8Encoding($false)))
    } catch { }
}

function Get-LastUpdateDate {
    <# Date of the most recently installed Windows update (hotfix list). #>
    try {
        $last = $null
        foreach ($q in (Get-CimInstance Win32_QuickFixEngineering -ErrorAction Stop)) {
            $v = $q.InstalledOn
            if (-not $v) { continue }
            # Get-CimInstance already returns a DateTime; older providers give "M/d/yyyy" text
            $d = $null
            if ($v -is [datetime]) { $d = $v }
            else {
                $p = [datetime]::MinValue
                if ([datetime]::TryParseExact(([string]$v).Trim(), @('M/d/yyyy', 'MM/dd/yyyy', 'yyyyMMdd', 'M/d/yyyy H:mm:ss'),
                        [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$p)) { $d = $p }
            }
            if ($d -and (-not $last -or $d -gt $last)) { $last = $d }
        }
        return $last
    } catch { return $null }
}

function Get-ComponentCleanupTask {
    <# Windows runs StartComponentCleanup on its own; this returns when it last did. #>
    Get-TaskLastRun '\Microsoft\Windows\Servicing' 'StartComponentCleanup'
}

Export-ModuleMember -Function @(
    'Read-LanguageFile','Get-AvailableLanguages','Get-DefaultLanguageCode','Initialize-Language','T','Get-AppCulture',
    'Send-Progress','Format-Size','Get-FolderSize','Test-SafePath','Test-IsAdmin',
    'Get-SystemInfo','Get-CimRaw','ConvertTo-MediaName','ConvertTo-HealthName','Get-DiskHealth','Get-MediaType','Get-VolumeInfo','Get-FreeSpace',
    'Get-PendingRestart','Get-SecurityStatus','Get-OutdatedApps','Get-WingetRowCount',
    'Get-CleanupTargets','Invoke-CleanupTarget','Get-RecycleBinSize','Clear-RecycleBinSafe',
    'Get-DeliveryCacheSize','Clear-DeliveryCache','Stop-UpdateServices','Start-UpdateServices',
    'Test-ComponentStore','Invoke-ScanHealth','Repair-ComponentStore','Invoke-Sfc',
    'Get-ComponentStoreAnalysis','Invoke-ComponentCleanup',
    'Test-VolumeHealth','Repair-VolumeSpotFix','Get-OptimizeStatus','Invoke-Optimize',
    'Test-Network','Clear-DnsCache','Restart-NetworkAdapter',
    'Invoke-WindowsTool','Get-PercentFromText','Send-Live','Get-ProtectedFragments','Invoke-SfcScanFile','Test-WmiRepository','Repair-WmiRepository',
    'Invoke-Chkdsk','Reset-NetworkStack','Test-InternetSpeed','Format-Mbps','Measure-Ping','Get-NetworkAdapterHealth','Format-LinkSpeed','Get-PrimaryNetAdapter','Get-DefaultGateway','Test-PingOnce','Get-TaskLastRun','Get-NetworkDiagnostics','Get-PingTarget','Get-PingStats',
    'Get-MemoryStatus','Get-CpuSample','Get-GamingReadiness','Close-AppGracefully',
    'Get-DataDirectory','Get-HistoryFileName','Get-RunHistoryPath','Read-RunHistory','Write-RunRecord','Get-LastUpdateDate','Get-ComponentCleanupTask'
)
