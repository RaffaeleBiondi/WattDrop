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
| **SMC** (`T…`, `F<n>Ac`) | temperatures, fan speed | 2 s, on screen |
| **SMC** (`PBLR`) | display watts, on a Mac17,2 only | 3 s, on screen |
| **`proc_pid_rusage`** | per-process energy, CPU row | 3 s, on screen |
| **IOReport** | GPU, and the CPU where its counter works | 3 s, on screen |
| **IOPMLib** | what prevents sleep | 5 s, on screen |
| **The helper**, if installed | whole CPU, Neural Engine, thermal pressure, system processes | 3 s, on screen |

"On screen" means in an open section of the panel or on the page of the window you are
looking at.

The obvious approach — read `AppleSmartBattery`'s `PowerTelemetryData` — turns
out to republish only about **once a minute**, which is useless for a live
diagram. The SMC exposes the same quantities as sensors that update every
second, so that is what the app runs on. `AppleSmartBattery` is still read for
the slow-moving facts, where a minute of staleness costs nothing.

### How often it reads

Only as often as something on screen can show the result:

| State | Flows and ports | Process scan |
| --- | --- | --- |
| Panel or window on screen | 1 s | 3 s, if a section or page needs it |
| Closed, item shows watts | 3 s | baseline once a minute, if a section needs it |
| Closed, icon or percentage | 15 s | baseline once a minute, if a section needs it |
| Display asleep | paused | paused |

`MonitoringPlan` decides all of this in one place. "Draw by app" and the hardware
breakdown need the process scan and share it. A window that is minimised or fully covered
counts as closed. The history has no timer: it stores
the readings above, so it has a gap wherever the display was asleep.

Cable and charge changes arrive as IOPowerSources notifications in every state,
so the icon does not wait for the next read. What can be out
of date with both closed is the wattage in the item's tooltip, by up to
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
A Mac that does not publish the raw remaining capacity is read by another key, or by
its percentage, a few percent high; `--probe` lists which keys it has.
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
administrator rights, which the app does not have. The GPU counter works.
Everything else, the fans included, is in **Unattributed**.

The display has a row where its sensor is known, which so far is one model. On a
Mac17,2, three swings of the brightness between 10% and 100% took the SMC key `PBLR`
from 0.27 W to 5.3 W and back, and moved none of the other 52 power keys. Apple
documents none of them, and the same letters can mean something else on another Mac, so
there the display stays in Unattributed.

With the helper, the CPU row is the whole CPU, measured by macOS's `powermetrics`, and
the Neural Engine gets a row. How the CPU's watts divide between the two kinds of core
is an estimate, in the proportion the kernel bills to processes. `powermetrics` also
gives the thermal pressure, which says whether heat is slowing the chip down. Without
the helper the Power page shows the coarser thermal state macOS tells every app.

### Temperatures

The app asks the SMC for its list of keys and reads every one that holds a temperature,
so a Mac nobody has looked at still shows all its sensors. Readings outside 10–130 °C are
left out: such a sensor is off, or is not a thermometer.

Apple documents none of these keys and changes their meaning with every chip. A sensor
gets a name only where someone has established one for that chip, and otherwise keeps its
code. The names come from:

- [exelban/stats](https://github.com/exelban/stats), its list of sensors;
- [aurora-silicon/linux](https://github.com/aurora-silicon/linux), its device trees,
  whose authors loaded one cluster at a time, which macOS does not allow;
- [MiikaLaurila/mac-temp-sensor-analysis](https://github.com/MiikaLaurila/mac-temp-sensor-analysis),
  which found that sensors on an M5 share a core.
- [Justaboringname/pastecheck](https://github.com/Justaboringname/pastecheck), for the
  estimates below, checked on an M5 with 50 readings a second apart

On an M5 the hottest figures are no sensors. `TVC0` is the hottest CPU probe plus a few
degrees, 5.5 in those readings, `TVG0` the same for the GPU, `TVD0` the higher of the two,
and `TCMb` repeats `TVD0` a second later. They are the Mac's own estimate for the spots
between its probes, and the page calls them that. The fan does not follow them.

On the M5 here, only the `Te` keys cooled when the efficiency cores alone eased off, so
those are the efficiency cores and the `Tp` keys the super cores. A name says which
cluster a sensor sits on. The numbers follow the order of the keys, not Apple's
numbering of the cores.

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

So the list does not pretend apps sum to the wall figure. Without the helper, whatever
is not attributable to an app is shown as a **System & display** row, and it is usually
the largest number on screen.

**That row is not an idle figure**, which is the easiest thing to misread about
it. WindowServer is the clearest case: it runs as `_windowserver`, so
`proc_pid_rusage` is denied for it and its energy cannot be read at all — let
alone charged to the app whose drawing keeps it busy. Measured on this machine
it was using 52% of a core while the whole app list totalled 2.6 W against a
31 W system load. The row also carries the display, the GPU, every other
root-owned daemon, and the roughly half of app power that `ri_energy_nj` does
not bill. A machine reading 30 W here is working, not resting.

The helper runs as root and can read every process. With it the row splits in two:
**System processes**, WindowServer included, and **Display & other hardware**, which is
what is left. That is CPU energy only, as for the apps, so the second row still carries
what the kernel does not bill.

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

The app itself is read-only. It opens the SMC user client for reading and never writes
a key, and the code that can write is not linked into it. It makes no network
connections.

### Stay awake

WattDrop makes the request `caffeinate` makes: a power assertion against idle sleep, and a
second one for the display if that is to stay on. They need no rights and do not depend on
the chip. macOS withdraws them by itself when the app is gone, even after a crash.

They do not prevent sleep that someone asks for, by closing the lid or from the Apple menu.
**Lid closed** goes through the [helper](#the-lid).

When the lid closes and there is no other display, the app turns the display off, as nobody
can see it. When it ends with the lid still closed, the app puts the Mac to sleep, which macOS
does not catch up on by itself. That takes sleep to be on again. If the helper does not manage
it at once, the app asks again for 15 seconds and looks every 3 for up to 90, longer than the
helper takes to let go by itself. It stops as soon as the lid opens, a display is connected or
the Mac has slept, and it leaves a Mac alone whose sleep someone else has turned off. Quitting
the app lets the Mac sleep, but does not send it to sleep.

It also ends when macOS reports a critical temperature, or at 5% on battery even if no charge
was chosen. A closed Mac that got that hot is not kept awake again when it has cooled, for in a
bag it would only get hot again. That takes opening the lid, or a new start at another display.
After a low battery it takes the lid or the cable, not a gauge that wavers by a percent.

`StayAwake` decides, and nothing else is polled for it: the app looks again when macOS announces a
change of power, displays or running apps, and one timer waits for the end of a session.
Core Animation moves the water, and only while the panel or the page is open.

## The helper

Fan control, the charge limit and the readings above need root. They live in a separate
program, `WattDropHelper`, which is not installed until you ask for it in the General
page.

**What it was tried on.** One MacBook Pro M5 (Mac17,2) with macOS 27.3. There the
mechanisms for the fan and the charge limit were tried by hand. With the finished helper,
the fan was held at full speed and went back to Apple's control on Auto, when the app quit
(within a second) and when it was killed (after the 10 seconds of the lease). On a curve it
followed the temperature up and down. A limit of 75% made the Mac run off its battery with
the cable in, macOS's own 80% came back afterwards, and charging to 100% once ended at the
unplugging. The limit stayed through the helper's removal. Sent to sleep with the fan held,
the Mac was heard to slow it down; that sleep was called off within seconds, so taking the
fan again after a full one has only been tried in tests with stand-ins. So have a restart
of the Mac, the range over days, the pause for heat and the notice of a recalibration.

On a MacBook Pro M1 Pro (MacBookPro18,1) with macOS 27.0, the finished helper held both
fans at a fixed speed, and they went back to Apple's control on Auto, when the app quit and
when the lease ran out. Other Macs are untested.

### How it is installed

macOS asks for an administrator password. A short script then copies the helper from the
app to `/Library/PrivilegedHelperTools`, writes a LaunchDaemon to
`/Library/LaunchDaemons` and starts it. Both files are named
`io.github.raffaelebiondi.wattdrop.helper` and belong to root. launchd starts the helper
at boot, and again if it crashes.

The app sits in a folder that any program of yours can write to, so the helper inside it
could be swapped while the password window is open. The app therefore knows the SHA-256 its
helper was built with, and the script checks root's own copy against it before anything
runs. This does not help if the whole app was replaced before you opened it.

A helper from another version is not used until it is replaced, which takes the password
again. An updated app asks for it when it first starts, once for each version of the helper.
Most updates of the app do not change the helper, and then there is nothing to ask.

Removing it gives the fan back, restores the charge limit from before the helper, and
deletes the two files and what the helper remembered. If another program has set a limit since, that one stays.

### What it accepts, and from whom

The app talks to it over XPC. It can ask for nine things: the helper's version, to set
the fan or read its state, to set the charge limit, charge to 100% once or read the
charge state, to stay awake with the lid closed or no longer, a power report, and to put
everything back before removal. No request can
name an SMC key, a file or a command. Every value is checked again on the helper's side,
and requests over 16 KB are refused, as are more than 32 of a kind at a time.

It writes two SMC keys per fan, the mode and the target speed, and macOS's settings for
the charge limit and for sleep. It keeps one small file, readable only by root, with what was
asked and the limit to restore, and an empty one while it keeps the Mac from sleeping.

It obeys only the user at the screen, and only if they are an administrator, checked
again at each order.

**The known limit.** A helper would normally also check the code signature of whoever is
calling. WattDrop is signed ad hoc, without a developer certificate, and such a signature
proves nothing about who made a program. So any other program running as that same user
can ask the helper for the same things. What it could do is bounded: change the fan
within its limits and above the safety floor, change the charge limit, which can run the
battery down to 20%, keep the Mac from sleeping, and read power figures. If that is too much, do not install the helper.

### The lid

No app can ask macOS to stay awake with the lid closed. The only switch is the one behind
`pmset disablesleep`, which turns off all sleep, also from the Apple menu, and outlives a
restart. So the helper holds it like the fan, for as long as the app keeps asking:

- The app renews its request every 20 seconds. After 60 without one, because it quit, hung or
  crashed, the helper turns sleep on again.
- Before turning sleep off, the helper leaves a mark on the disk. A helper that starts and finds
  one turns sleep on first, so neither a crash nor a restart leaves a Mac that cannot sleep.
  Removing the helper does the same.
- If sleep was already off, by hand for example, the helper leaves it as it is, then and after.

`pmset -g | grep SleepDisabled` shows 1 while it is held. This has been tested with stand-ins
for macOS's switch, and not yet with a lid.

### The fan

**Auto** is Apple's control. **Fixed** holds a speed. **Curve** has two to eight points
and follows the hottest CPU or GPU sensor; below its first point the fan is Apple's,
which is the only way it can stop.

A command is a lease of 10 seconds, which the app renews every 3. If the app quits, hangs
or crashes, the lease runs out and the fan goes back to Apple's control. Quitting asks for
that at once. The app takes the fan again at its next launch if you had left it on Fixed or
Curve.

While it holds the fan, the helper looks every 2 seconds:

- From 82 °C a floor rises in a straight line, from the slowest speed to full speed at
  95 °C, and wins over whatever was asked. After 5 seconds at 95 °C the fan stays at full
  speed until the chip is below 92 °C.
- Speeding up is immediate. Slowing down is gradual, and the curve follows the temperature
  down only once it has fallen by 3 °C.
- The temperature counts as unreadable when a whole part of the chip stops answering, or
  when no CPU core has a sensible one, even if other sensors still do.
- If the fan does not go back to Apple's control when it is told to, it is set to full speed
  and told again every 2 seconds.
- The fan goes back to Apple's control if the sensors cannot be read, writes keep failing
  or another program changes the fan, and before the Mac sleeps. The app's next renewal
  takes it again once the Mac is awake for good: the short wakes that macOS makes during
  the night do not count.
- If the helper itself crashes, launchd starts a new one, and the first thing that does is
  give the fan back. One that hangs is noticed within half a minute and ends itself. If
  the Mac's controller does not answer the new one, it keeps asking.

Macs differ in how they report a fan's mode, and the helper goes by what it finds:

- The key is `F0md` on an M5 and `F0Md` on an M1 Pro.
- Apple's control reads 0, or 3 on an M1 Pro with its fans at rest. Any other mode that is
  not the helper's own counts as another program's.
- An M1 Pro goes on giving the old mode for up to 225 ms after a new one was written. The
  helper waits up to 0.4 seconds for it, also before its first look when it starts, and
  gives back a fan that never confirmed being taken, whatever it reads.

A Mac whose fans have neither key counts as having none that can be controlled.

### The charge limit

The limit is macOS's own. The helper stores it where macOS keeps its limit, tells macOS
that it changed, and reads it back through a private framework to see that it was taken.
Any value from 20 to 100% can be asked for. macOS then enforces it by itself, asleep or
awake, whether or not WattDrop is running. A private interface can change with any macOS
update; if the parts it relies on are missing, the helper says that no limit is available.

macOS treats that number as the charge to hold, not only as the point to stop charging. So
with a limit below the present charge it runs the Mac off the battery until the charge gets
there, even with the cable in. WattDrop cannot turn that off, so it asks before setting such
a limit, and before ending **Charge to 100% Once** early. A full charge is kept until the
cable comes out. If it goes back in soon after, the Mac runs off the battery down to the
limit.

**The range** avoids small top-ups by moving the limit. A burst of work that needs more
than the adapter gives takes a few percent out of the battery, and with a fixed limit macOS
sooner or later charges them back. With a range, the helper lowers macOS's limit along with the charge,
so there is nothing to top up. Once the charge falls below the lower end, it puts the upper
one back and the battery charges to it. It never drains the battery towards the lower end.
Following the charge takes the helper but not the app.

**Pause when hot** works the same way: the limit is set to the present charge when the
battery passes the chosen temperature, 35 °C to begin with. Charging goes on once it is 2 °C
cooler, and after five minutes at the earliest. The pause ends when the Mac goes to sleep.

Both move macOS's limit for a while only. When the helper ends, for a restart or an update,
it first puts back the limit you chose. A request that macOS did not take is repeated every
five minutes. If the file with the limit to restore cannot be read, a limit below 80%, which
System Settings does not offer, is taken for a leftover and set to 100%.

**Recalibration.** Now and then macOS charges to 100% whatever the limit, to measure the
battery. When the charge climbs past the limit, the helper looks in the system log for
macOS's own message about it. That is how the Battery page can tell it from a limit that is
not being kept.

**Turning the limit off.** There is only one limit, and WattDrop's takes the place of the
one in System Settings while it is on. The helper remembers what that was and puts it back
when you turn the limit off, or remove the helper. After that it has nothing in force, and
System Settings is in charge again.

If System Settings or another program sets another limit, the helper leaves it alone until
you set one in WattDrop again.

### What it costs

The power report runs `powermetrics` and reads every process, but only while something on
screen shows it, and stops about ten seconds after the last request. With the fan on Auto
and nobody asking, what is left is a look at the charge every half minute and whenever it
changes. The helper's own use has not been measured.

## Development

Every layout constant is in [`Spec.swift`](Sources/WattDrop/Spec.swift), in points
on the 340 pt panel, and the colours are in
[`Tone.swift`](Sources/WattDropKit/Tone.swift) with a test for text contrast.

```bash
swift test                                  # 672 tests, no hardware needed
./build.sh                                  # bundle without installing

.build/release/WattDrop --probe            # current reading, balance check, runtime
.build/release/WattDrop --smc              # raw sensor sampling, 10 ticks
.build/release/WattDrop --apps             # per-app watts vs system total
.build/release/WattDrop --diagnose         # status item placement and notch
.build/release/WattDrop --stability        # 60 samples, flags impossible readings
.build/release/WattDrop --animtest dir/    # frame-by-frame animation measurement
.build/release/WattDrop --sensorrate      # how often the SMC actually changes
.build/release/WattDrop --render-menubar dir/   # the status item, each style
.build/release/WattDrop --selftest out.png # opens the real popover, captures its pixels, checks the hotkey
.build/release/WattDrop --render out.png --width 340 --scale 3.7235 --live
.build/release/WattDrop --render out.png --state charging-phone --appearance light --open apps,history,hardware,battery,awake
.build/release/WattDrop --ports            # what every port reads, 10 ticks
.build/release/WattDrop --render-window dir/ --width 760 --height 560   # every page of the window
.build/release/WattDrop --render-fan out.png --state curve --appearance light
.build/release/WattDrop --render-hardware out.png --state report --list
.build/release/WattDrop --render-history out.png --window 24h
```

`--render` draws the panel offscreen. With `--open stayawake`, `--awake` takes `off`,
`session`, `endless`, `app` or `low`. States: `charging`, `battery`, `full`,
`sample`, `charging-phone`, `charging-three`, `battery-two`, `assist-phone` and
`trickle`. It shows every section in the usual order, or those given with
`--sections temperatures,fan`; `--open` says which of them are open.
`--render-window` draws into an existing folder, light and dark, from made-up data; only
the list of temperature sensors is this Mac's. `--render-hardware` takes the states
`partial`, `whole`, `scaled`, `settling`, `report`, `report-hot` and `report-scaled`, or
`--live`; with `--list` it draws the app list instead. `--render-fan` takes `auto`,
`fixed`, `curve`, `missing`, `outdated`, `working`, `unknown`, `taken`, `unreadable` and
`row`. None of these needs the helper.

`scripts/make-screenshots.sh` draws the README's pictures again, all but the menu bar's.

Render at the app's real point size and scale the image up: rendering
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

A panel that is open is not always one that anyone sees. It stays on the desktop it was
opened on, and whoever moves to another one finds it gone, while it went on measuring and
drawing at 18% of a core. So the window server decides whether it is seen (`PanelSight.swift`),
as it does for the window, and one that is not costs what a closed one does.

These figures are from before the window and the helper, and have not been measured
again. With both the panel and the window closed and no helper, the app still runs the
same timers.

Open, nearly all the cost is redrawing while something moves. Digits that roll from
one figure to the next were more than half of it, so figures now switch at once,
and ribbons glide only when a flow changes by more than 1% of the total. CPU of
one core on the same machine, single runs of a few seconds:

| Panel open | before | now |
| --- | --- | --- |
| "Draw by app" open | 8.6% | **4.7–5.7%** |
| every section open | | 8.8% |

What is not drawn to scale may bounce, and does (`Liveliness.swift`): the panel
arrives piece by piece each time it opens, a section springs open, headings and
buttons give way when pressed. Ribbons run out from the left once and then keep to
`Motion.flow`. With Reduce Motion on none of it moves. A section's contents only
appear once the rows below have made way, or the two would be seen through each other.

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
  PanelLayout.swift       the panel's sections and their order, the window's pages
  Tone.swift              the colours
  RibbonShape.swift       the animatable ribbon, and shared motion timing
  AppEnergySampler.swift  per-process energy, folded into per-app watts
  DrawRows.swift          the app list, with what is left over
  RuntimeEstimate.swift   runtime left, and the rolling load average
  SampleGuard.swift       rejects readings that cannot be true
  PowerSmoother.swift     calms jitter without unbalancing the flows
  SamplingCadence.swift   how often to read
  MonitoringPlan.swift    what to read at all, given what is on screen
  PowerHistory.swift      a day of power in three fixed rings
  HistoryStore.swift      the same, on disk
  HistoryCurve.swift      the chart's lines
  BatterySession.swift    the last stretch without a cable
  BatteryDiary.swift      each day's use, the charges and the cycles, and macOS's log
  ChargeEstimate.swift    time to 80% and to full
  EnergyCounters.swift    IOReport's energy counters
  EnergyMeter.swift       watts from them, and which to believe
  HardwareBreakdown.swift the load divided between components
  HardwareSampler.swift   runs that while its section is open
  PowerMetricsParser.swift reads what powermetrics writes
  Temperatures.swift      one sensor's reading
  TemperatureCatalog.swift names and groups of the sensors, by chip
  TemperatureSampler.swift finds the sensors and reads them
  TemperatureSummary.swift hottest and average of each group
  FanCurve.swift          the fan's limits, a curve, and the safety floor
  FanCurveEditing.swift   what an edit may do to a curve
  ChargeDraft.swift       the charge controls while they are being moved
  HelperProtocol.swift    everything the app can ask the helper
  HelperLink.swift        XPC calls that always come to an end
  HelperInstallation.swift the scripts that install and remove the helper
  AdminGroup.swift        whether a user is an administrator
  AwakeHolders.swift      what prevents sleep
  StayAwake.swift         whether to keep the Mac awake, and the scale of the dial
  SleepAssertion.swift    the request to macOS
  MacLid.swift            whether the lid is closed, and sleep turned off
  Format.swift            how figures are written
Sources/PowerUIShim/     the private framework behind the charge limit
Sources/WattDropHelper/  main.swift, which launchd runs as root
Sources/WattDropHelperKit/ what that is made of, never linked into the app
  HelperService.swift     answers requests, on a queue for each kind of work
  ClientCheck.swift       who may ask
  FanController.swift     the lease, the curve and when to let go
  FanSensors.swift        what it needs to see
  SMCPort.swift           a connection to the SMC
  SMCWriter.swift         the only code that writes to it
  SleepWatcher.swift      before sleep and after
  ChargeController.swift  the limit, the range, the heat pause, the full charge
  ChargeLimit.swift       macOS's own limit
  ChargeBattery.swift     charge, cable and battery temperature
  ChargeEvents.swift      when to look at them
  ChargeStore.swift       what outlives the helper
  LidController.swift     sleep with the lid closed
  CalibrationWatch.swift  finds a recalibration in the system log
  PowerReporter.swift     whole-CPU power and system processes, on request
  ChildProcess.swift      runs powermetrics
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
  MainWindow.swift        the window, its sidebar and its menus
  Roots.swift             connects the panel and the window to live data
  PageStyle.swift         what the window's pages share
  OverviewPage.swift, BatteryPage.swift, PowerPage.swift, HistoryPageView.swift,
  MenuBarPage.swift, GeneralPage.swift    a page each
  FanView.swift           the fan's page, and its row in the panel
  FanArt.swift            the fans that turn, and their gauge
  BatteryHealth.swift     the Health tab of the battery's page
  BatteryArt.swift        the cells, and the charts of cycles and charges
  FanCurveEditor.swift    the curve, drawn by hand
  StayAwakeModel.swift    follows the Mac and holds the request
  PanelSight.swift        whether anyone can see the panel
  LidWatcher.swift        hears the lid close
  SleepDebt.swift         the sleep a closed Mac is owed afterwards
  StayAwakeDial.swift     the ring and the water
  StayAwakeView.swift     the section, the page and the menu
  TemperatureView.swift   the temperatures, on their page and in the panel
  HelperModel.swift       what the app knows about the helper
  HelperClient.swift      talks to it over XPC
  HelperInstaller.swift   asks for the password
  Settings.swift          the settings kept by the app, and notifications
  StatusIcon.swift        the drop, its bolt when plugged in, or a battery
  Hotkey.swift            global ⌥⌘P, and the off-screen popover anchor
  App.swift               status item, popover, render/probe modes
  PortsProbe.swift, *Preview.swift        --ports and the other renders
```
