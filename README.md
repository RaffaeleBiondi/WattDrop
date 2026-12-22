<div align="center">

<img src="docs/icon.png" width="128" alt="WattDrop icon">

# WattDrop

**Where every watt of your MacBook goes, live in the menu bar.**

[![CI](https://github.com/RaffaeleBiondi/WattDrop/actions/workflows/ci.yml/badge.svg)](https://github.com/RaffaeleBiondi/WattDrop/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138)
[![MIT](https://img.shields.io/badge/license-MIT-22C55E)](LICENSE)

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/panel-light.png">
  <img src="docs/panel-dark.png" width="340" alt="The WattDrop panel: power from the adapter splits between the Mac, the battery and an iPhone">
</picture>

</div>

WattDrop draws the power flowing through your Mac: in from the adapter, in or out
of the battery, into the Mac itself and out to whatever is on its USB-C ports. The
thicker the ribbon, the more watts, and the figures always add up.

It is read-only, needs no administrator rights, makes no network connections and
uses less than 0.1% of one core while its panel is closed.

## What it shows

- **Live power flow**, updated about once a second.
- **Each device on a USB-C port**, with its name, icon and measured draw. If macOS
  is still holding back its data, at least who made it.
- **The adapter**: what it delivers now, next to what it is rated for.
- **Time**: how long to 80% and to full, and how long you would last unplugged.

![Charging, on battery, both at once, and full](docs/states.png)

| Colour | Meaning |
| --- | --- |
| 🟣 Violet | power from the adapter |
| 🔵 Blue | the Mac |
| 🟢 Green | charging the battery |
| 🔴 Red | drawn from the battery |
| 🟠 Orange | external devices |

### Sections

They start closed. Each opens from its own bar, stays the way you left it, and does no
work at all while closed.

- **Draw by app**: which apps are spending the power.
- **Power History**: ten minutes, an hour or a day, and the last stretch on battery.
- **Hardware Power Breakdown**: GPU, the CPU used by your processes, fan speed, and
  an honest remainder. What a Mac does not report is named, never shown as zero.
- **Battery Health**: capacity, cycles and temperature.
- **Keeping the Mac Awake**: which programs prevent sleep.

![Power History, Hardware Power Breakdown, Battery Health and Keeping the Mac Awake](docs/sections.png)

<sub>Screenshots use sample data.</sub>

## Install

You need macOS 14 or later and the Xcode command line tools
(`xcode-select --install`).

```bash
git clone https://github.com/RaffaeleBiondi/WattDrop.git
cd WattDrop
./build.sh install
```

This builds the app, copies it to `~/Applications/WattDrop.app` and starts it. It
lives in the menu bar only, with no Dock icon.

To remove it, quit it and delete the app and
`~/Library/Application Support/WattDrop`.

## Use

- **Click** the drop to open the panel, or press **⌥⌘P** from anywhere. The bolt in it
  means the cable is in.
- **Right-click** it for the options: percentage or watts next to the icon, a
  battery icon with the charge level, a light or dark **Theme**, **Charge Alerts**
  and **Launch at Login**.

![The menu bar item: plugged in, on battery, with percentage, with watts](docs/menubar.png)

**Charge Alerts** are off by default. They put two markers on the battery bar that
you can drag, and notify you when the charge crosses one. They never change how
the Mac charges.

### If it does not appear in the menu bar

Almost always because the menu bar is full, not because the app failed. macOS
lays status items out from the right edge leftward; when that row is full the
next item is pushed past the notch into the app-menu area, where the frontmost
app's menus cover it. It is running and clickable, just nowhere you can see.

Measured on a 14" MacBook Pro whose bar was already full: the item landed at
x 665–704, entirely inside the notch (663–848). Shrinking it to icon-only
(39pt instead of 83pt) did not help, because the next free slot *is* the notch.

- **Press ⌥⌘P.** The panel opens anchored to the top right of the screen
  whether or not the item can be seen.
- **Free about 40pt.** Quit one menu-bar app, or set a couple of Control Center
  modules (Bluetooth, Sound, Screen Mirroring, Stage Manager, Now Playing) to
  "Don't Show in Menu Bar" in System Settings › Control Center. WattDrop
  appears immediately.
- **⌘-drag** menu-bar items to reorder them once it is visible.
- A menu-bar manager such as Ice, Bartender or Hidden Bar solves it permanently.

`--diagnose` prints where the item actually landed, the notch bounds and whether
the hotkey registered.

## Good to know

- **Apple silicon** gives live readings. Intel Macs fall back to figures that
  refresh about once a minute.
- **Tested on** an M5 MacBook Pro with macOS 27 and an iPhone. Hubs, drives,
  displays and chargers on a USB-C port are handled but not yet tried on hardware.
- **Power is measured per port**, so a hub is one branch, whatever is behind it.
- **Your data stays on your Mac.** The history is a single file, readable only by
  you, and nothing in it is older than 24 hours.

[How it works](docs/how-it-works.md) explains where each number comes from, what it
can and cannot tell you, what the app costs to run, and how the code is laid out.

```bash
swift test                          # 306 tests, no hardware needed
.build/release/WattDrop --probe     # the current reading, as text
.build/release/WattDrop --ports     # what every port reads
```

## Credits

WattDrop is based on [PowerFlow](https://github.com/dylansantwani/powerflow) by
Dylan, who wrote the original app: the Sankey diagram, the SMC reader, the per-app
energy accounting and the runtime estimate. WattDrop adds the devices, the history,
the hardware, battery and sleep sections, light mode, a new look and lower energy
use.

## License

[MIT](LICENSE). Copyright © 2026 Dylan (PowerFlow) and © 2026 Raffaele Biondi.
