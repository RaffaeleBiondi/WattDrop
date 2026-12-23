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

On its own it only reads, needs no administrator rights and changes nothing on your
Mac. An optional [helper](#the-helper), installed with an administrator password, can
also control the fan and limit the charge. WattDrop makes no network connections, and
without the helper it uses less than 0.1% of one core while its panel and window are
closed.

## What it shows

- **Live power flow**, updated about once a second.
- **Each device on a USB-C port**, with its name, icon and measured draw. If macOS
  is still holding back its data, at least who made it.
- **The adapter**: what it delivers now, next to what it is rated for.
- **Time**: how long to 80% and to full, and how long you would last unplugged.
- **Temperatures**: every sensor the Mac reports, by name where the name is known.
- **The fan's speed**, and on a MacBook Pro M5 (Mac17,2) the display's power.

![Charging, on battery, both at once, and full](docs/states.png)

| Colour | Meaning |
| --- | --- |
| 🟣 Violet | power from the adapter |
| 🔵 Blue | the Mac |
| 🟢 Green | charging the battery |
| 🔴 Red | drawn from the battery |
| 🟠 Orange | external devices |

### The window

**Open WattDrop**, at the bottom of the panel or in the right-click menu, opens a
window with everything the app can show and all its settings:

- **Overview**: the diagram, the hottest sensor, the fan, the charge limit and the top app.
- **Battery**: the charge limit and battery health.
- **Fan**: its speed, and Auto, Fixed or Curve.
- **Temperatures**: all the sensors, grouped, with a search field.
- **Power**: draw by app, the hardware breakdown and the thermal state.
- **History**: the chart, with more room.
- **Menu Bar**: what the menu-bar item shows, and the sections of the panel.
- **General**: theme, launch at login, charge alerts and the helper.

### Sections of the panel

The panel ends at "left if you unplug" until you choose more. Turn sections on and put
them in order in the Menu Bar page. They start closed. Each opens from its own bar,
stays the way you left it, and does no work at all while closed.

- **Draw by app**: which apps are spending the power.
- **Power History**: ten minutes, an hour or a day, and the last stretch on battery.
- **Hardware Power Breakdown**: GPU, the CPU used by your processes, the display where
  its sensor is known, fan speed, and an honest remainder. What a Mac does not report is
  named, never shown as zero.
- **Temperatures**: the hottest sensor of each group.
- **Fan**: its speed and the hottest CPU or GPU sensor.
- **Battery Health**: capacity, cycles and temperature.
- **Keeping the Mac Awake**: which programs prevent sleep. Only in the panel.

![Power History, Hardware Power Breakdown, Battery Health and Keeping the Mac Awake](docs/sections.png)

<sub>Screenshots use sample data. They are from before the window: a new install shows
none of the section bars until you turn them on.</sub>

## The helper

A small program that runs as root, for the few things macOS lets no app do. It is
optional. Install it from the General page, which asks for an administrator password.
The account you use has to be an administrator's. Without it, everything above still
works and the app only reads. With it:

- **Fan**: Auto leaves it to macOS, Fixed holds a speed, Curve follows the hottest CPU
  or GPU sensor. In Fixed and Curve a safety floor rises from the slowest speed at 82 °C
  to full speed at 95 °C, whatever you chose. The fan goes back to Apple's control when
  WattDrop quits, and within seconds if it hangs or crashes.
- **Charge limit**: anywhere from 20% to 100%, held by macOS itself, so it stays in
  force while the Mac sleeps and when WattDrop is closed.
  - **Range**, 70–80% to begin with: small dips are not topped up, and charging starts
    again only below the lower end.
  - **Pause when hot**: stops charging above a battery temperature you choose. Off by
    default.
  - **Charge to 100% Once**: the limit comes back when the battery is full or unplugged.
  - **Recalibration**: now and then macOS charges to 100% whatever the limit. The Battery
    page says so when the helper sees it, and a notification does too if you have allowed
    WattDrop to send them.
- **Power**: the whole CPU and the Neural Engine, whether heat is slowing the Mac down,
  and system processes apart from the display and other hardware.

A limit below the present charge makes macOS run the Mac off the battery until it gets
there, even with the cable in. WattDrop asks before it sets one. The same happens after
**Charge to 100% Once**, if the cable stays in when the limit comes back.

> **Not yet tried on real hardware:** fan and charge control through the finished helper.
> Only the mechanisms behind them have been tried, by hand, on one MacBook Pro M5.

The helper takes orders only from an administrator at the screen, but it cannot tell
WattDrop from another program that person runs.
[How it works](docs/how-it-works.md#the-helper) says what that means.

## Install

You need macOS 14 or later and the Xcode command line tools
(`xcode-select --install`).

```bash
git clone https://github.com/RaffaeleBiondi/WattDrop.git
cd WattDrop
./build.sh install
```

This builds the app, copies it to `~/Applications/WattDrop.app` and starts it. It
lives in the menu bar, with a Dock icon only while its window is open.

To remove it, first remove the helper from the General page if you installed it: that
gives the fan back and restores the charge limit you had before. Deleting the app alone
leaves the helper running. Then quit WattDrop and delete the app and
`~/Library/Application Support/WattDrop`.

## Use

- **Click** the drop to open the panel, or press **⌥⌘P** from anywhere. The bolt in it
  means the cable is in.
- **Right-click** it for **Open WattDrop** and **Quit WattDrop**.
- **In the window**, the Menu Bar page puts a percentage or watts next to the icon, or a
  battery with the charge level in its place. The General page has a light or dark
  **Theme**, **Launch at login** and **Charge alerts**.

![The menu bar item: plugged in, on battery, with percentage, with watts](docs/menubar.png)

**Charge alerts** are off by default. They put two markers on the battery bar that
you can drag, and notify you when the charge crosses one. They never change how
the Mac charges. While a charge limit is on, the markers stand for the limit and its
range instead, dragging them changes it, and the alerts are silent.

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

`--diagnose` prints where the item actually landed and the notch bounds. `--selftest`
says whether the hotkey registered.

## Good to know

- **Apple silicon** gives live readings. Intel Macs fall back to figures that
  refresh about once a minute.
- **Tested on** one MacBook Pro M5 (Mac17,2) with macOS 27.3, and an iPhone. Other Macs
  are untested. Hubs, drives, displays and chargers on a USB-C port are handled but not
  yet tried on hardware.
- **Power is measured per port**, so a hub is one branch, whatever is behind it.
- **Your data stays on your Mac.** The history is a single file, readable only by
  you, and nothing in it is older than 24 hours.

[How it works](docs/how-it-works.md) explains where each number comes from, what it
can and cannot tell you, what the app costs to run, and how the code is laid out.

```bash
swift test                          # 543 tests, no hardware needed
.build/release/WattDrop --probe     # the current reading, as text
.build/release/WattDrop --ports     # what every port reads
```

## Credits

WattDrop is based on [PowerFlow](https://github.com/dylansantwani/powerflow) by
Dylan, who wrote the original app: the Sankey diagram, the SMC reader, the per-app
energy accounting and the runtime estimate. WattDrop adds the devices, the history,
the hardware, battery and sleep sections, light mode, a new look and lower energy
use.

The names of the temperature sensors come from three projects:
[Stats](https://github.com/exelban/stats) by exelban (MIT),
[aurora-silicon/linux](https://github.com/aurora-silicon/linux) (the files used are GPL
2.0 or later, or MIT) and
[mac-temp-sensor-analysis](https://github.com/MiikaLaurila/mac-temp-sensor-analysis) by
MiikaLaurila (MIT).

## License

[MIT](LICENSE). Copyright © 2026 Dylan (PowerFlow) and © 2026 Raffaele Biondi.
