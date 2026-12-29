# ripsaw-hd-edid

EDID override for the **Razer Ripsaw HD** capture card's HDMI passthrough on Windows.
It makes Windows treat the Ripsaw's HDMI input as the monitor that is really connected
behind it: native resolution, HDR, 10/12-bit colour and extra modes.

Unofficial. Not affiliated with or endorsed by Razer.

## The problem

When a PC feeds the Ripsaw HD's HDMI input, Windows does not see the monitor behind the
Ripsaw. It sees the Ripsaw itself (monitor ID `RZR0000`), whose EDID says:

- native resolution 3840x2160 @ 60 Hz, whatever monitor is attached
- no HDR, no BT.2020
- no 10/12-bit RGB
- 2560x1440 only at 30 Hz

So a 3440x1440 ultrawide behind the Ripsaw gets a 4K picture scaled down (soft text and
icons), and Windows offers no HDR switch.

The Ripsaw HD has no vendor driver to fix this: it uses Windows' built-in drivers. What
Windows believes about the display comes only from the EDID, and Windows has a standard
way to replace an EDID: the `EDID_OVERRIDE` registry value. This script builds one.

## What it does

It takes the Ripsaw's own EDID and merges in what your monitor really supports. The
monitor's details come from the EDID that Windows recorded when that monitor was once
connected **directly** to the PC (ideally by HDMI).

| Feature | What is added | Default |
|---|---|---|
| `Native` | Monitor's native resolution as the preferred mode (60 Hz or below) | on |
| `Color` | Monitor's colour primaries, white point and gamma, which Windows uses for HDR and automatic colour management | on |
| `Hdr` | BT.2020 colorimetry and HDR static metadata (HDR10; HLG if the monitor has it), with the monitor's luminance values | on |
| `DeepColor` | 10/12/16-bit RGB / 4:4:4, as far as the monitor supports it | on |
| `ExtraModes` | 2560x1440 @ 60 Hz, plus the monitor's other timings at 60 Hz or below | on |
| `Range` | Monitor's video capability block (selectable full/limited range), if it has one | on |
| `Audio` | Monitor's audio formats and speaker layout | **off** |

`Audio` is off by default because the Ripsaw also captures the audio; formats beyond
its own 2-channel 16-bit PCM (44.1 / 48 kHz) may break the sound on the USB capture side.
Audio changes need a reboot: `-RestartGpu` restarts the display adapter, not the HDMI
audio device.

### Colour profile (`-ColorProfile`)

With `-ColorProfile` the script also generates an ICC display profile from the monitor's
EDID (primaries, white point, gamma), installs it, and sets it as the Ripsaw display's
default for the current user. This is what a monitor "driver" from the manufacturer
normally provides.

- Windows applies ICC profiles only while **HDR is off**. With HDR on, Windows uses the
  colour data in the EDID instead, which the `Color` feature supplies.
- With HDR off, Windows 11 may run the display in automatic colour management mode, which
  has its own default-profile slot. The script sets the profile in both slots.
- The values are the nominal ones the manufacturer wrote into the EDID, not a
  measurement of your panel. Only a colorimeter gives a profile for your own unit.
- Do not reuse a manufacturer profile from a different model, even one with the same
  name: its gamut can be very different.

Without `-Monitor`, only generic features are applied: HDR10 without luminance values,
10/12-bit colour and 2560x1440 @ 60 Hz.

## What it cannot do

These are limits of the Ripsaw HD's HDMI 2.0 passthrough hardware. No EDID changes them.

- Above 60 Hz. Timings above 60 Hz are left out on purpose.
- Above 3840x2160 @ 60 Hz (600 MHz pixel clock).
- VRR / G-Sync / FreeSync, Dolby Vision.
- Anything on the USB capture side. Capture stays 1080p60 SDR.

**The override can stop USB capture.** On the test setup the capture side gave no picture
at 3440x1440 @ 60 Hz, in HDR 10-bit and in SDR 8-bit alike, while passthrough to the
monitor worked: the 21:9 resolution alone is enough to break capture. 2560x1440 HDR gave
no frames either. 3840x2160 HDR was captured, but grey and washed out, because the card
does not tone-map. 1920x1080 @ 60 Hz SDR 8-bit was captured cleanly. If you capture as
well as pass through, switch to a 16:9 SDR mode while recording, or use the split setup
below.

## If you also capture: the split setup

The override is for passthrough only. To keep a 21:9 or HDR monitor at its native mode
*and* capture it with the Ripsaw, give each its own GPU output:

1. Connect the monitor straight to the GPU. It runs at its native resolution, HDR and
   refresh rate, with nothing in between.
2. Connect the Ripsaw's HDMI IN to another GPU output and leave its HDMI OUT empty.
   Uninstall the override (`-Uninstall`), set that display to 1920x1080 @ 60 Hz, HDR off,
   and keep it as an *extended* display. Windows' Duplicate mode is not suitable: it
   switches HDR off on the monitor.
3. Copy the monitor onto the Ripsaw display with `Start-RipsawMirror.ps1`:

```powershell
powershell -ExecutionPolicy Bypass -File .\Start-RipsawMirror.ps1 -ListMonitors
powershell -ExecutionPolicy Bypass -File .\Start-RipsawMirror.ps1 -Source GSM772E
```

The script needs [OBS Studio](https://obsproject.com/) 30 or newer on the PC. It uses OBS
only as a copier: it creates a profile and scene collection named `RipsawMirror` with a
Display Capture of the source monitor, and starts OBS with a fullscreen projector on the
Ripsaw display. The capturing computer then receives a clean 1080p60 SDR picture of the
monitor; streaming and recording software can stay on that computer.

| Option | Effect |
|---|---|
| `-Fit Letterbox` (default) | Whole picture, black bars where the shapes differ |
| `-Fit Crop` | Fills the frame and cuts off the overhanging sides |
| `-Fit Stretch` | Fills the frame and distorts the picture |
| `-KeepHdrToneMapping` | OBS tone-maps HDR itself. By default the monitor is captured as SDR and Windows converts, which matched the plain SDR desktop's brightness on the test setup; OBS's own tone mapping came out dimmer |
| `-NoAudio` | Does not send the PC's sound to the Ripsaw's HDMI audio |
| `-ProjectorMonitor <n>` | OBS's number for the Ripsaw display, if the projector opens on the wrong screen |
| `-Stop` | Closes OBS |

Things to know:

- OBS must stay running, minimised on the taskbar. Hidden in the tray, the projector shows
  an empty frame.
- It does not start with Windows; run the script again after a reboot.
- It turns on OBS's "Save projectors on exit" setting and makes `RipsawMirror` OBS's
  current profile. Your other profiles and scenes are not changed.
- The mouse pointer is included in the copy. Protected video (DRM) shows as black.

## Requirements

- Windows 10 or 11, Windows PowerShell 5.1 (built in)
- Administrator rights (the script asks for them itself)
- The PC's HDMI output connected to the Ripsaw HD's HDMI **input**
- For monitor-specific features: the monitor was connected directly to this PC at least
  once, so Windows has its EDID on record

## Usage

List the monitors Windows has on record:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-RipsawHD-EDID.ps1 -ListMonitors
```

```
Id      Name         Native              HDR  HDMI
--      ----         ------              ---  ----
GSM772E LG HDR WQHD  3440x1440 @ 60 Hz  True  True
```

`HDMI = False` means the EDID was recorded from another input (for example DisplayPort).
It can still supply the native resolution, but not the HDMI deep colour flags.

Preview what would be written, without changing anything:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-RipsawHD-EDID.ps1 -Monitor GSM772E -DryRun
```

Install, and restart the display adapter so it applies at once (all screens blank for a
few seconds; anything using the GPU is interrupted):

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-RipsawHD-EDID.ps1 -Monitor GSM772E -RestartGpu
```

Without `-RestartGpu` the change applies after a reboot.

Then open **Settings > System > Display**, select the Ripsaw HD, choose the recommended
resolution and turn on **Use HDR**.

Also install a colour profile generated from the monitor's EDID:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-RipsawHD-EDID.ps1 -Monitor GSM772E -ColorProfile -RestartGpu
```

Pick features yourself:

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-RipsawHD-EDID.ps1 -Monitor GSM772E -Features Native,Hdr,DeepColor,ExtraModes,Audio -RestartGpu
```

## Undo

```powershell
powershell -ExecutionPolicy Bypass -File .\Install-RipsawHD-EDID.ps1 -Uninstall -RestartGpu
```

This removes the override and any colour profile the script installed; Windows reads the
Ripsaw's own EDID again.

If the screen behind the Ripsaw stays black after installing, use another screen (or
Remote Desktop) to run the uninstall. Nothing is written to the Ripsaw itself.

## What it changes on the PC

- `HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY\RZR0000\<instance>\Device Parameters\EDID_OVERRIDE`
  (values `0` and `1`, the two EDID blocks). Removed by `-Uninstall`.
- `HKLM\SOFTWARE\ripsaw-hd-edid`: a copy of the Ripsaw's hardware EDID, saved before the
  first override, so later runs build from the real EDID.
- With `-ColorProfile`: a file `RipsawHD-<monitor ID>-EDID.icm` in
  `C:\Windows\System32\spool\drivers\color`, and the current user's default profile for
  the Ripsaw display. Removed by `-Uninstall`.

The override belongs to the GPU output the Ripsaw is plugged into. After moving it to
another output, run the script again. After putting a different monitor behind the
Ripsaw, run it again with that monitor.

## Test status

Tested on one setup only:

- Razer Ripsaw HD (EDID dated 2018 week 40), HDMI passthrough
- LG "HDR WQHD" 3440x1440 ultrawide behind it
- NVIDIA GeForce RTX 4070 Ti SUPER, Windows 11 Pro

| Item | Result |
|---|---|
| 3440x1440 @ 60 Hz as native mode | Works; picture checked on the monitor |
| HDR10 through the passthrough | Works; picture checked on the monitor |
| RGB 10-bit at 3440x1440 @ 60 Hz with HDR | Active per Windows and the NVIDIA driver; picture checked |
| YCbCr 4:2:2 10-bit at 3840x2160 @ 60 Hz with HDR | Active per Windows and the NVIDIA driver |
| Monitor's colour primaries, white point and gamma | In the EDID Windows reads back; colour accuracy not measured |
| Extra modes (2560x1440 @ 60, 2560x1080 @ 60, 3440x1440 @ 50 / 30), each with RGB 10-bit and HDR | Work; picture checked on the monitor |
| `-ColorProfile`: generate, install, set as default, uninstall | Works; profile passes Windows' validity check. Colour accuracy not measured, and not viewed with HDR off |
| HLG, `Range`, 16-bit colour | Not tested (the test monitor does not have them) |
| `Audio` | After restarting the HDMI audio device, Windows accepts exactly the monitor's formats (adds 24-bit at 44.1 / 48 kHz and 32 kHz; still refuses 96 kHz and multichannel). A 24-bit 48 kHz test tone passed through and was heard on the monitor. Capture side not tested |
| USB capture at 3440x1440 @ 60, HDR 10-bit or SDR 8-bit (override active) | **No picture** in OBS on a Mac |
| USB capture at 2560x1440 @ 60 HDR 10-bit (override active) | **No frames** |
| USB capture at 3840x2160 @ 60 HDR 8-bit (override active) | Picture, but grey and washed out (HDR is not tone-mapped) |
| USB capture at 1920x1080 @ 60 SDR 8-bit (override active) | Works; clean picture, correct colour |
| USB capture at 3840x2160 and 2560x1440 in SDR; captured audio | Not tested |
| Split setup with `Start-RipsawMirror.ps1` (OBS 33): 3440x1440 HDR monitor on its own output, Ripsaw at 1920x1080 SDR | Works; whole desktop captured letterboxed, legible, brightness matching the plain SDR desktop (judged from stills in OBS on a Mac) |
| Split setup: `-Fit Crop` / `Stretch`, sound through the Ripsaw, smoothness of motion | Not tested |
| AMD and Intel graphics | Not tested |

Reports from other setups are welcome.

## Disclaimer

Use at your own risk. The override only changes what Windows believes the display can
do; a mode the Ripsaw or the monitor cannot handle gives a black screen until you pick
another mode or uninstall.

## Licence

MIT, see [LICENSE](LICENSE).
