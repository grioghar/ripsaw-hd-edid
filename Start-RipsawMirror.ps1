<#
.SYNOPSIS
Mirrors one monitor onto the Ripsaw HD's HDMI input with OBS Studio, so the Ripsaw can capture
a monitor it could not capture directly (21:9, HDR, high refresh).

.DESCRIPTION
For the split setup described in the README: the monitor is connected straight to the GPU and
the Ripsaw's HDMI IN sits on its own GPU output as an extended 1920x1080 SDR display, without
the EDID override.

The script creates an OBS profile and scene collection named "RipsawMirror" (your other profiles
and scenes are not changed), with one Display Capture of the source monitor fitted to the
Ripsaw's resolution, and starts OBS with a fullscreen projector on the Ripsaw display. The PC's
default sound output is also sent to the Ripsaw's HDMI audio.

It changes one global OBS setting: "Save projectors on exit" is turned on, because that is how
OBS reopens the projector at start. OBS will also remember RipsawMirror as its current profile.

Needs OBS Studio 30 or newer. Tested with OBS 33 on Windows 11 with an NVIDIA GPU.

.EXAMPLE
.\Start-RipsawMirror.ps1 -Source GSM772E
.EXAMPLE
.\Start-RipsawMirror.ps1 -Source GSM772E -Fit Crop
.EXAMPLE
.\Start-RipsawMirror.ps1 -Stop
#>
[CmdletBinding()]
param(
    [string]$Source,                    # monitor to mirror: part of its hardware ID or name, e.g. GSM772E (see -ListMonitors)
    [string]$Target = 'RZR0000',        # display to mirror onto: the Ripsaw HD
    [ValidateSet('Letterbox', 'Crop', 'Stretch')]
    [string]$Fit = 'Letterbox',         # whole picture with bars / fill and cut the sides / fill and distort
    [int]$ProjectorMonitor = -1,        # OBS's number for the target display; worked out when left at -1
    [switch]$KeepHdrToneMapping,        # let OBS tone-map HDR itself (dimmer here) instead of capturing as SDR
    [switch]$NoAudio,                   # do not send the PC's sound to the Ripsaw
    [string]$ObsPath = "$env:ProgramFiles\obs-studio\bin\64bit\obs64.exe",
    [switch]$ListMonitors,
    [switch]$Stop                       # close OBS
)
$ErrorActionPreference = 'Stop'
$obsData = Join-Path $env:APPDATA 'obs-studio'
$name = 'RipsawMirror'

Add-Type @'
using System; using System.Text; using System.Collections.Generic; using System.Runtime.InteropServices;
public class RipsawMirrorApi {
    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint paths, IntPtr p, ref uint modes, IntPtr m, IntPtr z);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(IntPtr req);
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName; public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra; public int dmFields;
        public int dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput; public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName; public short dmLogPixels; public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency, a, b, c, d, e, f, g, h; }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettingsEx(string dev, int mode, ref DEVMODE dm, int flags);
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);

    // One line per active display: friendly name | monitor device path | \\.\DISPLAYn | x | y | width | height | primary
    public static List<string> Displays() {
        var o = new List<string>(); uint np, nm; GetDisplayConfigBufferSizes(2, out np, out nm);
        IntPtr p = Marshal.AllocHGlobal((int)np * 72), m = Marshal.AllocHGlobal((int)nm * 64);
        if (QueryDisplayConfig(2, ref np, p, ref nm, m, IntPtr.Zero) != 0) return o;
        for (int i = 0; i < np; i++) {
            IntPtr t = Marshal.AllocHGlobal(420); for (int k = 0; k < 420; k++) Marshal.WriteByte(t, k, 0);
            Marshal.WriteInt32(t, 0, 2); Marshal.WriteInt32(t, 4, 420); Marshal.WriteInt64(t, 8, Marshal.ReadInt64(p, i * 72 + 20)); Marshal.WriteInt32(t, 16, Marshal.ReadInt32(p, i * 72 + 28));
            DisplayConfigGetDeviceInfo(t);
            IntPtr s = Marshal.AllocHGlobal(84); for (int k = 0; k < 84; k++) Marshal.WriteByte(s, k, 0);
            Marshal.WriteInt32(s, 0, 1); Marshal.WriteInt32(s, 4, 84); Marshal.WriteInt64(s, 8, Marshal.ReadInt64(p, i * 72)); Marshal.WriteInt32(s, 16, Marshal.ReadInt32(p, i * 72 + 8));
            DisplayConfigGetDeviceInfo(s);
            string gdi = Marshal.PtrToStringUni(new IntPtr(s.ToInt64() + 20));
            var dm = new DEVMODE(); dm.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE)); EnumDisplaySettingsEx(gdi, -1, ref dm, 0);
            o.Add(Marshal.PtrToStringUni(new IntPtr(t.ToInt64() + 36)) + "|" + Marshal.PtrToStringUni(new IntPtr(t.ToInt64() + 164)) + "|" + gdi + "|" +
                  dm.dmPositionX + "|" + dm.dmPositionY + "|" + dm.dmPelsWidth + "|" + dm.dmPelsHeight + "|" + (dm.dmPositionX == 0 && dm.dmPositionY == 0));
        }
        return o;
    }
    // Minimises OBS's main window to the taskbar (a projector goes blank if OBS is hidden in the tray).
    public static bool MinimizeObs() {
        bool done = false;
        EnumWindows((h, l) => { var s = new StringBuilder(256); GetWindowText(h, s, 256); string t = s.ToString();
            if (IsWindowVisible(h) && t.StartsWith("OBS ") && t.Contains("Profile:")) { ShowWindow(h, 6); done = true; return false; } return true; }, IntPtr.Zero);
        return done;
    }
}
'@

function Get-Displays {
    foreach ($line in [RipsawMirrorApi]::Displays()) {
        $f = $line -split '\|'
        [pscustomobject]@{ Name = $f[0]; Path = $f[1]; Device = $f[2]; X = [int]$f[3]; Y = [int]$f[4]; Width = [int]$f[5]; Height = [int]$f[6]; Primary = ($f[7] -eq 'True') }
    }
}
function Find-Display([string]$part) {
    $hit = @(Get-Displays | Where-Object { $_.Path -like "*$part*" -or $_.Name -like "*$part*" })
    if ($hit.Count -ne 1) { throw "Expected one active display matching '$part', found $($hit.Count). Run with -ListMonitors." }
    $hit[0]
}
function Write-Utf8([string]$path, [string]$text) { [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding $false)) }
function Stop-Obs {
    $p = @(Get-Process obs64 -ErrorAction SilentlyContinue)
    if (-not $p) { return }
    $p | ForEach-Object { [void]$_.CloseMainWindow() }
    for ($i = 0; $i -lt 10 -and (Get-Process obs64 -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
    if (Get-Process obs64 -ErrorAction SilentlyContinue) {
        Get-Process obs64 | Stop-Process -Force; Start-Sleep 1
        # a forced stop leaves OBS's "unclean shutdown" marker behind, which would hold the next start at a dialog
        Get-ChildItem (Join-Path $obsData '.sentinel') -Force -ErrorAction SilentlyContinue | Remove-Item -Force
    }
}

if ($ListMonitors) { Get-Displays | Format-Table -AutoSize Name, Device, Width, Height, X, Y, Primary, Path; return }
if ($Stop) { Stop-Obs; 'OBS closed.'; return }
if (-not $Source) { throw 'Give the monitor to mirror with -Source (see -ListMonitors).' }
if (-not (Test-Path $ObsPath)) { throw "OBS Studio not found at $ObsPath. Install it, or pass -ObsPath." }
if (-not (Test-Path $obsData)) { throw "OBS has never been started for this user ($obsData is missing). Start OBS once, close it, and run this again." }

$src = Find-Display $Source
$dst = Find-Display $Target
if ($src.Device -eq $dst.Device) { throw 'Source and target are the same display.' }
"Mirroring $($src.Name) ($($src.Width)x$($src.Height)) onto $($dst.Name) ($($dst.Width)x$($dst.Height)), fit: $Fit"

# OBS numbers displays with the primary first, then the others in Windows' order.
if ($ProjectorMonitor -lt 0) {
    $order = @(Get-Displays | Sort-Object @{ Expression = { -not $_.Primary } }, @{ Expression = { [int]($_.Device -replace '\D') } })
    $ProjectorMonitor = [array]::IndexOf(@($order.Device), $dst.Device)
}

Stop-Obs

# --- profile ---
$pd = Join-Path $obsData "basic\profiles\$name"; New-Item -ItemType Directory -Force $pd | Out-Null
$ini = @("[General]", "Name=$name", "", "[Video]", "BaseCX=$($dst.Width)", "BaseCY=$($dst.Height)", "OutputCX=$($dst.Width)", "OutputCY=$($dst.Height)",
         "FPSType=0", "FPSCommon=60", "ColorFormat=NV12", "ColorSpace=709", "ColorRange=Partial", "")
if (-not $NoAudio) {
    $ep = @(Get-PnpDevice -PresentOnly -Class AudioEndpoint -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -like "*$($dst.Name)*" })
    if ($ep.Count -eq 1) {
        $ini += @("[Audio]", "MonitoringDeviceId=$(($ep[0].InstanceId -replace '^SWD\\MMDEVAPI\\', '').ToLower())", "MonitoringDeviceName=$($ep[0].FriendlyName)", "SampleRate=48000", "ChannelSetup=Stereo", "")
        "Sound: default output is also sent to $($ep[0].FriendlyName)"
    } else { $NoAudio = $true; "Sound: no single audio output named like '$($dst.Name)' found; sound is not sent." }
}
Write-Utf8 (Join-Path $pd 'basic.ini') ($ini -join "`r`n")

# --- scene collection ---
$boundsType = @{ Letterbox = 2; Crop = 3; Stretch = 1 }[$Fit]
$capId = [guid]::NewGuid().ToString()
$half = $dst.Height / 2.0   # OBS stores positions relative to the canvas: origin at the centre, unit = half the height
$collection = [ordered]@{
    name = $name
    DesktopAudioDevice1 = [ordered]@{ name = 'Desktop Audio'; uuid = [guid]::NewGuid().ToString(); id = 'wasapi_output_capture'; versioned_id = 'wasapi_output_capture'
        settings = @{ device_id = 'default' }; mixers = 255; volume = 1.0; enabled = $true; muted = $false; monitoring_type = $(if ($NoAudio) { 0 } else { 1 }) }
    sources = @(
        [ordered]@{ name = 'Source monitor'; uuid = $capId; id = 'monitor_capture'; versioned_id = 'monitor_capture'; mixers = 0; volume = 1.0; enabled = $true; muted = $false
            settings = [ordered]@{ method = 0; monitor_id = $src.Path; capture_cursor = $true; force_sdr = (-not $KeepHdrToneMapping) } },
        [ordered]@{ name = 'Mirror'; uuid = [guid]::NewGuid().ToString(); id = 'scene'; versioned_id = 'scene'; mixers = 0; volume = 1.0; enabled = $true; muted = $false
            settings = [ordered]@{ id_counter = 1; custom_size = $false; items = @([ordered]@{
                name = 'Source monitor'; source_uuid = $capId; visible = $true; locked = $true; rot = 0.0; id = 1
                scale_ref = @{ x = [double]$dst.Width; y = [double]$dst.Height }
                align = 5; bounds_type = $boundsType; bounds_align = 0; bounds_crop = $false
                crop_left = 0; crop_top = 0; crop_right = 0; crop_bottom = 0
                pos = @{ x = 0.0; y = 0.0 }; pos_rel = @{ x = -($dst.Width / 2.0) / $half; y = -1.0 }
                scale = @{ x = 1.0; y = 1.0 }; scale_rel = @{ x = 1.0; y = 1.0 }
                bounds = @{ x = [double]$dst.Width; y = [double]$dst.Height }; bounds_rel = @{ x = $dst.Width / $half; y = 2.0 }
                scale_filter = 'lanczos'; blend_method = 'default'; blend_type = 'normal' }) } }
    )
    groups = @(); scene_order = @(@{ name = 'Mirror' }); current_scene = 'Mirror'; current_program_scene = 'Mirror'
    current_transition = 'Fade'; transition_duration = 300; transitions = @()
    saved_projectors = @([ordered]@{ monitor = $ProjectorMonitor; type = 1; name = 'Mirror' })
    preview_locked = $false; scaling_enabled = $false
    resolution = @{ x = $dst.Width; y = $dst.Height }; version = 2
}
$scenes = Join-Path $obsData 'basic\scenes'; New-Item -ItemType Directory -Force $scenes | Out-Null
Write-Utf8 (Join-Path $scenes "$name.json") ($collection | ConvertTo-Json -Depth 14)
Remove-Item (Join-Path $scenes "$name.json.bak") -ErrorAction SilentlyContinue

# --- OBS reopens saved projectors only when this setting is on ---
$userIni = Join-Path $obsData 'user.ini'
if (Test-Path $userIni) {
    $u = Get-Content $userIni -Raw
    if ($u -match '(?m)^SaveProjectors=false\r?$') { Write-Utf8 $userIni ($u -replace '(?m)^SaveProjectors=false(\r?)$', 'SaveProjectors=true$1') }
    elseif ($u -notmatch '(?m)^SaveProjectors=') { Write-Utf8 $userIni ($u -replace '(?m)^\[BasicWindow\](\r?)$', "[BasicWindow]`$1`nSaveProjectors=true`$1") }
}

# Not --minimize-to-tray: the projector renders nothing while OBS is hidden in the tray.
Start-Process -FilePath $ObsPath -WorkingDirectory (Split-Path $ObsPath) -ArgumentList '--profile', $name, '--collection', $name
for ($i = 0; $i -lt 30 -and -not [RipsawMirrorApi]::MinimizeObs(); $i++) { Start-Sleep 1 }
"OBS is running, minimised on the taskbar, with a fullscreen projector on display $ProjectorMonitor ($($dst.Name))."
'Leave it running while you capture. To stop: .\Start-RipsawMirror.ps1 -Stop'
'If the projector opened on the wrong screen, close it (Esc) and rerun with -ProjectorMonitor 0, 1, 2 ...'
