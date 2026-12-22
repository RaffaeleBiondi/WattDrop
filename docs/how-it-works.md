# How it works

## Where the numbers come from

Each source is used for what it is actually good at:

| Source | Used for | Refresh |
| --- | --- | --- |
| **SMC** (`PDTR`, `B0AC`, `B0AV`) | adapter watts, battery current and voltage | ~1 s, read as below |
| **IOPowerSources** | charge %, cable state, charging, time remaining | on change |
| **`AppleSmartBattery`** | health, cycles, temperature, adapter identity, pack capacity | ~60 s |
| **SMC** (`D<n>JV`, `D<n>JI`) | watts out of each port | ~1 s |
| **IORegistry** (USB, ports) | what is plugged in | when a port changes |
| **`proc_pid_rusage`** | per-process energy, CPU row | 3 s, section open |
| **IOReport** | GPU, and the CPU where its counter works | 3 s, section open |
| **IOPMLib** | what prevents sleep | 5 s, section open |

The obvious approach — read `AppleSmartBattery`'s `PowerTelemetryData` — turns
out to republish only about **once a minute**, which is useless for a live
diagram. The SMC exposes the same quantities as sensors that update every
second, so that is what the app runs on. `AppleSmartBattery` is still read for
the slow-moving facts, where a minute of staleness costs nothing.

### How often it reads

Only as often as something on screen can show the result:

| State | Flows and ports | Process scan |
| --- | --- | --- |
| Panel open | 1 s | 3 s, if a section needs it |
| Closed, item shows watts | 3 s | baseline once a minute, if a section needs it |
| Closed, icon or percentage | 15 s | baseline once a minute, if a section needs it |
| Display asleep | paused | paused |

`MonitoringPlan` decides all of this in one place. "Draw by app" and the hardware
breakdown need the process scan and share it. The history has no timer: it stores
the readings above, so it has a gap wherever the display was asleep.

Cable and charge changes arrive as IOPowerSources notifications in every state,
so the icon and the marker alerts do not wait for the next read. What can be out
of date with the panel closed is the wattage in the item's tooltip, by up to
about 20 s. Every timer carries a tolerance, so macOS can fold its wakeups into
others.

### Runtime remaining

`remaining Wh / system load`, where the load is the machine's own consumption
and therefore excludes any power going into charging. That makes the answer
independent of whether a cable is currently attached.

Capacity in mAh needs a voltage to become watt-hours, and it must be the
**nominal** voltage, not the instantaneous one: a full pack reads about 13.2 V
but averages roughly 3.8 V per cell across a discharge, so using the full-charge
figure overstates runtime by about 15%. Cell count comes from the pack itself.
On this machine that yields 71.2 Wh design capacity, against Apple's published
70 Wh — the right answer.

The load is averaged over 60 s, weighted by time because readings do not arrive
at a steady rate. An estimate computed from an instantaneous
reading swings between one hour and five as the load spikes.

### Devices

The SMC numbers its ports its own way, so each sensor is matched to a physical
port by the controller's UUID. `systemLoad` includes what the ports deliver; the
Mac's card shows what is left after taking the devices out. A port that brings
power in is not a device. When the adapter and the battery both supply, no sensor
says whose watts reach which device, so the diagram fills from the top down.

macOS can keep a new accessory's data lines closed until it is allowed, while
already powering it. It then gives no name, but it still states a vendor and a
product number while negotiating power. The app shows the maker ("Apple device"),
and the full name if it has met the same numbers with the lines open before. Two
different things with the same numbers cancel each other out. Only the numbers,
the name and the kind are kept, in the app's own settings.

Checked on an M5 MacBook Pro with an iPhone. Hubs, drives, displays, a charger on
a USB-C port and M1/M2 Macs are handled but have not been tried on hardware.

### Hardware Power Breakdown

macOS 27 still lists the energy counters of the CPU, Neural Engine and memory, but
they stand still for minutes. The app notices and falls back to the CPU energy of
your own processes, labelled as such; system processes cannot be read without
administrator rights, which WattDrop does not ask for. The GPU counter works. The
fans report a speed but no wattage. Everything else is in **Unattributed**.

### Draw by app

Per-app power comes from `ri_energy_nj` in `rusage_info_v6` — the kernel's own
cumulative energy attribution per process, in nanojoules. Sampling it twice and
dividing by the interval gives watts. It needs no root for processes you own,
which is every app you actually run; root-owned daemons are skipped rather than
guessed at. Helper processes are folded into the app that spawned them by
walking the parent chain, so a browser's twenty renderers are one row.

**What the numbers mean.** `ri_energy_nj` accounts for CPU energy, not the whole
machine. Measured here under a controlled load — eight busy processes — the
system rose 20.8 W while attributed app energy rose 9.8 W, so it tracks real
power closely but captures roughly half of it: the rest is the SoC overhead,
memory and regulator losses that a higher clock induces but which are not billed
to any one task. At idle the apps account for 10–25% of system draw.

So the list does not pretend apps sum to the wall figure. Whatever is not
attributable to an app is shown as a **System & display** row, and it is usually
the largest number on screen.

**That row is not an idle figure**, which is the easiest thing to misread about
it. WindowServer is the clearest case: it runs as `_windowserver`, so
`proc_pid_rusage` is denied for it and its energy cannot be read at all — let
alone charged to the app whose drawing keeps it busy. Measured on this machine
it was using 52% of a core while the whole app list totalled 2.6 W against a
31 W system load. The row also carries the display, the GPU, every other
root-owned daemon, and the roughly half of app power that `ri_energy_nj` does
not bill. A machine reading 30 W here is working, not resting.

The bars compare apps only with each other, since letting the remainder set the
scale would flatten them all to nothing.

Apple does not publish true per-app watts — Activity Monitor shows a unitless
"Energy Impact" for exactly this reason. These are real measurements of a real
quantity, labelled for what they are.

**The system load is derived, never read as a third sensor.** `PDTR` and `PSTR`
are sampled on different schedules and disagree by several watts moment to
moment; a Sankey whose ribbons do not add up to the node they feed is simply
wrong. So the app reads the adapter and the battery, and computes:

```
systemLoad = adapterPower - batteryPower        (battery positive = charging)
```

which is the same identity Apple's own telemetry satisfies, and the same one
the sample state obeys: `87.77 - (-16.92) = 104.69`.

Everything is read-only. The app opens the SMC user client for reading and never
writes a key. It makes no network connections.

## Development

Every layout constant is in [`Spec.swift`](Sources/WattDrop/Spec.swift), in points
on the 340 pt panel, and the colours are in
[`Tone.swift`](Sources/WattDropKit/Tone.swift) with a test for text contrast.

```bash
swift test                                  # 306 tests, no hardware needed
./build.sh                                  # bundle without installing

.build/release/WattDrop --probe            # current reading, balance check, runtime
.build/release/WattDrop --smc              # raw sensor sampling, 10 ticks
.build/release/WattDrop --apps             # per-app watts vs system total
.build/release/WattDrop --diagnose         # status item placement, notch, hotkey
.build/release/WattDrop --stability        # 60 samples, flags impossible readings
.build/release/WattDrop --animtest dir/    # frame-by-frame animation measurement
.build/release/WattDrop --sensorrate      # how often the SMC actually changes
.build/release/WattDrop --render-menubar dir/   # the status item, each style
.build/release/WattDrop --selftest out.png # opens the real popover, captures its pixels
.build/release/WattDrop --render out.png --width 340 --scale 3.7235 --live
.build/release/WattDrop --render out.png --state charging-phone --appearance light --open apps,history,hardware,battery,awake
.build/release/WattDrop --ports            # what every port reads, 10 ticks
```

`--render` draws the panel offscreen. States: `charging`, `battery`, `full`,
`sample`, `charging-phone`, `charging-three`, `battery-two`, `assist-phone` and
`trickle`. Render at the app's real point size and scale the image up: rendering
at a large point size silently swaps SF Pro's optical variant.

### Motion

Three things made the panel look jerky, all fixed:

1. **The ribbons could not animate at all.** They were drawn as `Path(...)`,
   which is a static view — SwiftUI has no way to interpolate between two of
   them. So the ribbons snapped to each new reading while the node cards beside
   them glided, and the mismatch read as stutter. `RibbonShape` is a real
   `Shape` whose four edge positions are exposed as `animatableData`, so the
   geometry is tweened per frame.
2. **The curve fought the sampling rate.** An `easeInOut` of 0.45 s against 1 s
   sampling animated briefly and then sat still, and restarting an ease-*in*
   from an already-moving state breaks velocity at every sample. Motion is now
   a critically damped spring: it starts fast, decelerates into rest, and blends
   its velocity when a new reading interrupts it.
3. **Rows swapped.** Per-app watts are smoothed before sorting, which stops rows
   trading places every few seconds.

`dampingFraction` is exactly 1. Anything less overshoots, and a ribbon that
springs past its wattage before settling back is drawing a reading the machine
never had.

The sensors only change about **1.1 times a second** (measured with
`--sensorrate`: mean 939 ms between changes, never faster than 623 ms), so
there is no more detail to be had by animating for longer — a slow curve just
delays the number. The spring settles well inside that gap:

| | old (linear 1.2 s) | now (spring, response 0.42) |
| --- | --- | --- |
| 50% of the change | 616 ms | **125 ms** |
| 90% | 1091 ms | **275 ms** |
| fully settled | 1199 ms | **467 ms** |
| overshoot | none | none |

Measured with `--animtest`, which records the value SwiftUI hands the view on
every animation frame — 130 frames at a mean 8.2 ms gap, i.e. 121 fps with no
dropped frames.

**Nothing is published to the panel while it is closed.** An earlier version
animated for longer than the gap between readings, so a new animation began
before the last ended and the view never settled; left running behind a closed
popover that was a permanent 120 fps render loop measuring 21–34% of a core.
Absurd in an app whose job is watching power, and it inflated the very number on
screen. The first publish on opening
is wrapped in a transaction with animations disabled, so the panel does not
lurch from a stale reading to the current one each time it appears.

Closed, the app used to keep reading once a second, list every process every
three, and reassign an identical menu-bar icon each second, which makes AppKit
redraw the item and send it to the menu bar again. That last one alone was about
half the work. Measured on an M5 MacBook Pro with `proc_pid_rusage`, panel
closed, icon only:

| | before | now |
| --- | --- | --- |
| CPU, of one core | 1.7% | **0.01–0.2%** |
| CPU energy | 10 mW | **under 5 mW** |
| wakeups per second | 13 | **0.1–2** |

Open, nearly all the cost is redrawing while something moves. Digits that roll from
one figure to the next were more than half of it, so figures now switch at once,
and ribbons glide only when a flow changes by more than 1% of the total. CPU of
one core on the same machine, single runs of a few seconds:

| Panel open | before | now |
| --- | --- | --- |
| "Draw by app" open | 8.6% | **4.7–5.7%** |
| every section open | | 8.8% |

Note that pixel capture cannot verify any of this: `cacheDisplay` renders the
model layer, not the presentation layer, so a screenshot taken mid-animation
shows the final state. Recording `animatableData` is the way to see it.

### Layout

`SankeyLayout` is pure geometry with no UI dependencies, tested directly:

- Sources on the left, everything that takes power on the right.
- The fuller column sets the scale; the other is centred on the same axis.
- Each source is used up from the top before the next one, so ribbons never cross
  and always add up to their cards.

### Layout of the source

```
Sources/WattDropKit/     no UI, fully tested
  PowerSnapshot.swift     one instant of power state, plus sample states
  DevicePower.swift       a device on a port, and the adapter's rating
  SMCReader.swift         read-only AppleSMC user client
  PowerReader.swift       composes SMC + IOPowerSources + AppleSmartBattery
  SmartBatteryReader.swift IORegistry parsing and flow reconciliation
  PortPowerReader.swift   watts per port, and what is on it
  PortRegistry.swift      the IORegistry side of that
  DeviceIdentifier.swift  name and kind of a device
  DeviceMemory.swift      names learned for devices met before
  DevicePresence.swift    when a device appears and goes
  DisplayFlows.swift      the flows, rounded once
  SankeyLayout.swift      the diagram's geometry
  Tone.swift              the colours
  RibbonShape.swift       the animatable ribbon, and shared motion timing
  AppEnergySampler.swift  per-process energy, folded into per-app watts
  RuntimeEstimate.swift   runtime left, and the rolling load average
  SampleGuard.swift       rejects readings that cannot be true
  PowerSmoother.swift     calms jitter without unbalancing the flows
  SamplingCadence.swift   how often to read
  MonitoringPlan.swift    what to read at all, given what is on screen
  PowerHistory.swift      a day of power in three fixed rings
  HistoryStore.swift      the same, on disk
  HistoryCurve.swift      the chart's lines
  BatterySession.swift    the last stretch without a cable
  ChargeEstimate.swift    time to 80% and to full
  EnergyCounters.swift    IOReport's energy counters
  EnergyMeter.swift       watts from them, and which to believe
  HardwareBreakdown.swift the load divided between components
  HardwareSampler.swift   runs that while its section is open
  AwakeHolders.swift      what prevents sleep
  Format.swift            how figures are written
Sources/WattDrop/        the app
  Spec.swift              every layout constant
  BatteryPillView.swift   pill, status glyphs, draggable markers
  SankeyView.swift        nodes, ribbons, labels
  AppDrawView.swift       runtime card and the per-app rows
  PowerMonitor.swift      reads on that cadence, feeds the panel and the item
  CollapsibleSection.swift a bar that pulls down to show a section
  HistoryView.swift       the history chart
  HardwareView.swift      the component rows
  InfoViews.swift         battery health, sleep blockers, time on battery
  RunningApps.swift       pid to application name and icon
  PanelView.swift         the popover
  Settings.swift          markers, notifications, launch at login, label style
  StatusIcon.swift        the drop, its bolt when plugged in, or a battery
  Hotkey.swift            global ⌥⌘P, and the off-screen popover anchor
  App.swift               status item, popover, render/probe modes
```
