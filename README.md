<div align="center">

<img src="docs/icon.png" width="112" alt="SysPulse icon">

# SysPulse

**A tiny, native system monitor for the macOS menu bar.**
CPU, GPU, memory, disk, network, sensors and batteries: one icon per module, one click for the details.

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-native-black)
![Objective-C](https://img.shields.io/badge/Objective--C-no%20dependencies-blue)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

<img src="docs/hero.png" width="880" alt="SysPulse in the menu bar with the CPU panel open">

</div>

## Why SysPulse

- **Lightweight.** About 0.5% CPU and ~60 MB of RAM at a 1-second refresh. One small binary, no frameworks to install.
- **Private by design.** No network access, no telemetry, no privileged helper. Every reading is read-only, straight from mach, sysctl, IOKit
  (SMC, IORegistry, HID) and SystemConfiguration; the only action is quitting an app you confirm from the memory panel, a normal quit like ⌘Q.
- **No permissions to grant.** No Accessibility, no Screen Recording, no Full Disk Access.
- **Quiet menu bar.** Each module can be always visible, hidden, or shown only when it crosses a threshold
  (for example: CPU above 75%, a disk above 90% full, a mouse battery below 20%).

## Modules

| Module | In the menu bar | In the panel |
|---|---|---|
| **CPU** | usage % + mini history bars | per-core load (efficiency and performance cores), user/system/idle, load average, temperature, uptime, top processes |
| **GPU** | usage % + mini history bars | utilization, renderer, tiler, temperature |
| **Memory** | usage % coloured by the verdict | slowdown verdict, used %, app/wired/compressed/file cache, free, swap, disk waits over the last 90 readings (90 seconds at the default 1-second update), heaviest apps grouped per app with quit (asks first) |
| **Disk** | % used of every volume, side by side | live read/write, SSD temperature, all volumes with free space |
| **Network** | ↑ / ↓ speed | download/upload, traffic since launch, interface, VPN/tunnel detection |
| **Sensors** | CPU temperature | CPU average and peak, GPU, SSD, fans (rpm, min–max), total system power |
| **Batteries** | lowest charge | every Bluetooth device the Batteries widget knows (keyboards, mice, headphones, third-party too) plus the internal battery or UPS; hidden when there are none |

<img src="docs/panels.png" width="880" alt="GPU, disk and sensors panels">

**Memory panel.** Slowdown verdict, the used share split into app, wired, compressed and file cache, free memory, swap, disk waits over the last 90 readings (90 seconds at the default 1-second update), and the heaviest apps grouped per app. Quitting one asks first.

<img src="docs/memory.png" width="360" alt="Memory panel">

## Requirements

- macOS 13 Ventura or later.
- Apple Silicon recommended: on Intel Macs everything works except some sensors, which depend on the SMC keys your model exposes.
- To build: the **Command Line Tools** only (`xcode-select --install`). Xcode is not needed.

## Install

SysPulse is distributed as source and builds in a few seconds:

```sh
git clone https://github.com/oz20matto/SysPulse.git
cd SysPulse
./build.sh --install   # first time: builds, copies to /Applications and launches
```

After that, `./build.sh` rebuilds and updates `/Applications/SysPulse.app` in place, restarting it if it was running.
The first launch from `/Applications` turns on **Launch at login** (you can switch it off from the menu).

### Signing and Gatekeeper

SysPulse is not notarized. By default `build.sh` signs the app ad-hoc; to use a self-signed certificate from
your keychain instead, put its name in `SYSPULSE_SIGN_IDENTITY` (for example
`SYSPULSE_SIGN_IDENTITY="My Self-Signed" ./build.sh`). Either is fine: the app asks for no
permissions, so there are no privacy grants to lose when the signature changes.

An app you build yourself is not quarantined, so Gatekeeper lets it run. If you copy the built app to another Mac,
macOS will block the first launch: right-click the app and choose **Open**, or clear the quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/SysPulse.app
```

## Usage

- **Click** a module icon to open its panel: history graph, details, and a shortcut to Activity Monitor.
  The memory panel keeps settings and Activity Monitor in its header buttons, and **?** opens the glossary.
- **Right-click** an icon (or use the gear in the panel) for the settings:
  - **Show in menu bar**, per module: *Always*, *Only above X* or *Hidden*. Thresholds: CPU/GPU/memory 25–90%,
    disk 70–95% (the fullest volume counts), network 1–100 MB/s, temperature 60–90 °C, batteries *below* 50–10%.
    Once the value drops back, the icon stays 10 seconds so it does not flicker on the edge.
    If no icon is visible at all, a small SysPulse icon appears so the settings stay reachable.
  - **Update every** 1, 2 or 5 seconds. Temperatures are read every ~2 s; volumes, network interface and batteries every ~10 s.
  - **Launch at login**.
- **⌘-drag** the icons to reorder them; the position is remembered.

The interface is in English, with an Italian localization.

## How it measures

- On Apple Silicon the CPU temperature is the average of the SMC keys `Tp*`/`Te*` (performance and efficiency cores),
  the GPU is the average of `Tg*`, and the SSD is the "NAND" HID sensor.
- With a VPN or a TUN-mode proxy (`utun…` interface), the network module measures the physical interface (`en…`),
  which carries all the real traffic, and shows the tunnel in the panel.
- The slowdown verdict is the swap-in rate (bytes read back from swap, mean of the last 5 samples): under 1 MB/s you won't notice it, from 5 MB/s it is a bit slow, from 20 MB/s it is slowing down. Kernel pressure warning reads "Under pressure"; critical reads "Quit an app". Swap size alone is misleading: it stays allocated until a restart, and neither it nor the RAM % decides the verdict.
- Helpers, renderers and XPC services count toward the app responsible for them (`responsibility_get_pid_responsible_for_pid`, looked up at run time).
- Root processes cannot be read without privileges, so the process lists show your own processes, that is, your apps.

## Building from source

```
main.m           app bootstrap (menu-bar only)
SPAppDelegate.*  status items, timer, panel and settings menu
SPModule.*       what each module shows (icon, graph, details)
SPSampler.*      system readings (mach, IOKit, sysctl, SystemConfiguration)
SPSMC.*          read-only SMC sensors
SPViews.*        history graph and bars
SPMemoryView.*   memory panel
make-icon.*      draws the app icon in code
en.lproj/        English (development language)
it.lproj/        Italian localization
docs/            README images and the script that renders them
tools/           render-ram: renders the memory panel from sample data
```

The screenshots (`docs/hero.png`, `docs/panels.png`, `docs/memory.png`) are rendered by `docs/render-screenshots.sh` with the app's own drawing code and **sample data**,
not from a real Mac.

## License

[MIT](LICENSE) © Ozon LLP · [ozonllp.com](https://ozonllp.com)
