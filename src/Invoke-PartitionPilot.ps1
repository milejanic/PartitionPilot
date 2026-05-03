<#
.SYNOPSIS
    PartitionPilot - interactive PowerShell wizard for Windows disk partitioning.

.DESCRIPTION
    Diagnoses disk state, recognizes typical scenarios (clone-expand,
    recovery-blocks, already-partitioned, empty disk), proposes the best
    solution and executes it after confirmation.

    Scenarios:
      A) Clone Expand    - all free space sits at the end, right after C:
      B) Recovery Blocks - Recovery partition behind C: blocks expansion
      C) Multi Partition - already has multiple partitions
      D) Empty Disk      - blank / uninitialized disk
      E) Other           - unknown layout, manual mode

.PARAMETER DiskNumber
    Disk number from Get-Disk. If omitted, the script asks interactively.

.PARAMETER SystemSizeGB
    Desired size of the system partition in GB. Default: auto-suggest.

.PARAMETER DataLetter
    Drive letter for the data partition. Default: D.

.PARAMETER DataLabel
    Volume label for the data partition. Default: 'Podaci'.

.PARAMETER Scenario
    Force scenario (A/B/C/D/E). Default: auto-detect.

.PARAMETER AutoConfirm
    Skip interactive confirmations (for automation).

.PARAMETER DryRun
    Show the plan, change nothing.

.EXAMPLE
    .\Invoke-PartitionPilot.ps1
    Fully interactive - the script walks you through everything.

.EXAMPLE
    .\Invoke-PartitionPilot.ps1 -DiskNumber 0 -SystemSizeGB 500 -AutoConfirm
    Non-interactive: expand/split disk 0, system partition 500 GB.

.EXAMPLE
    .\Invoke-PartitionPilot.ps1 -DryRun
    Dry run - shows the plan, changes nothing.

.LINK
    https://github.com/milejanicic/PartitionPilot

.NOTES
    Project : PartitionPilot
    Version : 0.1
    Author  : Mile Janicic (with Claude / Cowork)
    License : MIT
    Date    : 2026-05-02
#>

[CmdletBinding()]
param(
    [int]    $DiskNumber    = -1,
    [int]    $SystemSizeGB  = 0,
    [char]   $DataLetter    = 'D',
    [string] $DataLabel     = 'Podaci',
    [ValidateSet('A','B','C','D','E','Auto')]
    [string] $Scenario      = 'Auto',
    [switch] $AutoConfirm,
    [switch] $DryRun
)

# ============================================================
#  GLOBALS / KONSTANTE
# ============================================================
$ErrorActionPreference = 'Stop'
$Script:LogPath = $null
$Script:DryRun  = [bool]$DryRun

# GPT type GUIDs
$GPT_RECOVERY    = '{de94bba4-06d1-4d40-a16a-bfd50179d6ac}'
$GPT_EFI         = '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}'
$GPT_MSR         = '{e3c9e316-0b5c-4db8-817d-f92df00215ae}'
$GPT_BASIC       = '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}'

# Recovery rezerva (za premestanje na kraj)
$RECOVERY_RESERVE_MB = 1024

# ============================================================
#  HELPER: Logging i izlaz
# ============================================================
function Initialize-Log {
    $logDir = Join-Path $env:ProgramData 'PartitionTool\logs'
    if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    $Script:LogPath = Join-Path $logDir "partition_$stamp.log"
    "=== Particionisanje pokrenuto $stamp ===" | Out-File $Script:LogPath -Encoding UTF8
}

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    if ($Script:LogPath) { $line | Out-File $Script:LogPath -Append -Encoding UTF8 }
}

function Say {
    param([string]$Text, [string]$Color = 'Gray', [switch]$NoLog)
    Write-Host $Text -ForegroundColor $Color
    if (-not $NoLog) { Write-Log $Text }
}

function Say-Header {
    param([string]$Text)
    $line = '=' * 60
    Write-Host "`n$line" -ForegroundColor Cyan
    Write-Host " $Text" -ForegroundColor Cyan
    Write-Host "$line" -ForegroundColor Cyan
    Write-Log "===== $Text ====="
}

function Say-Step {
    param([int]$Num, [int]$Of, [string]$Text)
    Write-Host "`n[$Num/$Of] $Text" -ForegroundColor Yellow
    Write-Log "STEP $Num/$Of $Text"
}

function Say-Ok    { param([string]$T) Say "  [OK] $T" 'Green' }
function Say-Warn  { param([string]$T) Say "  [!] $T"  'Yellow' }
function Say-Err   { param([string]$T) Say "  [X] $T"  'Red' }
function Say-Info  { param([string]$T) Say "  $T"      'Gray' }

function Confirm-Yes {
    param([string]$Prompt, [string]$Expect = 'da')
    if ($AutoConfirm) { return $true }
    $resp = Read-Host "`n$Prompt (otkucaj '$Expect' za nastavak)"
    return ($resp.Trim().ToLower() -eq $Expect.ToLower())
}

function Invoke-Step {
    # Wrapper koji izvrsi (ili samo prikaze ako DryRun) jednu akciju.
    param(
        [string]$Description,
        [scriptblock]$Action
    )
    Say-Info $Description
    if ($Script:DryRun) {
        Say-Info "  [DRY-RUN] preskacem izvrsavanje"
        Write-Log "DRY-RUN: $Description"
        return $null
    }
    try {
        $result = & $Action
        Say-Ok "uspesno"
        return $result
    } catch {
        Say-Err "GRESKA: $($_.Exception.Message)"
        Write-Log "ERROR: $($_.Exception.Message)" 'ERROR'
        throw
    }
}

# ============================================================
#  ADMIN PROVERA / ELEVATION
# ============================================================
function Test-Administrator {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = [Security.Principal.WindowsPrincipal]$id
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-SelfElevate {
    Say "Skripta nije pokrenuta kao Administrator. Pokrecem UAC..." 'Yellow'
    $argList = @('-NoProfile','-NoExit','-ExecutionPolicy','Bypass','-File',"`"$PSCommandPath`"")
    foreach ($p in $PSBoundParameters.GetEnumerator()) {
        $argList += "-$($p.Key)"
        if ($p.Value -isnot [switch]) { $argList += "`"$($p.Value)`"" }
    }
    Start-Process powershell -Verb RunAs -ArgumentList $argList
    exit
}

# ============================================================
#  DIJAGNOSTIKA: Get-DiskOverview, free regions, scenario
# ============================================================
function Get-DiskOverview {
    Get-Disk | Where-Object { $_.BusType -ne 'File Backed Virtual' -and $_.OperationalStatus -eq 'Online' } |
        Select-Object Number, FriendlyName, BusType, PartitionStyle, HealthStatus,
            @{N='SizeGB';E={[math]::Round($_.Size/1GB,2)}},
            @{N='AllocatedGB';E={[math]::Round($_.AllocatedSize/1GB,2)}},
            @{N='FreeGB';E={[math]::Round(($_.Size-$_.AllocatedSize)/1GB,2)}},
            @{N='IsSystem';E={
                $sys = Get-Partition -DiskNumber $_.Number -ErrorAction SilentlyContinue |
                    Where-Object { $_.DriveLetter -eq 'C' }
                [bool]$sys
            }}
}

function Get-FreeRegions {
    # Vrati listu nealociranih regiona na disku, sa pozicijom (start/middle/end).
    param([int]$DiskNumber)

    $disk = Get-Disk -Number $DiskNumber
    $parts = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue |
        Sort-Object Offset
    $regions = @()
    $cursor = 1MB  # GPT header rezerva

    foreach ($p in $parts) {
        if ($p.Offset -gt $cursor + 1MB) {
            $regions += [pscustomobject]@{
                Offset = $cursor
                Size   = $p.Offset - $cursor
                Where  = if ($cursor -lt 100MB) { 'start' } else { 'middle' }
            }
        }
        $cursor = $p.Offset + $p.Size
    }
    $tail = $disk.Size - $cursor
    if ($tail -gt 100MB) {
        $regions += [pscustomobject]@{
            Offset = $cursor
            Size   = $tail
            Where  = 'end'
        }
    }
    return $regions
}

function Find-RecoveryPartitions {
    param([int]$DiskNumber)
    Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue |
        Where-Object { $_.GptType -eq $GPT_RECOVERY -or $_.Type -eq 'Recovery' }
}

function Get-DiskScenario {
    # Vrati: [pscustomobject] Scenario, Reason, Suggestion
    param([int]$DiskNumber)

    $disk  = Get-Disk -Number $DiskNumber
    $parts = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue |
        Sort-Object Offset
    $regions = Get-FreeRegions -DiskNumber $DiskNumber
    $sysPart = $parts | Where-Object { $_.DriveLetter -eq 'C' }
    $recovery= Find-RecoveryPartitions -DiskNumber $DiskNumber
    $totalGB = [math]::Round($disk.Size/1GB, 2)
    $freeGB  = [math]::Round((($regions | Measure-Object Size -Sum).Sum)/1GB, 2)

    # D - prazan disk
    if ($disk.PartitionStyle -eq 'RAW' -or -not $parts) {
        return [pscustomobject]@{
            Code='D'; Name='Empty Disk'
            Reason="Disk je prazan / neinicijalizovan ($totalGB GB)"
            FreeGB=$totalGB; SystemPart=$null; FreeRegions=$regions; Recovery=@()
        }
    }

    # Ako nema sistemske particije na ovom disku, scenario C ili E
    if (-not $sysPart) {
        if ($freeGB -gt 1) {
            return [pscustomobject]@{
                Code='C'; Name='Multi Partition (no system)'
                Reason="Nije sistemski disk; ima $freeGB GB nealocirano"
                FreeGB=$freeGB; SystemPart=$null; FreeRegions=$regions; Recovery=$recovery
            }
        }
        return [pscustomobject]@{
            Code='E'; Name='Other'
            Reason="Nije sistemski disk i nema slobodnog prostora"
            FreeGB=$freeGB; SystemPart=$null; FreeRegions=$regions; Recovery=$recovery
        }
    }

    # Postoji C: na ovom disku
    $cEnd = $sysPart.Offset + $sysPart.Size

    # B - Recovery odmah iza C: blokira sirenje
    $blockingRecovery = $recovery | Where-Object {
        $_.Offset -ge $cEnd -and ($_.Offset - $cEnd) -lt 100MB
    }
    $hasEndFree = $regions | Where-Object { $_.Where -eq 'end' -and $_.Size -gt 1GB }

    if ($blockingRecovery -and $hasEndFree) {
        return [pscustomobject]@{
            Code='B'; Name='Recovery Blocks'
            Reason="Recovery particija (offset $([math]::Round($blockingRecovery[0].Offset/1GB,2)) GB) blokira sirenje C:; ima $freeGB GB nealocirano na kraju"
            FreeGB=$freeGB; SystemPart=$sysPart; FreeRegions=$regions; Recovery=$recovery
        }
    }

    # A - Clone expand: sav slobodan prostor na kraju, nista izmedju C: i kraja (ili samo zanemarljivo)
    $partsAfterC = $parts | Where-Object { $_.Offset -ge $cEnd }
    if (-not $partsAfterC -and $hasEndFree -and ($freeGB -gt ($totalGB * 0.1))) {
        return [pscustomobject]@{
            Code='A'; Name='Clone Expand'
            Reason="Klasican post-clone scenario: sav slobodan prostor ($freeGB GB) je odmah iza C:"
            FreeGB=$freeGB; SystemPart=$sysPart; FreeRegions=$regions; Recovery=$recovery
        }
    }

    # C - vec ima vise particija
    $dataParts = $parts | Where-Object {
        $_.DriveLetter -and $_.DriveLetter -ne 'C' -and $_.Type -eq 'Basic'
    }
    if ($dataParts -or $partsAfterC) {
        return [pscustomobject]@{
            Code='C'; Name='Multi Partition'
            Reason="Disk vec ima vise particija; ima $freeGB GB nealocirano"
            FreeGB=$freeGB; SystemPart=$sysPart; FreeRegions=$regions; Recovery=$recovery
        }
    }

    # Fallback
    return [pscustomobject]@{
        Code='E'; Name='Other'
        Reason="Nepoznat layout; rucni izbor"
        FreeGB=$freeGB; SystemPart=$sysPart; FreeRegions=$regions; Recovery=$recovery
    }
}

# ============================================================
#  PREDLOG: split logika
# ============================================================
function Get-SuggestedSplit {
    # Pravilo:
    #   <= 500 GB ukupno -> sve C:
    #   500 - 1000 GB    -> 50/50
    #   > 1000 GB        -> 500 GB sistem + ostatak podaci
    param([double]$TotalGB)

    if ($TotalGB -le 500) {
        return @{ SystemGB = [math]::Floor($TotalGB) - 5; DataGB = 0; Note = 'Manji disk - sve sistemu' }
    }
    if ($TotalGB -le 1000) {
        $half = [math]::Floor($TotalGB / 2)
        return @{ SystemGB = $half; DataGB = [math]::Floor($TotalGB - $half - 2); Note = 'Disk srednje velicine - 50/50' }
    }
    return @{ SystemGB = 500; DataGB = [math]::Floor($TotalGB - 500 - 2); Note = 'Veliki disk - 500 GB sistem + ostatak podaci' }
}

# ============================================================
#  IZBOR DISKA
# ============================================================
function Select-Disk {
    param([int]$Preselected = -1)

    $all = Get-DiskOverview | Sort-Object Number
    if (-not $all) { throw 'Nema online diskova.' }

    Say-Header 'DISKOVI'
    $all | Format-Table -AutoSize | Out-String | Write-Host

    if ($Preselected -ge 0) {
        if ($all.Number -contains $Preselected) {
            Say "Koristim disk $Preselected (preselektovan parametrom)." 'Cyan'
            return $Preselected
        } else {
            Say-Warn "Disk $Preselected ne postoji - biram interaktivno."
        }
    }

    # Auto-predlog: jedini disk sa puno slobodnog ili sistemski disk
    $candidates = $all | Where-Object { $_.FreeGB -gt 1 -or $_.PartitionStyle -eq 'RAW' }
    $default = $null
    if ($candidates.Count -eq 1) { $default = $candidates[0].Number }
    elseif (($candidates | Where-Object IsSystem).Count -eq 1) {
        $default = ($candidates | Where-Object IsSystem)[0].Number
    }

    while ($true) {
        $hint = if ($null -ne $default) { " [default: $default]" } else { '' }
        $resp = Read-Host "Koji disk?$hint"
        if ([string]::IsNullOrWhiteSpace($resp) -and $null -ne $default) { return $default }
        if ($resp -match '^\d+$' -and $all.Number -contains [int]$resp) { return [int]$resp }
        Say-Warn 'Nevazeci unos.'
    }
}

# ============================================================
#  PRIKAZ: detalji diska + scenario
# ============================================================
function Show-DiskDetails {
    param([int]$DiskNumber)

    $disk = Get-Disk -Number $DiskNumber
    Say-Header "DISK $DiskNumber - $($disk.FriendlyName)"
    Say-Info ("Velicina: {0} GB | Stil: {1} | Bus: {2}" -f
        [math]::Round($disk.Size/1GB,2), $disk.PartitionStyle, $disk.BusType)

    $parts = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Sort-Object Offset
    if ($parts) {
        $parts | Select-Object PartitionNumber, DriveLetter,
            @{N='SizeGB';E={[math]::Round($_.Size/1GB,3)}},
            @{N='OffsetGB';E={[math]::Round($_.Offset/1GB,3)}},
            Type, IsBoot, IsSystem |
            Format-Table -AutoSize | Out-String | Write-Host
    }

    $regions = Get-FreeRegions -DiskNumber $DiskNumber
    if ($regions) {
        Say "Nealocirani regioni:" 'DarkCyan'
        $regions | Select-Object Where,
            @{N='OffsetGB';E={[math]::Round($_.Offset/1GB,3)}},
            @{N='SizeGB';E={[math]::Round($_.Size/1GB,3)}} |
            Format-Table -AutoSize | Out-String | Write-Host
    } else {
        Say-Info 'Nema nealociranog prostora.'
    }
}

# ============================================================
#  RECOVERY MOVE (Scenario B)
# ============================================================
function Move-RecoveryToEnd {
    <#
        Premesta postojecu Recovery particiju (koja sedi iza C: i blokira sirenje)
        na kraj diska. Postupak je standardna Microsoft procedura:
          1. reagentc /info, reagentc /disable (exportuje WinRE.wim u C:)
          2. Remove-Partition (stara Recovery)
          3. Resize C: (max ostavljajuci $RECOVERY_RESERVE_MB na kraju)
          4. New-Partition na kraju, format NTFS, label Recovery
          5. Diskpart: set id (recovery GUID) + gpt attributes 0x8000000000000001
          6. reagentc /enable (kopira WinRE.wim u novu particiju)
    #>
    param(
        [int]$DiskNumber,
        [Parameter(Mandatory)] [Microsoft.Management.Infrastructure.CimInstance] $RecoveryPartition,
        [Parameter(Mandatory)] [int64] $TargetSystemSize  # u bajtovima; novi C: posle premestanja, pre dodavanja D:
    )

    Say-Header 'PREMESTANJE RECOVERY PARTICIJE'
    Say-Warn 'Ovo je delikatna operacija - pravim backup WinRE.wim pre svega.'

    # 1) reagentc info + disable
    Invoke-Step 'Citam stanje WinRE...' { reagentc /info | Out-String | Write-Host }
    Invoke-Step 'Iskljucujem WinRE (eksport WinRE.wim u C:\Windows\System32\Recovery)...' {
        $out = reagentc /disable 2>&1 | Out-String
        Write-Host $out
        if ($LASTEXITCODE -ne 0 -and $out -notmatch 'is already disabled') {
            throw "reagentc /disable nije uspeo: $out"
        }
    }

    # 2) Obrisi staru Recovery
    Invoke-Step "Brisem staru Recovery particiju (offset $([math]::Round($RecoveryPartition.Offset/1GB,2)) GB)..." {
        Remove-Partition -DiskNumber $DiskNumber -PartitionNumber $RecoveryPartition.PartitionNumber -Confirm:$false
    }

    # 3) Resize C: tako da ostavi $RECOVERY_RESERVE_MB na kraju (od ukupnog diska)
    $disk = Get-Disk -Number $DiskNumber
    $maxAfter = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
    $reserve = $RECOVERY_RESERVE_MB * 1MB

    # Ako je TargetSystemSize 0 ili veci od max - reserve, koristi max - reserve
    $newCSize = if ($TargetSystemSize -le 0 -or $TargetSystemSize -gt ($maxAfter - $reserve)) {
        $maxAfter - $reserve
    } else {
        $TargetSystemSize
    }

    Invoke-Step ("Resize C: na {0:N2} GB (rezerva za Recovery: {1} MB)" -f ($newCSize/1GB), $RECOVERY_RESERVE_MB) {
        Resize-Partition -DriveLetter C -Size $newCSize
    }

    # 4) Nova Recovery na kraju
    $newRec = Invoke-Step "Pravim novu Recovery particiju na kraju ($RECOVERY_RESERVE_MB MB)..." {
        # Privremeno koristimo neku slovo da bismo mogli da formatiramo, pa cemo ga ukloniti
        New-Partition -DiskNumber $DiskNumber -Size ($RECOVERY_RESERVE_MB * 1MB) -GptType $GPT_RECOVERY
    }

    # Formatiranje (Format-Volume zahteva slovo ili access path)
    Invoke-Step 'Formatiram novu Recovery (NTFS, label Recovery)...' {
        $vol = Format-Volume -Partition $newRec -FileSystem NTFS -NewFileSystemLabel 'Recovery' -Confirm:$false
    }

    # 5) Diskpart: set GPT atributi
    Invoke-Step 'Postavljam GPT atribute za Recovery (no-letter + platform-required)...' {
        $script = @"
select disk $DiskNumber
select partition $($newRec.PartitionNumber)
gpt attributes=0x8000000000000001
exit
"@
        $tmp = New-TemporaryFile
        $script | Out-File $tmp -Encoding ascii
        diskpart /s $tmp | Out-Null
        Remove-Item $tmp -Force
    }

    # 6) reagentc enable
    Invoke-Step 'Aktiviram WinRE u novoj Recovery particiji...' {
        $out = reagentc /enable 2>&1 | Out-String
        Write-Host $out
        if ($LASTEXITCODE -ne 0) { throw "reagentc /enable nije uspeo: $out" }
    }
    Say-Ok 'Recovery uspesno premesten.'
}

# ============================================================
#  AKCIJE: resize, new, init, delete
# ============================================================
function Invoke-ResizeC {
    param([int64]$NewSize)
    Invoke-Step ("Prosirujem C: na {0:N2} GB" -f ($NewSize/1GB)) {
        Resize-Partition -DriveLetter C -Size $NewSize
    }
}

function Invoke-NewDataPartition {
    param(
        [int]$DiskNumber,
        [int64]$Size,           # 0 = max raspolozivi
        [char]$Letter,
        [string]$Label
    )
    $params = @{ DiskNumber = $DiskNumber; DriveLetter = $Letter }
    if ($Size -le 0) { $params.UseMaximumSize = $true } else { $params.Size = $Size }

    $newPart = Invoke-Step ("Pravim particiju ({0}: {1})" -f $Letter,
        $(if ($Size -le 0) { 'max' } else { '{0:N2} GB' -f ($Size/1GB) })) {
        New-Partition @params
    }
    Invoke-Step "Formatiram ${Letter}: kao NTFS, label '$Label'" {
        Format-Volume -DriveLetter $Letter -FileSystem NTFS -NewFileSystemLabel $Label -Confirm:$false | Out-Null
    }
    return $newPart
}

function Invoke-InitializeDisk {
    param([int]$DiskNumber)
    Invoke-Step "Inicijalizujem disk $DiskNumber kao GPT" {
        Initialize-Disk -Number $DiskNumber -PartitionStyle GPT -Confirm:$false
    }
}

# ============================================================
#  PLAN: pravljenje plana po scenariju
# ============================================================
function Build-Plan {
    param(
        [pscustomobject]$Analysis,
        [int]$RequestedSystemGB,
        [char]$Letter,
        [string]$Label
    )
    $plan = @{
        Steps    = @()      # lista [pscustomobject] @{ Type; Description; Action }
        Summary  = ''
        Scenario = $Analysis.Code
    }
    $disk = Get-Disk -Number $Analysis.SystemPart.DiskNumber 2>$null
    if (-not $disk) { $disk = Get-Disk | Where-Object Number -eq $Analysis.SystemPart.DiskNumber }
    $totalGB = [math]::Round($disk.Size/1GB, 2)

    switch ($Analysis.Code) {
        'A' {
            # Clone expand: resize C: + nova D:
            $sugg = Get-SuggestedSplit -TotalGB $totalGB
            $sysGB = if ($RequestedSystemGB -gt 0) { $RequestedSystemGB } else { $sugg.SystemGB }
            $maxC  = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
            if (($sysGB * 1GB) -gt $maxC) {
                throw "Trazena velicina C: ($sysGB GB) preko maksimuma ($([math]::Round($maxC/1GB,2)) GB)."
            }
            $plan.Summary = "Scenario A: prosiri C: na $sysGB GB; ako ostane prostora, napravi ${Letter}: ($Label) u ostatku"
            $plan.Steps += [pscustomobject]@{
                Type='Resize-C'; Description="Resize C: na $sysGB GB"
                Action={ Invoke-ResizeC -NewSize ($sysGB * 1GB) }.GetNewClosure()
            }
            $plan.Steps += [pscustomobject]@{
                Type='New-D'; Description="Nova ${Letter}: u preostalom prostoru, NTFS, label '$Label'"
                Action={ Invoke-NewDataPartition -DiskNumber $Analysis.SystemPart.DiskNumber -Size 0 -Letter $Letter -Label $Label }.GetNewClosure()
            }
        }
        'B' {
            # Recovery blokira: premesti recovery + resize + new
            $sugg = Get-SuggestedSplit -TotalGB $totalGB
            $sysGB = if ($RequestedSystemGB -gt 0) { $RequestedSystemGB } else { $sugg.SystemGB }
            $blockingRec = $Analysis.Recovery | Sort-Object Offset | Select-Object -First 1
            $plan.Summary = "Scenario B: premesti Recovery na kraj; resize C: na $sysGB GB; nova ${Letter}: u ostatku"
            $plan.Steps += [pscustomobject]@{
                Type='Move-Recovery'; Description='Premestanje Recovery particije na kraj diska'
                Action={ Move-RecoveryToEnd -DiskNumber $Analysis.SystemPart.DiskNumber -RecoveryPartition $blockingRec -TargetSystemSize ($sysGB * 1GB) }.GetNewClosure()
            }
            $plan.Steps += [pscustomobject]@{
                Type='New-D'; Description="Nova ${Letter}: u preostalom prostoru, NTFS, label '$Label'"
                Action={ Invoke-NewDataPartition -DiskNumber $Analysis.SystemPart.DiskNumber -Size 0 -Letter $Letter -Label $Label }.GetNewClosure()
            }
        }
        'C' {
            # Multi partition: ponudi nove particije iz nealociranog (bez diranja postojecih)
            $endRegion = $Analysis.FreeRegions | Where-Object Where -eq 'end' | Select-Object -First 1
            if (-not $endRegion) { throw "Scenario C bez slobodnog prostora na kraju - koristi napredni mod." }
            $plan.Summary = "Scenario C: napravi novu ${Letter}: ($Label) u {0:N2} GB nealociranog prostora" -f ($endRegion.Size/1GB)
            $plan.Steps += [pscustomobject]@{
                Type='New-D'; Description="Nova ${Letter}: u nealociranom prostoru, NTFS, label '$Label'"
                Action={ Invoke-NewDataPartition -DiskNumber $disk.Number -Size 0 -Letter $Letter -Label $Label }.GetNewClosure()
            }
        }
        'D' {
            # Empty disk: init + jedna ili dve particije
            $sugg = Get-SuggestedSplit -TotalGB $totalGB
            $plan.Summary = "Scenario D: inicijalizuj GPT, napravi ${Letter}: ($Label) preko celog diska"
            $plan.Steps += [pscustomobject]@{
                Type='Init'; Description="Init GPT na disku $($disk.Number)"
                Action={ Invoke-InitializeDisk -DiskNumber $disk.Number }.GetNewClosure()
            }
            $plan.Steps += [pscustomobject]@{
                Type='New-D'; Description="Nova ${Letter}: preko celog diska, NTFS, label '$Label'"
                Action={ Invoke-NewDataPartition -DiskNumber $disk.Number -Size 0 -Letter $Letter -Label $Label }.GetNewClosure()
            }
        }
        default {
            throw "Scenario $($Analysis.Code) - automatski plan nije implementiran. Koristi napredni mod."
        }
    }
    return $plan
}

function Show-Plan {
    param($Plan)
    Say-Header 'PLAN'
    Say $Plan.Summary 'Cyan'
    Write-Host ''
    $i = 1
    foreach ($s in $Plan.Steps) {
        Write-Host ("  {0}. {1}" -f $i, $s.Description)
        $i++
    }
}

function Invoke-Plan {
    param($Plan)
    Say-Header 'IZVRSAVANJE'
    $i = 1; $total = $Plan.Steps.Count
    foreach ($s in $Plan.Steps) {
        Say-Step $i $total $s.Description
        & $s.Action
        $i++
    }
    Say-Ok "Sve operacije zavrsene."
}

# ============================================================
#  MENI / NAPREDNI MOD
# ============================================================
function Show-Menu {
    param($Analysis)
    Say-Header 'MENI'
    Write-Host '  1) Prihvati predlog (default)'
    Write-Host '  2) Custom split (sam unosim velicine)'
    Write-Host '  3) Sve na sistemski disk (samo prosiri C:)'
    Write-Host '  4) Samo nova particija (ne diraj C:)'
    Write-Host '  5) Napredno - pojedinacne komande'
    Write-Host '  0) Izlaz bez promena'
    Read-Host '  Izbor'
}

function Run-Advanced {
    param($Analysis)
    while ($true) {
        Say-Header 'NAPREDNO'
        Write-Host '  1) Resize C:'
        Write-Host '  2) Nova particija u nealociranom'
        Write-Host '  3) Obrisi particiju (oprez)'
        Write-Host '  4) Premesti Recovery na kraj'
        Write-Host '  5) Format particiju'
        Write-Host '  6) Promeni slovo / label'
        Write-Host '  7) Prikazi disk ponovo'
        Write-Host '  0) Nazad'
        $c = Read-Host '  Izbor'
        switch ($c) {
            '1' {
                $g = Read-Host 'Nova velicina C: u GB'
                if ($g -match '^\d+$') { Invoke-ResizeC -NewSize ([int]$g * 1GB) }
            }
            '2' {
                $l = Read-Host "Slovo (default: $DataLetter)"
                if (-not $l) { $l = $DataLetter }
                $lab = Read-Host "Label (default: $DataLabel)"
                if (-not $lab) { $lab = $DataLabel }
                $g = Read-Host 'Velicina u GB (Enter = max)'
                $sz = if ($g -match '^\d+$') { [int]$g * 1GB } else { 0 }
                Invoke-NewDataPartition -DiskNumber $Analysis.SystemPart.DiskNumber -Size $sz -Letter $l[0] -Label $lab
            }
            '3' {
                $pn = Read-Host 'PartitionNumber za brisanje'
                $part = Get-Partition -DiskNumber $Analysis.SystemPart.DiskNumber -PartitionNumber $pn
                Show-DiskDetails -DiskNumber $Analysis.SystemPart.DiskNumber
                if (Confirm-Yes "Stvarno obrisati particiju $pn?" 'OBRISI') {
                    Remove-Partition -DiskNumber $Analysis.SystemPart.DiskNumber -PartitionNumber $pn -Confirm:$false
                    Say-Ok 'Obrisano.'
                }
            }
            '4' {
                $rec = Find-RecoveryPartitions -DiskNumber $Analysis.SystemPart.DiskNumber | Sort-Object Offset | Select-Object -First 1
                if (-not $rec) { Say-Warn 'Nema Recovery particije.' }
                else { Move-RecoveryToEnd -DiskNumber $Analysis.SystemPart.DiskNumber -RecoveryPartition $rec -TargetSystemSize 0 }
            }
            '5' {
                $l = Read-Host 'Slovo particije za format'
                $lab = Read-Host 'Novi label'
                Format-Volume -DriveLetter $l[0] -FileSystem NTFS -NewFileSystemLabel $lab -Confirm:$false | Out-Null
                Say-Ok 'Formatirano.'
            }
            '6' {
                $cur = Read-Host 'Trenutno slovo'
                $new = Read-Host 'Novo slovo (Enter = preskoci)'
                $lab = Read-Host 'Novi label (Enter = preskoci)'
                if ($new) { Set-Partition -DriveLetter $cur[0] -NewDriveLetter $new[0] }
                if ($lab) { Set-Volume -DriveLetter $cur[0] -NewFileSystemLabel $lab }
                Say-Ok 'Promenjeno.'
            }
            '7' { Show-DiskDetails -DiskNumber $Analysis.SystemPart.DiskNumber }
            '0' { return }
            default { Say-Warn 'Nevazeci izbor.' }
        }
    }
}

# ============================================================
#  GLAVNI TOK
# ============================================================
function Main {
    Initialize-Log
    Say-Header 'PARTITION WIZARD'
    Say-Info ("Log: {0}" -f $Script:LogPath)
    if ($Script:DryRun) { Say-Warn 'DRY-RUN mod - nista nece biti izvrseno.' }

    if (-not (Test-Administrator)) { Invoke-SelfElevate }

    # 1. Izbor diska
    $diskNo = Select-Disk -Preselected $DiskNumber

    # 2. Analiza
    Show-DiskDetails -DiskNumber $diskNo
    $analysis = if ($Scenario -ne 'Auto') {
        # Forsirani scenario - samo se izgenerise minimal analiza za potrebe plana
        $a = Get-DiskScenario -DiskNumber $diskNo
        $a.Code = $Scenario
        $a
    } else {
        Get-DiskScenario -DiskNumber $diskNo
    }

    Say-Header "DETEKTOVAN SCENARIO: $($analysis.Code) - $($analysis.Name)"
    Say-Info $analysis.Reason

    if ($analysis.Code -eq 'E') {
        Say-Warn 'Automatski plan nije moguc - prelazim u napredni mod.'
        Run-Advanced -Analysis $analysis
        return
    }

    # 3. Predlog + meni
    if (-not $AutoConfirm) {
        $choice = Show-Menu -Analysis $analysis
    } else {
        $choice = '1'
    }

    switch ($choice) {
        '0' { Say 'Izlaz bez promena.' 'Yellow'; return }
        '5' { Run-Advanced -Analysis $analysis; return }
        '3' {
            # Sve na sistem
            $maxC = (Get-PartitionSupportedSize -DriveLetter C).SizeMax
            $plan = @{ Summary = "Prosiri C: na maksimum ({0:N2} GB)" -f ($maxC/1GB)
                       Steps = @([pscustomobject]@{Type='Resize-C';Description='Resize C: na max';
                           Action={ Invoke-ResizeC -NewSize $maxC }.GetNewClosure()}) }
        }
        '4' {
            # Samo nova D:
            $plan = @{ Summary = "Nova ${DataLetter}: ($DataLabel) u nealociranom"
                       Steps = @([pscustomobject]@{Type='New-D';Description="Nova ${DataLetter}: max NTFS '$DataLabel'";
                           Action={ Invoke-NewDataPartition -DiskNumber $diskNo -Size 0 -Letter $DataLetter -Label $DataLabel }.GetNewClosure()}) }
        }
        '2' {
            $g = Read-Host 'Velicina C: u GB'
            if (-not ($g -match '^\d+$')) { Say-Err 'Neispravno.'; return }
            $SystemSizeGB = [int]$g
            $plan = Build-Plan -Analysis $analysis -RequestedSystemGB $SystemSizeGB -Letter $DataLetter -Label $DataLabel
        }
        default {
            $plan = Build-Plan -Analysis $analysis -RequestedSystemGB $SystemSizeGB -Letter $DataLetter -Label $DataLabel
        }
    }

    # 4. Prikaz plana + potvrda
    Show-Plan -Plan $plan
    if (-not (Confirm-Yes 'Nastaviti?')) { Say 'Otkazano.' 'Yellow'; return }

    # 5. Izvrsavanje
    Invoke-Plan -Plan $plan

    # 6. Verifikacija
    Say-Header 'VERIFIKACIJA'
    Show-DiskDetails -DiskNumber $diskNo
    Get-Volume | Where-Object DriveLetter | Sort-Object DriveLetter |
        Format-Table DriveLetter, FileSystemLabel, FileSystem,
            @{N='SizeGB';E={[math]::Round($_.Size/1GB,2)}},
            @{N='FreeGB';E={[math]::Round($_.SizeRemaining/1GB,2)}} -AutoSize |
        Out-String | Write-Host

    Say-Ok 'Gotovo.'
    Say-Info ("Log: {0}" -f $Script:LogPath)
}

# ============================================================
#  ENTRY POINT
# ============================================================
try {
    Main
} catch {
    Say-Err "FATALNA GRESKA: $($_.Exception.Message)"
    Write-Log "FATAL: $($_.Exception.Message)`n$($_.ScriptStackTrace)" 'FATAL'
    exit 1
}
