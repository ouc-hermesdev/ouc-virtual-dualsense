# vDS Windows Guide

[Back to README.md](README.md)

The previous vDS Windows kernel drivers have been removed. `vdsd` now reads the
physical Bluetooth HID device directly, hides it from other applications with
HidHide, and exports the virtual controller through a local USB/IP server.
usbip-win2 imports that export as a Windows USB device.

For example, haptic feedback follows this flow:

```text
Application
  -(WASAPI render stream)-> Audio Engine [audiodg.exe / audioeng.dll]
  -(USB audio PCM)-> USB Audio class system driver [Usbaudio.sys]
  -(USB isochronous OUT URBs)-> Windows USB stack [usbip-win2]
  -(local TCP stack)-> vdsd
  -(Bluetooth HID output reports)-> HIDClass + HidBth transport minidriver [hidclass.sys + Hidbth.sys]
  -(Bluetooth HID Control/Interrupt)-> DualSense (Edge) controller
```

## Dependencies

### Runtime Dependencies

- Microsoft Visual C++ Redistributable
- Opus runtime DLL
- [usbip-win2](https://github.com/vadimgrn/usbip-win2)
- [HidHide](https://github.com/nefarius/HidHide)

### Build Dependencies

- `git` for version information
- CMake 3.12 or newer
- Visual Studio or Visual Studio Build Tools with the C++ toolchain
- Visual Studio vcpkg component
- Windows SDK

Install the required development tools with WinGet and run the dependency
bootstrapper from an elevated PowerShell session in the repository root:

> [!WARNING]
>
> Installing USB/IP restarts USB 3 hubs and may temporarily disconnect USB
> devices.

```powershell
winget install --exact --id Git.Git
winget install --exact --id Kitware.CMake
winget install --exact --id Microsoft.VisualStudio.2022.Community `
  --override "--passive --wait --add Microsoft.VisualStudio.Workload.NativeDesktop --add Microsoft.VisualStudio.Component.Vcpkg --includeRecommended"

$DependencyDir = Join-Path $env:TEMP "vds-dependencies"
$LogPath = Join-Path $DependencyDir "install.log"
$Script = ".\packaging\windows\install_dependencies.ps1"

powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script `
  -Mode Download -DownloadDir $DependencyDir -LogPath $LogPath
if ($LASTEXITCODE -ne 0) {
  throw "Dependency download failed with exit code $LASTEXITCODE"
}

powershell.exe -NoProfile -ExecutionPolicy Bypass -File $Script `
  -Mode Install -DownloadDir $DependencyDir -LogPath $LogPath
if ($LASTEXITCODE -notin @(0, 3010)) {
  throw "Dependency installation failed with exit code $LASTEXITCODE"
}
if ($LASTEXITCODE -eq 3010) {
  Write-Warning "Restart Windows to complete dependency installation."
}
```

If Visual Studio or Visual Studio Build Tools is already installed, add the
desktop C++ workload and the vcpkg component through Visual Studio Installer.

The repository's `vcpkg.json` manifest restores Opus when CMake configures the
project with the vcpkg toolchain file.

## Userspace Build and Install

Build `vdsd` and `vdsctl` from a Developer PowerShell session:

```powershell
$VsWhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$VsInstallPath = & $VsWhere `
  -latest `
  -products "*" `
  -requires Microsoft.VisualStudio.Component.Vcpkg `
  -property installationPath
if (!$VsInstallPath) {
  throw "Visual Studio with the vcpkg component was not found"
}

$VcpkgToolchain = Join-Path $VsInstallPath "VC\vcpkg\scripts\buildsystems\vcpkg.cmake"
if (!(Test-Path -LiteralPath $VcpkgToolchain -PathType Leaf)) {
  throw "vcpkg CMake toolchain was not found: $VcpkgToolchain"
}

cmake -S . -B build\windows `
  -DINSTALL_SERVICE=YES `
  "-DCMAKE_TOOLCHAIN_FILE=$VcpkgToolchain"
cmake --build build\windows --config Release --parallel
```

Install the userspace tools and register `vdsd` as an automatic Windows service
from an elevated Developer PowerShell session:

```powershell
cmake --install build\windows --config Release
```

The installed files are:

```text
C:\Program Files\vDS\vdsd.exe
C:\Program Files\vDS\vdsctl.exe
C:\Program Files\vDS\opus.dll
```

The service is registered but not started immediately. Start it without
rebooting:

```powershell
sc.exe start vdsd
```

Add the install directory to `PATH` if you want to invoke the tools without
their full path:

```powershell
.\install_env.ps1 "C:\Program Files\vDS"
```

Remove the service and installed userspace files from an elevated Developer
PowerShell session:

```powershell
cmake --build build\windows --target uninstall
```

## Windows 11 validation installer

Use a fresh Windows 11 x64 test system with Secure Boot, Memory Integrity and
Defender enabled. Download the `windows-x64-validation` artifact from the
`windows11-validation` branch's successful GitHub Actions run. Extract the
archive and compare the EXE's SHA-256 with the included `SHA256SUMS.txt`. Run the
EXE and follow Setup. It prompts for elevation and needs Internet access to
download missing pinned USB/IP and HidHide installers. USB/IP setup can
temporarily restart USB 3 hubs. Restart Windows if Setup requests it.

Pair one standard DualSense in **Settings → Bluetooth & devices**. Hold
**Create + PS** to enter pairing mode and select **DualSense Wireless
Controller** when Windows lists it. Plug wired headphones into the controller.
If Windows keeps another output selected, select the controller under
**Settings → System → Sound**. Use Windows' sound test before launching a game.

Setup and bridge logs are in `%ProgramData%\vDS`. Advanced users can use
`vdsctl list` to inspect active bridges and `vdsctl list-targets` to inspect
Bluetooth targets. Existing manual registrations take priority over automatic
selection. The service log reports when multiple eligible controllers prevent
automatic selection.

Remove vDS under **Settings → Apps → Installed apps**. The upstream installer
treats USB/IP and HidHide as shared dependencies. Remove them separately on the
test system if they were installed for this test and no other app uses them.

### Hardware validation checklist

1. Confirm Secure Boot, Memory Integrity and Defender remain enabled. Check for
   Code Integrity and driver installation errors. Compare the trusted root
   certificate store before and after installation.
2. Pair one controller without USB and check that Windows enumerates one
   virtual DualSense and its playback and capture endpoints. Verify a second
   controller does not cause an ambiguous automatic attachment.
3. Use the Windows sound test with headphones plugged in. Unplug them and test
   the controller speaker. Test internal and headset microphone capture and
   the mute button and LED. Check a game with native adaptive trigger and
   HD haptics support.
4. Turn the controller off and on, sleep and resume the PC, then repeat after
   reboot. Verify virtual device cleanup, reconnection, audio endpoint selection
   and default-device behavior. Confirm button input and audio together.
5. In Steam and Call of Duty, check for duplicate input or dropped frames with
   the game and its normal anti-cheat running. Record title version, controller
   firmware, Bluetooth driver version and Steam Input settings.
6. Record CPU, working set and GPU usage at idle and during continuous gameplay
   audio. For latency, record a common test signal at the PC and headphone
   output and compare timestamps. Capture underrun and dropped-chunk counters
   from the bridge's audio summaries. The current PCM window is 512 frames at
   48 kHz, about 10.7 ms per chunk. The 24-chunk priming target represents
   about 256 ms of PCM at that rate. These are code-derived buffer sizes with
   no measured end-to-end latency.
7. Uninstall, reboot and check service removal, driver and filter state, retained
   logs and restoration of ordinary Bluetooth HID input. On a disposable test
   system, also check recovery from cancelling or interrupting setup.

Automatic Windows default-device routing and restoration and a runtime GUI are
pending. Wireless headphone audio, capture, speaker routing, haptics and game
compatibility require the hardware tests above.
