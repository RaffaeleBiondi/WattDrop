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
Mac. An optional [helper](#2-the-helper-optional), installed with an administrator
password, can also **control the fan** and **limit the charge**. WattDrop makes no
network connections, and without the helper it uses less than 0.1% of one core while its
panel and window are closed.

**Contents:** [What it shows](#what-it-shows) · [The window](#the-window) ·
[Fan](#fan) · [Charge limit](#charge-limit) · [Stay awake](#stay-awake) · [Temperatures](#temperatures) ·
[Your panel](#your-panel) · [Install](#install) · [Use](#use) · [Remove](#remove)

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

## The window

Click the drop in the menu bar, then **Open WattDrop** at the bottom of the panel.
Everything the app can show is here, and all its settings.

<picture>
  <source media="(prefers-color-scheme: light)" srcset="docs/window-light.png">
  <img src="docs/window-dark.png" width="760" alt="The Overview page: the power flow, the hottest sensor, the fan, the charge limit and the top app">
</picture>

| Page | What is in it | Needs the helper |
| --- | --- | --- |
| **Overview** | the power flow, the hottest sensor, the fan, the limit and the top app | no |
| **Battery** | the charge limit, and the battery's health | to set a limit |
| **Fan** | its speed, and Auto, Fixed or Curve | to control it |
| **Temperatures** | every sensor, grouped, with a search field | no |
| **Power** | draw by app, the hardware breakdown and the thermal state | for the whole CPU, the Neural Engine and system processes |
| **History** | ten minutes, an hour or a day, and the last stretch on battery | no |
| **Stay Awake** | keep the Mac from sleeping, for a time or on conditions, and what else does | for the lid |
| **Menu Bar** | what the menu-bar item shows, and the sections of the panel | no |
| **General** | theme, launch at login and the helper | no |

### Fan

<img src="docs/window-fan.png" width="760" alt="The Fan page with a curve of speed against temperature">

- **Auto** leaves it to macOS.
- **Fixed** holds the speed you choose, up to the maximum.
- **Curve** follows the hottest CPU or GPU sensor. Click the line to add a point and drag
  it where you want. Below the first point macOS decides, and the fan can stop.

Whatever you choose, a safety floor rises from the slowest speed at 82 °C to full speed
at 95 °C. The fan goes back to macOS when WattDrop quits, and within seconds if it hangs
or crashes. WattDrop takes your setting up again the next time it opens.

### Charge limit

<img src="docs/window-battery.png" width="760" alt="The Battery page with a limit of 80% and a range from 70%">

A battery ages faster when it is kept full and hot. The limit is macOS's own, so it stays
in force while the Mac sleeps and when WattDrop is closed.

- **Limit charging**: anywhere from 20% to 100%. Turned off, macOS gets back the limit it
  had before, the one in System Settings under Battery.
- **Keep the charge inside a range**, 70–80% to begin with: small dips are not topped up,
  and charging starts again only below the lower end.
- **Pause when the battery is hot**, above a temperature you choose. Off by default.
- **Charge to 100% Once**: before a long day. It stays full until you unplug, and then the
  limit comes back.
- **Recalibration**: now and then macOS charges to 100% whatever the limit. WattDrop tells
  you when it sees that happen.

A limit below the present charge makes macOS run the Mac off the battery until it gets
there, even with the cable in. WattDrop asks before it sets one. The same happens after
**Charge to 100% Once**, if you plug the cable back in while the charge is above the limit.

### Stay awake

Keeps the Mac from falling asleep by itself, on any Mac. Only the lid needs the helper.

- **For a time**: turn the ring, press a preset, or set hours and minutes, or a time of day,
  on the page. A full turn means until you stop it. The water shows how much is left.
- **By itself**: while plugged in, while an external display is connected, or while an app
  you choose is open. **Stop** holds until the condition ends and comes true again.
- **Display on**: or let it go dark while the Mac works on.
- **Lid closed**: the Mac works on when you close it, and its display goes dark. This needs
  the [helper](#2-the-helper-optional). When the time is up, the battery is low or the Mac gets
  very hot, it goes to sleep. Leave it where air gets to it, not in a bag.
- **Stop at 20%**: on battery, the Mac may sleep again at the charge you choose.

A dot beside the menu-bar icon means that the Mac is being kept awake, and a right click
starts and stops it too. Quitting WattDrop ends it. Without **Lid closed**, closing the lid
puts the Mac to sleep as always. With it, **Sleep** in the Apple menu does nothing until you
stop.

### Temperatures

<img src="docs/window-temperatures.png" width="760" alt="The Temperatures page with the sensors in groups">

Open a group to see each sensor. Apple does not say what its sensors measure: those that
nobody has identified show only their key, such as `TfC0`.

### Your panel

Below "left if you unplug" the panel has **Stay Awake**, until you choose more or take it out. In the **Menu Bar** page,
turn sections on and drag them into order.

<img src="docs/window-menubar.png" width="760" alt="The Menu Bar page: sections with switches, and a preview of the panel">

- **Stay Awake**: the ring, the presets and the switches.
- **Draw by app**: which apps are spending the power.
- **Power History**: the chart, and the last stretch on battery.
- **Hardware Power Breakdown**: CPU, GPU, the display where its sensor is known, and an
  honest remainder. What a Mac does not report is named, never shown as zero.
- **Temperatures**, **Fan**, **Battery Health**. The battery as a hundred cells: charged, empty or worn
  out. The window adds its cycles over the years and a month of charges. macOS keeps no history of
  cycles, so WattDrop records it from its first start, and marks what came before as an estimate.
- **Keeping the Mac Awake**: which programs prevent sleep.

All but Stay Awake start closed. Each opens from its own bar, stays the way you left it, and does no
work at all while closed.

![Draw by app, Power History, Hardware Power Breakdown with the helper installed, and the smaller sections](docs/sections.png)

<sub>All pictures are drawn by the app from sample data.</sub>

## Install

### 1. The app

You need macOS 14 or later and Apple's command line tools, version 16 or later. Open
**Terminal** (Applications › Utilities) and paste this line:

```bash
xcode-select --install
```

If a window opens, click **Install** and **wait until it has finished**. If it says that
they are already installed, go on. Then paste these lines:

```bash
git clone https://github.com/RaffaeleBiondi/WattDrop.git
cd WattDrop
./build.sh install
```

This builds the app on your Mac, copies it to `~/Applications/WattDrop.app` and starts it.
Look for the **drop in the menu bar**, at the top right. No password is needed.
[Not there?](#if-it-does-not-appear-in-the-menu-bar)

To have it start with the Mac, turn on **Launch at login** in the General page.

### 2. The helper (optional)

A small program that runs as administrator, for the few things macOS lets no app do:
control the fan, limit the charge, keep working with the lid closed, and measure the whole
CPU and the system's processes.
Without it everything else still works, and WattDrop only reads.

1. Click the **drop in the menu bar**, then **Open WattDrop**.
2. Choose **General** in the sidebar.
3. Under **Helper**, click **Install…** The **Fan**, **Battery** and **Power** pages offer
   it too, where they need it.

   <img src="docs/install-helper.png" width="640" alt="The General page, with the Install button next to Not installed">

4. macOS asks for **your Mac's password**, the one you log in with. The window says
   *"WattDrop wants to install its helper, a small program that runs as administrator in
   the background"*. Type it and confirm. If the text says something else, cancel.

5. The page now says **Installed and running**. Set the fan in **Fan** and the limit in
   **Battery**.

It asks **once**. The helper starts with the Mac from then on, without a password, and
the charge limit survives a restart. A fan setting needs WattDrop to be open: turn on
**Launch at login** to have it back after a restart too.

**Why macOS mentions a script.** Apple's own installer window for helpers is reserved for
apps signed with a paid developer certificate, which WattDrop does not have. So a short
script copies the helper to `/Library/PrivilegedHelperTools`, where other fan and battery
apps keep theirs, and tells macOS to start it. It runs that one time.

**What to know before you do.** Your account has to be an administrator's. The helper takes
orders only from an administrator at the screen, but it cannot tell WattDrop from another
program that person runs. [How it works](docs/how-it-works.md#the-helper) says what that means.

> **What has been tried**, on one MacBook Pro M5 with macOS 27.3: installing, updating and
> removing the helper; the fan at full speed and on a curve, and going back to macOS on
> Auto, when WattDrop quits, when it is killed and when the Mac is sent to sleep; a lower
> charge limit, going back to macOS's own, and charging to 100% once. **Not yet, outside of
> automated tests:** taking the fan again after a full sleep, a restart of the Mac, and the
> pause when the battery is hot.
>
> On a MacBook Pro M1 Pro (two fans) with macOS 27.0: installing the helper, holding both
> fans at a fixed speed, and both going back to macOS on Auto, when WattDrop quits and when
> its hold runs out.

### Update

```bash
cd WattDrop && git pull && ./build.sh install
```

This updates both. The app closes and opens again, and if the helper has changed too, it
asks for **your Mac's password** right away and replaces that as well. If you cancel, it
does not ask again by itself: click **Update…** in the General page when you are ready.
Until then the fan is macOS's, and the charge limit stays as it was.

If the page says **Installed, but not answering**, WattDrop keeps trying. When that does not
help, click **Install Again…**

### Remove

1. If you installed the helper, click **Remove…** in the General page first. It gives the
   fan back and restores the charge limit you had before. Deleting the app alone leaves
   the helper running.
2. Quit WattDrop, then delete `~/Applications/WattDrop.app` and
   `~/Library/Application Support/WattDrop`.

## Use

- **Click** the drop to open the panel, or press **⌥⌘P** from anywhere. The bolt in it
  means the cable is in.
- **Right-click** it for **Open WattDrop** and **Quit WattDrop**.
- **In the window** (**Open WattDrop**), the Menu Bar page puts a percentage or watts next to the icon, or a
  battery with the charge level in its place. The General page has a light or dark
  **Theme** and **Launch at login**.

![The menu bar item: plugged in, on battery, with percentage, with watts](docs/menubar.png)

With the helper installed, the panel controls two things as well:

- **The bar on the battery** is the charge limit. Drag it to change where charging stops.
  The dashed line, if you keep the charge inside a range, is where charging starts again,
  and you can drag that too.
- **Auto** and **Max** in the **Fan** section, if you have put it in the panel.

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
- **Tested on** one MacBook Pro M5 (Mac17,2) with macOS 27.3, and an iPhone. The fans
  also on a MacBook Pro M1 Pro (MacBookPro18,1) with macOS 27.0. Other Macs are
  untested. Hubs, drives, displays and chargers on a USB-C port are handled but not yet
  tried on hardware.
- **Power is measured per port**, so a hub is one branch, whatever is behind it.
- **Your data stays on your Mac.** The history is a single file, readable only by
  you, and nothing in it is older than 24 hours.

[How it works](docs/how-it-works.md) explains where each number comes from, what it
can and cannot tell you, what the app costs to run, and how the code is laid out.

```bash
swift test                          # 672 tests, no hardware needed
.build/release/WattDrop --probe     # the current reading, as text
.build/release/WattDrop --ports     # what every port reads
```

## Credits

WattDrop is based on [PowerFlow](https://github.com/dylansantwani/powerflow) by
Dylan, who wrote the original app: the Sankey diagram, the SMC reader, the per-app
energy accounting and the runtime estimate. WattDrop adds the devices, the history,
the hardware, battery and sleep sections, light mode, a new look and lower energy
use.

The names of the temperature sensors come from four projects:
[Stats](https://github.com/exelban/stats) by exelban (MIT),
[aurora-silicon/linux](https://github.com/aurora-silicon/linux) (the files used are GPL
2.0 or later, or MIT),
[mac-temp-sensor-analysis](https://github.com/MiikaLaurila/mac-temp-sensor-analysis) by
MiikaLaurila (MIT) and [pastecheck](https://github.com/Justaboringname/pastecheck) by
Justaboringname (MIT).

## License

[MIT](LICENSE). Copyright © 2026 Dylan (PowerFlow) and © 2026 Raffaele Biondi.
