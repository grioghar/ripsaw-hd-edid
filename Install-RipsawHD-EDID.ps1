<#
.SYNOPSIS
EDID override for the Razer Ripsaw HD's HDMI passthrough: native resolution of the
monitor behind it, HDR, deep colour and extra modes. Unofficial; not affiliated with Razer.

.DESCRIPTION
The Ripsaw HD needs no vendor driver. Windows sees its HDMI input as a monitor
(ID RZR0000) and reads the Ripsaw's EDID, which advertises 3840x2160@60 as native and
no HDR, whatever display is connected behind it. This script writes a standard Windows
EDID override (the EDID_OVERRIDE registry value) built from the Ripsaw's own EDID plus
what the monitor behind it really supports, taken from the EDID Windows recorded when
that monitor was once connected directly to this PC.

Features (-Features, comma separated; default: Native,Color,Hdr,DeepColor,ExtraModes,Range):
  Native      Monitor's native resolution as the preferred mode (60 Hz or below)
  Color       Monitor's colour primaries, white point and gamma (Windows uses these for
              HDR and automatic colour management)
  Hdr         BT.2020 colorimetry + HDR static metadata (HDR10, HLG if the monitor has it)
  DeepColor   10/12/16-bit RGB / 4:4:4 over HDMI, as far as the monitor supports it
  ExtraModes  2560x1440@60 plus the monitor's other timings (60 Hz or below)
  Range       Monitor's video capability block (selectable full/limited range), if it has one
  Audio       Monitor's audio formats and speaker layout. NOT in the default set: it may
              break audio on the Ripsaw's USB capture side.

Hardware limits that no override can change: 60 Hz, 600 MHz (HDMI 2.0), no VRR.

.EXAMPLE
.\Install-RipsawHD-EDID.ps1 -ListMonitors
.EXAMPLE
.\Install-RipsawHD-EDID.ps1 -Monitor GSM772E -RestartGpu
.EXAMPLE
.\Install-RipsawHD-EDID.ps1 -Monitor "LG HDR" -Features Native,Hdr -DryRun
.EXAMPLE
.\Install-RipsawHD-EDID.ps1 -Monitor GSM772E -ColorProfile -RestartGpu
.EXAMPLE
.\Install-RipsawHD-EDID.ps1 -Uninstall -RestartGpu
#>
[CmdletBinding()]
param(
    # Monitor behind the Ripsaw: its ID (e.g. GSM772E) or part of its name, as shown by -ListMonitors.
    # Without it only generic features are applied (HDR10, 10/12-bit, 2560x1440@60).
    [string]$Monitor,
    [string[]]$Features = @('Native', 'Color', 'Hdr', 'DeepColor', 'ExtraModes', 'Range'),
    # Also generate an ICC profile from the monitor's EDID and set it as the Ripsaw display's
    # default for the current user. Needs -Monitor. Windows applies it only while HDR is off.
    [switch]$ColorProfile,
    [switch]$ListMonitors,   # list the monitors Windows has an EDID for, then exit
    [switch]$Uninstall,      # remove the override
    [switch]$DryRun,         # build and print the new EDID, change nothing
    [switch]$RestartGpu      # restart the display adapter afterwards (screens blank briefly)
)
$ErrorActionPreference = 'Stop'
$enumDisplay = 'HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY'
$enumRoot    = "$enumDisplay\RZR0000"
$backupKey   = 'HKLM:\SOFTWARE\ripsaw-hd-edid'   # hardware EDID saved before the first override
$maxClockMHz = 600
$maxHz       = 61

$allFeatures = 'Native', 'Color', 'Hdr', 'DeepColor', 'ExtraModes', 'Range', 'Audio'
$Features = @($Features | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
foreach ($f in $Features) { if ($allFeatures -notcontains $f) { throw "Unknown feature '$f'. Valid: $($allFeatures -join ', ')" } }
function Test-Feature([string]$name) { $Features -contains $name }

# Ripsaw HD factory EDID (RZR0000, 2018 week 40). Used only when the hardware EDID
# can no longer be read from the registry because an override is already active.
$factoryEdidHex = '00FFFFFFFFFFFF004B52000000000000281C010380502D782E5BD5A7554EA226105054200000314081C0D1C00101010101010101010108E80030F2705A80B0588A006D552100001E2B2F00A0A0A029503020350055502100001E000000FD003B461F8C3C000A202020202020000000FC005269707361772048440A2020200158020331704B61100403131F5D5E5F600123090601830100006D030C002000083C20006001020367D85DC401788003E20F01023A801871382D40582C4500BA882100001E04740030F2705A80B0588A0055502100001E08E80030F2705A80B0588A0055502100001E0000000000000000000000000000000000000000000000001F'

# ---------- helpers ----------

function ConvertFrom-Hex([string]$h) {
    $b = New-Object byte[] ($h.Length / 2)
    for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($h.Substring($i * 2, 2), 16) }
    return , $b
}
function ConvertTo-Hex([byte[]]$b) { ($b | ForEach-Object { $_.ToString('X2') }) -join '' }

function Set-Checksum([byte[]]$block) {
    $sum = 0
    for ($i = 0; $i -lt 127; $i++) { $sum += $block[$i] }
    $block[127] = [byte]((256 - ($sum % 256)) % 256)
}
function Test-Checksum([byte[]]$edid, [int]$offset) {
    $sum = 0
    for ($i = 0; $i -lt 128; $i++) { $sum += $edid[$offset + $i] }
    return ($sum % 256) -eq 0
}

# Reads an 18-byte detailed timing; $null if the slot is not a timing.
function Get-Dtd([byte[]]$b, [int]$o) {
    $clock = ([int]$b[$o] + [int]$b[$o + 1] * 256) / 100.0
    if ($clock -eq 0) { return $null }
    $w  = [int]$b[$o + 2] + (([int]$b[$o + 4] -band 0xF0) -shr 4) * 256
    $hb = [int]$b[$o + 3] + ([int]$b[$o + 4] -band 0x0F) * 256
    $h  = [int]$b[$o + 5] + (([int]$b[$o + 7] -band 0xF0) -shr 4) * 256
    $vb = [int]$b[$o + 6] + ([int]$b[$o + 7] -band 0x0F) * 256
    if ($w -eq 0 -or $h -eq 0) { return $null }
    $hz = $clock * 1e6 / (($w + $hb) * ($h + $vb))
    [pscustomobject]@{
        W = $w; H = $h; Hz = $hz; Clock = $clock
        Interlaced = (([int]$b[$o + 17] -band 0x80) -ne 0)
        Key = "${w}x${h}@$([int][math]::Round($hz))"
        Bytes = [byte[]]$b[$o..($o + 17)]
    }
}

# CVT reduced-blanking (v1) timing as an 18-byte detailed timing; $null above the clock limit.
function New-CvtRbDtd([int]$w, [int]$h, [double]$hz, [int]$mmW, [int]$mmH) {
    $vsync = 10
    if     ($w * 3  -eq $h * 4)  { $vsync = 4 }
    elseif ($w * 9  -eq $h * 16) { $vsync = 5 }
    elseif ($w * 10 -eq $h * 16) { $vsync = 6 }
    elseif ($w * 4  -eq $h * 5 -or $w * 9 -eq $h * 15) { $vsync = 7 }
    $hPeriod = ((1000000.0 / $hz) - 460) / $h
    $vblank = [int][math]::Floor(460 / $hPeriod) + 1
    if ($vblank -lt 3 + $vsync + 6) { $vblank = 3 + $vsync + 6 }
    $clock = [math]::Floor($hz * ($h + $vblank) * ($w + 160) / 1e6 / 0.25) * 0.25
    if ($clock -gt $maxClockMHz) { return $null }
    $c = [int]($clock * 100)
    $b = [byte[]]@(
        ($c -band 0xFF), ($c -shr 8),
        ($w -band 0xFF), 160, ((($w -shr 8) -shl 4) -band 0xF0),
        ($h -band 0xFF), ($vblank -band 0xFF), (((($h -shr 8) -shl 4) -band 0xF0) -bor ($vblank -shr 8)),
        48, 32, ((3 -shl 4) -bor $vsync), 0,
        ($mmW -band 0xFF), ($mmH -band 0xFF), (((($mmW -shr 8) -shl 4) -band 0xF0) -bor ($mmH -shr 8)),
        0, 0, 0x1A)
    return , $b
}

# Data blocks and detailed timings of a CTA-861 extension block (block 1).
function Get-Cta([byte[]]$edid) {
    $blocks = New-Object System.Collections.ArrayList
    $dtds = New-Object System.Collections.ArrayList
    if ($edid.Length -ge 256 -and $edid[128] -eq 0x02 -and $edid[130] -ge 4) {
        $ext = [byte[]]$edid[128..255]
        $d = [int]$ext[2]
        $i = 4
        while ($i -lt $d) {
            $len = [int]$ext[$i] -band 0x1F
            [void]$blocks.Add([byte[]]$ext[$i..($i + $len)])
            $i += 1 + $len
        }
        for ($o = $d; $o + 18 -le 127; $o += 18) {
            $t = Get-Dtd $ext $o
            if (-not $t) { break }
            [void]$dtds.Add($t)
        }
    }
    [pscustomobject]@{ Blocks = $blocks; Dtds = $dtds }
}

# First data block with the given tag (and extended tag when tag is 7).
function Find-Block($blocks, [int]$tag, [int]$extTag = -1) {
    foreach ($b in $blocks) {
        if ((([int]$b[0]) -shr 5) -ne $tag) { continue }
        if ($tag -eq 7 -and $b.Length -gt 1 -and [int]$b[1] -ne $extTag) { continue }
        return , $b
    }
    return $null
}
function Test-HdmiVsdb([byte[]]$b) {
    ((([int]$b[0]) -shr 5) -eq 3) -and $b.Length -ge 7 -and $b[1] -eq 0x03 -and $b[2] -eq 0x0C -and $b[3] -eq 0x00
}

function Get-EdidName([byte[]]$e) {
    foreach ($o in 54, 72, 90, 108) {
        if ($e[$o] -eq 0 -and $e[$o + 1] -eq 0 -and $e[$o + 3] -eq 0xFC) {
            return (-join ($e[($o + 5)..($o + 17)] | Where-Object { $_ -ge 0x20 } | ForEach-Object { [char]$_ })).Trim()
        }
    }
    return ''
}

# Monitors (other than the Ripsaw) that Windows has stored an EDID for.
function Get-StoredMonitors {
    $found = foreach ($m in Get-ChildItem $enumDisplay -ErrorAction SilentlyContinue) {
        if ($m.PSChildName -eq 'RZR0000') { continue }
        foreach ($inst in Get-ChildItem $m.PSPath -ErrorAction SilentlyContinue) {
            $e = (Get-ItemProperty (Join-Path $inst.PSPath 'Device Parameters') -ErrorAction SilentlyContinue).EDID
            if ($e -and $e.Length -ge 128) {
                [pscustomobject]@{ Id = $m.PSChildName; Name = (Get-EdidName $e); Edid = [byte[]]$e }
            }
        }
    }
    $found | Group-Object Id | ForEach-Object { $_.Group | Sort-Object { $_.Edid.Length } -Descending | Select-Object -First 1 }
}

# ---------- EDID builder ----------

# $src: Ripsaw hardware EDID (256 bytes). $mon: monitor EDID or $null.
# Returns @{ Edid = byte[256]; Notes = string[] }.
function Build-Edid([byte[]]$src, [byte[]]$mon) {
    if ($src.Length -ne 256) { throw "Expected a 256-byte Ripsaw EDID (base + 1 extension), got $($src.Length)." }
    if ($src[8] -ne 0x4B -or $src[9] -ne 0x52) { throw 'Source EDID manufacturer is not RZR.' }
    if ($src[128] -ne 0x02 -or $src[129] -ne 0x03) { throw 'Ripsaw extension block is not CTA-861 revision 3.' }
    $notes = New-Object System.Collections.ArrayList
    $base = [byte[]]$src[0..127]
    $srcCta = Get-Cta $src
    $monCta = $null; $monPref = $null; $monTimings = @()
    if ($mon) {
        $monCta = Get-Cta $mon
        $monPref = Get-Dtd $mon 54
        $all = @(foreach ($o in 54, 72, 90, 108) { Get-Dtd $mon $o }) + @($monCta.Dtds)
        $monTimings = @($all | Where-Object { $_ -and -not $_.Interlaced -and $_.Clock -le $maxClockMHz -and $_.Hz -le $maxHz })
    }
    $used = @{}   # timing keys already placed

    # Native: monitor's preferred timing as the first detailed timing.
    if ((Test-Feature 'Native') -and $mon) {
        $native = $null
        if ($monPref) {
            if ($monTimings | Where-Object { $_.Key -eq $monPref.Key -and $_.Clock -eq $monPref.Clock }) {
                $native = $monPref
            } else {
                $native = $monTimings | Where-Object { $_.W -eq $monPref.W -and $_.H -eq $monPref.H } | Sort-Object Hz -Descending | Select-Object -First 1
                if (-not $native) {
                    $mmW = [int]$monPref.Bytes[12] + (([int]$monPref.Bytes[14] -band 0xF0) -shr 4) * 256
                    $mmH = [int]$monPref.Bytes[13] + ([int]$monPref.Bytes[14] -band 0x0F) * 256
                    $cvt = New-CvtRbDtd $monPref.W $monPref.H 60 $mmW $mmH
                    if ($cvt) { $native = Get-Dtd $cvt 0 }
                }
            }
        }
        if ($native) {
            [Array]::Copy($native.Bytes, 0, $base, 54, 18)
            $base[21] = $mon[21]; $base[22] = $mon[22]
            [void]$notes.Add("Native mode: $($native.W)x$($native.H) @ $('{0:N2}' -f $native.Hz) Hz, $($native.Clock) MHz")
        } else {
            [void]$notes.Add('Native mode: skipped, the monitor has no native timing within 60 Hz / 600 MHz')
        }
    } elseif (Test-Feature 'Native') {
        [void]$notes.Add('Native mode: skipped, needs -Monitor')
    }
    $first = Get-Dtd $base 54
    if ($first) { $used[$first.Key] = $true }

    # Color: monitor's gamma and chromaticity (red, green, blue, white point).
    if ((Test-Feature 'Color') -and $mon) {
        $base[23] = $mon[23]
        [Array]::Copy($mon, 25, $base, 25, 10)
        $xy = foreach ($i in 0..7) {
            $lo = [int]$mon[25 + [int][math]::Floor($i / 4)]
            ([int]$mon[27 + $i] * 4 + (($lo -shr (6 - 2 * ($i % 4))) -band 3)) / 1024.0
        }
        [void]$notes.Add(('Colour: monitor primaries R({0:N3},{1:N3}) G({2:N3},{3:N3}) B({4:N3},{5:N3}) W({6:N3},{7:N3}), gamma {8:N2}' -f ($xy + (([int]$mon[23] + 100) / 100.0))))
    } elseif (Test-Feature 'Color') {
        [void]$notes.Add('Colour: skipped, needs -Monitor')
    }

    # ExtraModes: 2560x1440@60 in the second base slot, the monitor's other timings in the extension.
    $extTimings = New-Object System.Collections.ArrayList
    if (Test-Feature 'ExtraModes') {
        $fits1440 = (-not $monPref) -or ($monPref.W -ge 2560 -and $monPref.H -ge 1440)
        if ($fits1440 -and -not $used['2560x1440@60'] -and (Get-Dtd $base 72)) {
            $mmW = [int]$base[66] + (([int]$base[68] -band 0xF0) -shr 4) * 256
            $mmH = [int]$base[67] + ([int]$base[68] -band 0x0F) * 256
            $qhd = New-CvtRbDtd 2560 1440 60 $mmW $mmH
            [Array]::Copy($qhd, 0, $base, 72, 18)
            $used['2560x1440@60'] = $true
            [void]$notes.Add('Extra mode: 2560x1440 @ 60 Hz (replaces the Ripsaw''s 2560x1440 @ 30 Hz)')
        }
        foreach ($t in ($monTimings | Sort-Object @{ Expression = { $_.W * $_.H }; Descending = $true }, @{ Expression = 'Hz'; Descending = $true })) {
            if ($used[$t.Key]) { continue }
            $used[$t.Key] = $true
            [void]$extTimings.Add($t)
        }
    }
    # The Ripsaw's own extension timings follow, minus any that were just added above.
    $monExtra = $extTimings.Count
    $added = @{}
    foreach ($t in $extTimings) { $added[$t.Key] = $true }
    foreach ($o in 54, 72) {
        $now = Get-Dtd $base $o; $was = Get-Dtd $src $o
        if ($now -and (-not $was -or $now.Key -ne $was.Key)) { $added[$now.Key] = $true }
    }
    foreach ($t in $srcCta.Dtds) {
        if (-not $added[$t.Key]) { [void]$extTimings.Add($t) }
    }
    Set-Checksum $base

    # Data blocks.
    $out = New-Object System.Collections.Generic.List[byte]
    $monVsdb = $null
    if ($monCta) { $monVsdb = $monCta.Blocks | Where-Object { Test-HdmiVsdb $_ } | Select-Object -First 1 }
    $monHdr = $null; $monColor = $null; $monVcdb = $null; $monAudio = $null; $monSpeaker = $null
    if ($monCta) {
        $monHdr = Find-Block $monCta.Blocks 7 6; $monColor = Find-Block $monCta.Blocks 7 5; $monVcdb = Find-Block $monCta.Blocks 7 0
        $monAudio = Find-Block $monCta.Blocks 1; $monSpeaker = Find-Block $monCta.Blocks 4
    }
    $addHdr = (Test-Feature 'Hdr') -and ((-not $mon) -or $monHdr)
    $addVcdb = (Test-Feature 'Range') -and $monVcdb
    foreach ($blk in $srcCta.Blocks) {
        $blk = [byte[]]$blk.Clone()
        $tag = ([int]$blk[0]) -shr 5
        if ($tag -eq 7 -and $blk.Length -gt 1) {
            if ($addHdr -and $blk[1] -in 5, 6) { continue }
            if ($addVcdb -and $blk[1] -eq 0) { continue }
        }
        if ($tag -eq 1 -and (Test-Feature 'Audio') -and $monAudio) { $blk = $monAudio; [void]$notes.Add('Audio: formats copied from the monitor') }
        if ($tag -eq 4 -and (Test-Feature 'Audio') -and $monSpeaker) { $blk = $monSpeaker }
        if ((Test-Feature 'DeepColor') -and (Test-HdmiVsdb $blk)) {
            $bits = 0x30
            if ($mon) { $bits = 0; if ($monVsdb) { $bits = [int]$monVsdb[6] -band 0x70 } }
            $blk[6] = [byte]([int]$blk[6] -bor $bits)
            $names = @(); if ($bits -band 0x10) { $names += '10' }; if ($bits -band 0x20) { $names += '12' }; if ($bits -band 0x40) { $names += '16' }
            if ($names) { [void]$notes.Add("Deep colour: $($names -join '/')-bit RGB / 4:4:4") }
            else { [void]$notes.Add('Deep colour: not added, the monitor''s EDID has no HDMI deep colour flags (recorded from a non-HDMI input?)') }
        }
        $out.AddRange([byte[]]$blk)
    }
    if ((Test-Feature 'Audio') -and -not $monAudio) { [void]$notes.Add('Audio: skipped, needs -Monitor with an audio block') }
    if ($addHdr) {
        if ($monHdr) {
            if ($monColor) { $out.AddRange([byte[]]$monColor) } else { $out.AddRange([byte[]](0xE3, 0x05, 0xC0, 0x00)) }
            $out.AddRange([byte[]]$monHdr)
            $eotf = @(); if ($monHdr[2] -band 0x04) { $eotf += 'HDR10 (ST 2084)' }; if ($monHdr[2] -band 0x08) { $eotf += 'HLG' }
            [void]$notes.Add("HDR: $($eotf -join ' + '), BT.2020, luminance values from the monitor")
        } else {
            $out.AddRange([byte[]](0xE3, 0x05, 0xC0, 0x00))    # colorimetry: BT2020 YCC + BT2020 RGB
            $out.AddRange([byte[]](0xE3, 0x06, 0x05, 0x01))    # HDR static metadata: SDR + ST 2084, type 1
            [void]$notes.Add('HDR: generic HDR10 (ST 2084), BT.2020, no luminance values')
        }
    } elseif (Test-Feature 'Hdr') {
        [void]$notes.Add('HDR: not added, the monitor''s EDID does not advertise HDR')
    }
    if ($addVcdb) { $out.AddRange([byte[]]$monVcdb); [void]$notes.Add('Range: video capability block copied from the monitor') }
    elseif (Test-Feature 'Range') { [void]$notes.Add('Range: nothing to add, the monitor has no video capability block') }

    # Assemble the extension block.
    $d = 4 + $out.Count
    if ($d -gt 127) { throw 'Data blocks do not fit in the extension block.' }
    $ext = New-Object byte[] 128
    [Array]::Copy($src, 128, $ext, 0, 4)
    $out.CopyTo($ext, 4)
    $ext[2] = [byte]$d
    $room = [int][math]::Floor((127 - $d) / 18)
    $placed = 0
    foreach ($t in $extTimings) {
        if ($placed -ge $room) { break }
        [Array]::Copy($t.Bytes, 0, $ext, $d + 18 * $placed, 18)
        if ($placed -lt $monExtra) { [void]$notes.Add("Extra mode: $($t.W)x$($t.H) @ $('{0:N2}' -f $t.Hz) Hz (from the monitor)") }
        $placed++
    }
    Set-Checksum $ext
    @{ Edid = [byte[]]($base + $ext); Notes = $notes }
}

# ---------- ICC colour profile (-ColorProfile) ----------

function Mul3($a, $b) {
    $r = New-Object 'double[,]' 3, 3
    for ($i = 0; $i -lt 3; $i++) { for ($j = 0; $j -lt 3; $j++) { $s = 0.0; for ($k = 0; $k -lt 3; $k++) { $s += $a[$i, $k] * $b[$k, $j] }; $r[$i, $j] = $s } }
    return , $r
}
function MulV($a, [double[]]$v) {
    $r = New-Object double[] 3
    for ($i = 0; $i -lt 3; $i++) { $r[$i] = $a[$i, 0] * $v[0] + $a[$i, 1] * $v[1] + $a[$i, 2] * $v[2] }
    return , $r
}
function Inv3($m) {
    $det = $m[0,0]*($m[1,1]*$m[2,2]-$m[1,2]*$m[2,1]) - $m[0,1]*($m[1,0]*$m[2,2]-$m[1,2]*$m[2,0]) + $m[0,2]*($m[1,0]*$m[2,1]-$m[1,1]*$m[2,0])
    $r = New-Object 'double[,]' 3, 3
    $r[0,0] =  ($m[1,1]*$m[2,2]-$m[1,2]*$m[2,1])/$det; $r[0,1] = -($m[0,1]*$m[2,2]-$m[0,2]*$m[2,1])/$det; $r[0,2] =  ($m[0,1]*$m[1,2]-$m[0,2]*$m[1,1])/$det
    $r[1,0] = -($m[1,0]*$m[2,2]-$m[1,2]*$m[2,0])/$det; $r[1,1] =  ($m[0,0]*$m[2,2]-$m[0,2]*$m[2,0])/$det; $r[1,2] = -($m[0,0]*$m[1,2]-$m[0,2]*$m[1,0])/$det
    $r[2,0] =  ($m[1,0]*$m[2,1]-$m[1,1]*$m[2,0])/$det; $r[2,1] = -($m[0,0]*$m[2,1]-$m[0,1]*$m[2,0])/$det; $r[2,2] =  ($m[0,0]*$m[1,1]-$m[0,1]*$m[1,0])/$det
    return , $r
}
function ConvertTo-Xyz([double]$x, [double]$y) { return , [double[]]@(($x / $y), 1.0, ((1 - $x - $y) / $y)) }

# RGB colorants adapted to D50 (Bradford), native white and the adaptation matrix,
# from xy chromaticities in the order Rx,Ry,Gx,Gy,Bx,By,Wx,Wy.
function Get-Colorants([double[]]$xy) {
    $r = ConvertTo-Xyz $xy[0] $xy[1]; $g = ConvertTo-Xyz $xy[2] $xy[3]; $b = ConvertTo-Xyz $xy[4] $xy[5]; $w = ConvertTo-Xyz $xy[6] $xy[7]
    $m = New-Object 'double[,]' 3, 3
    for ($i = 0; $i -lt 3; $i++) { $m[$i, 0] = $r[$i]; $m[$i, 1] = $g[$i]; $m[$i, 2] = $b[$i] }
    $s = MulV (Inv3 $m) $w
    for ($i = 0; $i -lt 3; $i++) { for ($j = 0; $j -lt 3; $j++) { $m[$i, $j] = $m[$i, $j] * $s[$j] } }
    $brad = New-Object 'double[,]' 3, 3
    $vals = 0.8951, 0.2664, -0.1614, -0.7502, 1.7135, 0.0367, 0.0389, -0.0685, 1.0296
    for ($i = 0; $i -lt 9; $i++) { $brad[[int][math]::Floor($i / 3), ($i % 3)] = $vals[$i] }
    $cs = MulV $brad $w; $cd = MulV $brad ([double[]]@(0.9642, 1.0, 0.8249))
    $diag = New-Object 'double[,]' 3, 3
    for ($i = 0; $i -lt 3; $i++) { $diag[$i, $i] = $cd[$i] / $cs[$i] }
    $chad = Mul3 (Inv3 $brad) (Mul3 $diag $brad)
    @{ M = (Mul3 $chad $m); White = $w; Chad = $chad }
}

function ConvertTo-BE32([long]$v) { return , [byte[]]@((($v -shr 24) -band 0xFF), (($v -shr 16) -band 0xFF), (($v -shr 8) -band 0xFF), ($v -band 0xFF)) }
function ConvertTo-S15([double]$v) { $n = [long][math]::Round($v * 65536); if ($n -lt 0) { $n += 4294967296 }; return (ConvertTo-BE32 $n) }
function ConvertTo-Sig([string]$s) { return , [Text.Encoding]::ASCII.GetBytes($s) }
function ConvertTo-XyzTag([double[]]$v) { return , [byte[]]((ConvertTo-Sig 'XYZ ') + (ConvertTo-BE32 0) + (ConvertTo-S15 $v[0]) + (ConvertTo-S15 $v[1]) + (ConvertTo-S15 $v[2])) }

# ICC v2.1 matrix/TRC display profile from an EDID's chromaticity and gamma.
function New-EdidIccProfile([byte[]]$edid, [string]$description) {
    $ref = Get-Colorants ([double[]]@(0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290))   # sRGB must give the standard values
    $refM = $ref.M
    $d0 = $refM[0, 0] - 0.4361; $d1 = $refM[1, 1] - 0.7169; $d2 = $refM[2, 2] - 0.7141
    if ([math]::Abs($d0) -gt 0.0006 -or [math]::Abs($d1) -gt 0.0006 -or [math]::Abs($d2) -gt 0.0006) { throw 'Colour math self-test failed.' }
    $xy = foreach ($i in 0..7) {
        $lo = [int]$edid[25 + [int][math]::Floor($i / 4)]
        ([int]$edid[27 + $i] * 4 + (($lo -shr (6 - 2 * ($i % 4))) -band 3)) / 1024.0
    }
    if ($xy[1] -le 0 -or $xy[3] -le 0 -or $xy[5] -le 0 -or $xy[7] -le 0) { throw 'The monitor EDID has no usable chromaticity data.' }
    $gamma = 2.2
    if ($edid[23] -ne 0xFF) { $gamma = ([int]$edid[23] + 100) / 100.0 }
    $c = Get-Colorants ([double[]]$xy)

    $descBytes = [byte[]]([Text.Encoding]::ASCII.GetBytes($description) + [byte]0)
    $desc = [byte[]]((ConvertTo-Sig 'desc') + (ConvertTo-BE32 0) + (ConvertTo-BE32 $descBytes.Length) + $descBytes + (New-Object byte[] 78))
    $cprt = [byte[]]((ConvertTo-Sig 'text') + (ConvertTo-BE32 0) + [Text.Encoding]::ASCII.GetBytes('Generated from the monitor EDID. No copyright claimed.') + [byte]0)
    $g8 = [int][math]::Round($gamma * 256)
    $curv = [byte[]]((ConvertTo-Sig 'curv') + (ConvertTo-BE32 0) + (ConvertTo-BE32 1) + [byte[]]@((($g8 -shr 8) -band 0xFF), ($g8 -band 0xFF)))
    $chad = [byte[]]((ConvertTo-Sig 'sf32') + (ConvertTo-BE32 0))
    $chadM = $c.Chad; $colM = $c.M
    foreach ($i in 0..2) { foreach ($j in 0..2) { $v = $chadM[$i, $j]; $chad = [byte[]]($chad + (ConvertTo-S15 $v)) } }
    $tags = [ordered]@{ desc = $desc; cprt = $cprt; wtpt = (ConvertTo-XyzTag $c.White) }
    $col = 0
    foreach ($t in 'rXYZ', 'gXYZ', 'bXYZ') { $tags[$t] = ConvertTo-XyzTag ([double[]]@($colM[0, $col], $colM[1, $col], $colM[2, $col])); $col++ }
    foreach ($t in 'rTRC', 'gTRC', 'bTRC') { $tags[$t] = $curv }
    $tags['chad'] = $chad

    $tableSize = 4 + 12 * $tags.Count
    $data = New-Object System.Collections.Generic.List[byte]
    $table = New-Object System.Collections.Generic.List[byte]
    $table.AddRange([byte[]](ConvertTo-BE32 $tags.Count))
    $curvOffset = 0
    foreach ($name in $tags.Keys) {
        $bytes = [byte[]]$tags[$name]
        if ($name -eq 'gTRC' -or $name -eq 'bTRC') { $off = $curvOffset }     # the three curves share one element
        else {
            $off = 128 + $tableSize + $data.Count
            $data.AddRange($bytes)
            $pad = (4 - ($bytes.Length % 4)) % 4
            if ($pad) { $data.AddRange((New-Object byte[] $pad)) }
            if ($name -eq 'rTRC') { $curvOffset = $off }
        }
        $table.AddRange([byte[]]((ConvertTo-Sig $name) + (ConvertTo-BE32 $off) + (ConvertTo-BE32 $bytes.Length)))
    }
    $total = 128 + $tableSize + $data.Count
    $now = (Get-Date).ToUniversalTime()
    $hdr = New-Object System.Collections.Generic.List[byte]
    $hdr.AddRange([byte[]]((ConvertTo-BE32 $total) + (ConvertTo-BE32 0) + [byte[]]@(2, 0x10, 0, 0) + (ConvertTo-Sig 'mntr') + (ConvertTo-Sig 'RGB ') + (ConvertTo-Sig 'XYZ ')))
    foreach ($v in $now.Year, $now.Month, $now.Day, $now.Hour, $now.Minute, $now.Second) { $hdr.AddRange([byte[]]@((($v -shr 8) -band 0xFF), ($v -band 0xFF))) }
    $hdr.AddRange([byte[]]((ConvertTo-Sig 'acsp') + (ConvertTo-Sig 'MSFT') + (New-Object byte[] 24) + (ConvertTo-S15 0.9642) + (ConvertTo-S15 1.0) + (ConvertTo-S15 0.8249)))
    $hdr.AddRange((New-Object byte[] (128 - $hdr.Count)))
    return , [byte[]]($hdr.ToArray() + $table.ToArray() + $data.ToArray())
}

function Initialize-ColorApi {
    if ('RipsawColorApi' -as [type]) { return }
    Add-Type @'
using System; using System.Runtime.InteropServices;
public class RipsawColorApi {
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint f, out uint np, out uint nm);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint f, ref uint np, IntPtr p, ref uint nm, IntPtr m, IntPtr z);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(IntPtr req);
    [DllImport("mscms.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool InstallColorProfileW(IntPtr machine, string path);
    [DllImport("mscms.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool UninstallColorProfileW(IntPtr machine, string name, bool delete);
    [DllImport("mscms.dll", CharSet = CharSet.Unicode)] static extern int ColorProfileAddDisplayAssociation(int scope, string name, long adapter, uint sourceId, bool setDefault, bool advancedColor);
    [DllImport("mscms.dll", CharSet = CharSet.Unicode)] static extern int ColorProfileRemoveDisplayAssociation(int scope, string name, long adapter, uint sourceId, bool advancedColor);
    public static long Adapter; public static uint Source;
    // Finds the active display whose monitor device path contains monId (e.g. RZR0000).
    public static bool FindDisplay(string monId) {
        uint np, nm; if (GetDisplayConfigBufferSizes(2, out np, out nm) != 0) return false;
        IntPtr p = Marshal.AllocHGlobal((int)np * 72), m = Marshal.AllocHGlobal((int)nm * 64), n = Marshal.AllocHGlobal(420);
        try {
            if (QueryDisplayConfig(2, ref np, p, ref nm, m, IntPtr.Zero) != 0) return false;
            for (int i = 0; i < np; i++) {
                for (int k = 0; k < 420; k++) Marshal.WriteByte(n, k, 0);
                Marshal.WriteInt32(n, 0, 2); Marshal.WriteInt32(n, 4, 420);
                Marshal.WriteInt64(n, 8, Marshal.ReadInt64(p, i * 72 + 20)); Marshal.WriteInt32(n, 16, Marshal.ReadInt32(p, i * 72 + 28));
                if (DisplayConfigGetDeviceInfo(n) != 0) continue;
                string path = Marshal.PtrToStringUni(new IntPtr(n.ToInt64() + 164));
                if (path != null && path.IndexOf(monId, StringComparison.OrdinalIgnoreCase) >= 0) {
                    Adapter = Marshal.ReadInt64(p, i * 72); Source = (uint)Marshal.ReadInt32(p, i * 72 + 8); return true;
                }
            }
            return false;
        } finally { Marshal.FreeHGlobal(p); Marshal.FreeHGlobal(m); Marshal.FreeHGlobal(n); }
    }
    public static bool Install(string path) { return InstallColorProfileW(IntPtr.Zero, path); }
    public static bool Uninstall(string name) { return UninstallColorProfileW(IntPtr.Zero, name, true); }
    // Windows keeps two default-profile slots per display: the standard one, and one used while
    // automatic colour management (advanced colour) is active. advancedColor selects the slot.
    public static int Associate(string name, bool advancedColor) { return ColorProfileAddDisplayAssociation(1, name, Adapter, Source, true, advancedColor); }
    public static int Dissociate(string name, bool advancedColor) { return ColorProfileRemoveDisplayAssociation(1, name, Adapter, Source, advancedColor); }
}
'@
}

$colorDir = Join-Path $env:WINDIR 'System32\spool\drivers\color'

# Installs the profile and makes it the current user's default for the Ripsaw display.
function Install-DisplayProfile([string]$name, [byte[]]$bytes) {
    Initialize-ColorApi
    $tmpDir = Join-Path $env:TEMP ('ripsaw-hd-edid-' + [guid]::NewGuid().ToString('N'))
    New-Item $tmpDir -ItemType Directory | Out-Null
    try {
        $tmp = Join-Path $tmpDir $name
        [IO.File]::WriteAllBytes($tmp, $bytes)
        if (Test-Path (Join-Path $colorDir $name)) { [void][RipsawColorApi]::Uninstall($name) }
        if (-not [RipsawColorApi]::Install($tmp)) { throw "Windows refused to install the colour profile $name." }
    } finally { Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue }
    if ([RipsawColorApi]::FindDisplay('RZR0000')) {
        $hr = [RipsawColorApi]::Associate($name, $false)
        if ($hr -ne 0) { throw ('Could not set the colour profile as default (0x{0:X8}).' -f $hr) }
        $hrAc = [RipsawColorApi]::Associate($name, $true)
        "Colour profile: installed $name and set as default for the Ripsaw HD display (applies while HDR is off)."
        if ($hrAc -ne 0) { 'Colour profile: could not set it for automatic colour management mode (0x{0:X8}); it applies in standard colour mode only.' -f $hrAc }
    } else {
        "Colour profile: installed $name, but the Ripsaw HD display is not active, so it was not set as default. Run again when it is."
    }
}

# Removes every profile this script installed (RipsawHD-*-EDID.icm).
function Remove-DisplayProfiles {
    $files = @(Get-ChildItem $colorDir -Filter 'RipsawHD-*-EDID.icm' -ErrorAction SilentlyContinue)
    if (-not $files) { return }
    Initialize-ColorApi
    $active = [RipsawColorApi]::FindDisplay('RZR0000')
    foreach ($f in $files) {
        if ($active) { [void][RipsawColorApi]::Dissociate($f.Name, $false); [void][RipsawColorApi]::Dissociate($f.Name, $true) }
        [void][RipsawColorApi]::Uninstall($f.Name)
        if (Test-Path $f.FullName) { "Colour profile: could not remove $($f.Name)." } else { "Colour profile: removed $($f.Name)." }
    }
}

# ---------- main ----------

if ($ListMonitors) {
    Get-StoredMonitors | ForEach-Object {
        $p = Get-Dtd $_.Edid 54
        $cta = Get-Cta $_.Edid
        [pscustomobject]@{
            Id = $_.Id; Name = $_.Name
            Native = $(if ($p) { "$($p.W)x$($p.H) @ $([int][math]::Round($p.Hz)) Hz" } else { '?' })
            HDR = [bool](Find-Block $cta.Blocks 7 6)
            HDMI = [bool]($cta.Blocks | Where-Object { Test-HdmiVsdb $_ })
        }
    } | Format-Table -AutoSize
    return
}

$instances = @(Get-ChildItem $enumRoot -ErrorAction SilentlyContinue)
if (-not $instances) { throw "No Ripsaw HD monitor entry found under $enumRoot. Is its HDMI input connected to this PC?" }

$monEdid = $null; $monMatch = $null
if ($Monitor -and -not $Uninstall) {
    $match = @(Get-StoredMonitors | Where-Object { $_.Id -eq $Monitor -or $_.Name -like "*$Monitor*" })
    if ($match.Count -eq 0) { throw "No stored monitor matches '$Monitor'. Run with -ListMonitors. The monitor must have been connected directly to this PC once." }
    if ($match.Count -gt 1) { throw "'$Monitor' matches several monitors: $(($match | ForEach-Object { $_.Id }) -join ', '). Use the ID." }
    $monMatch = $match[0]
    $monEdid = $monMatch.Edid
    "Monitor: $($monMatch.Id) '$($monMatch.Name)'"
}

# Colour profile: per user and needs no admin rights, so it runs here, before elevation
# (the elevated copy is started without -ColorProfile).
if ($ColorProfile -and -not $Uninstall) {
    if (-not $monEdid) { throw '-ColorProfile needs -Monitor.' }
    $profileName = "RipsawHD-$($monMatch.Id)-EDID.icm"
    $profileBytes = New-EdidIccProfile $monEdid "$($monMatch.Name) ($($monMatch.Id)) via Ripsaw HD, from EDID"
    if ($DryRun) { "Colour profile: would install $profileName ($($profileBytes.Length) bytes) and set it as default for the Ripsaw HD display." }
    else { Install-DisplayProfile $profileName $profileBytes }
}
if ($Uninstall -and -not $DryRun) { Remove-DisplayProfiles }

# Self-elevate (not needed for -DryRun).
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $DryRun -and -not $isAdmin) {
    $a = @('-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    if ($Uninstall)  { $a += '-Uninstall' }
    else {
        if ($Monitor) { $a += '-Monitor', "`"$Monitor`"" }
        $a += '-Features', ($Features -join ',')
    }
    if ($RestartGpu) { $a += '-RestartGpu' }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $a
    return
}

foreach ($inst in $instances) {
    $name = $inst.PSChildName
    $params = Join-Path $inst.PSPath 'Device Parameters'
    $ovr = Join-Path $params 'EDID_OVERRIDE'
    if ($Uninstall) {
        if (Test-Path $ovr) { Remove-Item $ovr -Recurse -Force; "Removed override: $name" }
        else { "No override present: $name" }
        continue
    }

    # Hardware EDID: saved copy, else the registry (only valid while no override is active), else factory.
    $src = $null
    $saved = (Get-ItemProperty $backupKey -ErrorAction SilentlyContinue).$name
    if ($saved) { $src = [byte[]]$saved }
    elseif (-not (Test-Path $ovr)) {
        $src = [byte[]](Get-ItemProperty $params).EDID
        if (-not $DryRun) {
            if (-not (Test-Path $backupKey)) { New-Item $backupKey | Out-Null }
            Set-ItemProperty $backupKey -Name $name -Value $src -Type Binary
        }
    } else {
        $src = ConvertFrom-Hex $factoryEdidHex
        'Note: an override is already active and no saved hardware EDID exists; using the built-in Ripsaw HD factory EDID.'
        if (-not $DryRun) {
            # Remember it: after an uninstall the registry still shows the old override until the next restart.
            if (-not (Test-Path $backupKey)) { New-Item $backupKey | Out-Null }
            Set-ItemProperty $backupKey -Name $name -Value $src -Type Binary
        }
    }
    if (-not ((Test-Checksum $src 0) -and (Test-Checksum $src 128))) { throw "Ripsaw EDID for $name has a bad checksum." }

    $result = Build-Edid $src $monEdid
    $new = $result.Edid
    "Instance: $name"
    $result.Notes | ForEach-Object { "  $_" }
    if ($DryRun) {
        "  Block 0 : $(ConvertTo-Hex $new[0..127])"
        "  Block 1 : $(ConvertTo-Hex $new[128..255])"
        continue
    }
    if (-not (Test-Path $ovr)) { New-Item $ovr | Out-Null }
    Set-ItemProperty $ovr -Name '0' -Value ([byte[]]$new[0..127]) -Type Binary
    Set-ItemProperty $ovr -Name '1' -Value ([byte[]]$new[128..255]) -Type Binary
    "  Installed."
}

if ($DryRun) { return }

if ($RestartGpu) {
    $mon = Get-PnpDevice -PresentOnly -Class Monitor | Where-Object InstanceId -like 'DISPLAY\RZR0000\*' | Select-Object -First 1
    if (-not $mon) { 'Ripsaw HD is not connected right now; the change applies when it is next plugged in.' }
    else {
        $gpu = (Get-PnpDeviceProperty -InstanceId $mon.InstanceId -KeyName DEVPKEY_Device_Parent).Data
        "Restarting display adapter $gpu (screens will blank for a few seconds)..."
        Disable-PnpDevice -InstanceId $gpu -Confirm:$false
        Enable-PnpDevice -InstanceId $gpu -Confirm:$false
        'Done.'
    }
} else {
    'Reboot (or rerun with -RestartGpu) for the change to take effect.'
}
if (-not $Uninstall -and (Test-Feature 'Audio')) { 'Audio formats change only after a reboot: restarting the display adapter does not restart the HDMI audio device.' }
if (-not $Uninstall) { 'Then: Settings > System > Display > select the Ripsaw HD > choose the recommended resolution and turn on "Use HDR".' }
