# Aqara Climate Sensor W100 — SmartThings Edge Driver

A SmartThings Edge driver for the **Aqara Climate Sensor W100** (`TH-S04D`, Zigbee model `lumi.sensor_ht.agl001`), paired over **Zigbee** (not Matter/Thread).

It adds the three things the stock and generic drivers do not provide.

| | Stock / generic drivers | This driver |
|---|---|---|
| Temperature | yes | yes, 0.1 °C |
| Humidity | yes | yes |
| **Battery** | **always 0 %** | **works** |
| **Three buttons** | **missing** | **plus / centre / minus** |
| **Reporting intervals** | **the device ignores standard settings** | **set from device preferences** |

## The problem this solves

The W100 decides for itself how often to report temperature and humidity. A generic driver can set a reporting interval, read it back unchanged, and the device will still report on its own schedule — with gaps of half an hour or more.

That matters if you drive a thermostat or a boiler from this sensor. A rule of the form *"when temperature is at or below X for 10 minutes, turn on"* is re-evaluated when a new temperature reading arrives. If the room sits just above the threshold and the sensor goes quiet, there is nothing to re-evaluate and the heating does not start — with the sensor online and healthy the whole time. **Hours can pass with no heating.**

The device does hold its own reporting settings, in a place generic drivers cannot reach. This driver writes them and exposes them as ordinary device preferences.

The buttons work the opposite way round, which is easy to misread: they send nothing at all until reporting is configured on them. The driver does this, and re-sends it on `Refresh`.

## Supported device

```
Manufacturer : Aqara  (also matches LUMI)
Model        : lumi.sensor_ht.agl001
Product      : TH-S04D / Climate Sensor W100
```

The device must be paired as **Zigbee**. If it is currently on Thread/Matter, factory reset it (press the button 10 times), switch it to Zigbee protocol in the Aqara Home app, then pair it in SmartThings. An Aqara hub is not required for the protocol switch — the app alone is enough.

## Installation

1. Accept the channel invitation with the Samsung account that owns your hub:

   <https://bestow-regional.api.smartthings.com/invite/Bxlrr5GgQ4lP>

2. Enroll your hub in the channel.
3. Under the enrolled hub, open **Available Drivers** and install *Aqara Climate Sensor W100*.
4. If the device is already paired, open it in the SmartThings app → **Driver** → **Select different driver**. The device ID is preserved, so existing routines and rules keep working. If it is not paired yet, pair it now and the fingerprint will pick this driver up.

### Building it yourself instead

```
smartthings edge:drivers:package .
smartthings edge:channels:assign <driver-id> <version> --channel <your-channel-id>
smartthings edge:drivers:install <driver-id> --hub <your-hub-id> --channel <your-channel-id>
```

## Settings

All of these are device preferences in the SmartThings app. Changing one writes it to the device immediately.

| Setting | Default | Notes |
|---|---|---|
| Temperature reporting mode | threshold + period | mode 0 disables temperature reporting entirely |
| Temperature threshold | 0.2 °C | entered in 0.1 °C steps, so `2` means 0.2 °C |
| Temperature period | 300 s | the heartbeat; the reason this driver exists |
| Humidity reporting mode | threshold only | humidity rarely drives automations |
| Humidity threshold | 5 % | |
| Battery 0 % / 100 % voltage | 2200 / 3000 mV | only used if the device ever reports a voltage |
| Secondary line source | Off | *Linked sensor* feeds the bottom display line — see below |
| Thermostat mode | off | experimental; **silences the three buttons while on** — see below |
| Verbose logging | on | turn it off once you are happy |

Because the W100 is a sleepy battery device, a settings write may not land until its next check-in. **`Refresh` re-sends all of them** — use it if a value does not take.

At period 300 s the device reports roughly 290 times a day against about 24 at the factory default, so expect a correspondingly shorter battery life. If your rule already waits several minutes before acting, raise the period to 600 s; the behaviour is unchanged and the traffic halves.

Battery percentage comes from the device's own periodic report rather than from the standard battery attributes, which read back as zero on this model. Treat the figure as approximate: it reads 100 % on fresh batteries but has not yet been observed declining over time.

## Buttons

The three buttons sit on separate Zigbee endpoints, which is why drivers that only fingerprint endpoint 1 lose them.

| Component | Button |
|---|---|
| `button1` | plus |
| `button2` | centre |
| `button3` | minus |

Each reports `pushed`, `held` and `double`. The device also sends a release event, which this driver ignores on purpose — emitting it would fire every automation twice.

**If one button never fires while the others do:** press any button on the device, then immediately hit `Refresh`. This is a sleepy device and it drops part of the configuration burst; a press keeps it awake long enough for the rest to land. Try this before re-pairing, and well before suspecting the hardware. A child lock that has stopped responding is the same fault — the lock needs plus and minus together, so it cannot complete while one of them is silent.

## The display's two extra lines (experimental)

The W100's screen has two lines that no public integration fills: a **middle thermostat line** and a **bottom "Secondary" line**. Both are driven over the manufacturer cluster, and this driver can switch either one on. They are independent features and behave very differently.

### Secondary line — a second sensor on the display

The bottom line shows a temperature and humidity reading from somewhere other than the W100 itself. Set **Secondary line source** to *Linked sensor* and the driver pushes readings from another sensor onto it.

The catch is where that sensor has to live: **in this same driver**. An Edge driver can enumerate its own devices and nothing else, so a sensor handled by any other driver is invisible to it. To use your own sensor, add its fingerprint to `fingerprints.yml`, build the driver, and switch the sensor onto it.

One sensor is claimed out of the box, the **SONOFF SNZB-02DR2**, so the feature is usable without building anything. If you do not want this driver picking up SNZB-02DR2 units that join your network later, delete that entry from `fingerprints.yml` and build your own copy. Devices already paired are not affected — driver assignment happens when a device joins.

Readings go out as the sensor reports them, and the last known values are pushed immediately when you select *Linked sensor* or when the driver is reinstalled, so the line is never blank waiting for a sleepy sensor's next report.

**Why not outside weather instead?** It was tried and measured. With the `lan` permission granted the driver opens a socket, but any hostname fails with `host or service not provided, or not known`. DNS resolution is not implemented in the Edge libraries and sockets are restricted to private addresses — an Edge driver cannot reach the internet at all. This is a platform boundary, not a missing feature.

### Thermostat mode — the middle line

**Thermostat mode (experimental)** turns on the middle line, with a mode icon and a setpoint, and lights the control indicator in the top-left corner of the display.

It costs you the buttons. **While thermostat mode is on, the three buttons stop reporting entirely** — on this unit, measured four times across separate captures:

| Capture | Thermostat mode | Button events |
|---|---|---|
| 1 | on | 0 |
| 2 | off | 10 |
| 3 | on | 0 |
| 4 | off | 7 |

The buttons come back the moment it is switched off. It is off by default for that reason.

There is also no way to change the mode or setpoint from SmartThings. The device is supposed to send its thermostat state back to the hub, and the driver is supposed to echo it; this unit never sends it, so the capability tiles stayed permanently empty and were removed. The line shows a fixed default. The driver still answers that message if it ever arrives.

**Firmware note.** Newer W100 firmware uses two additional attributes for the thermostat subscription. On this unit both are rejected with `UNSUPPORTED_ATTRIBUTE`, in all three of read, write and probe, so the driver uses the older frame format. The newer path is kept in the code in case a firmware update changes that.

## Licence

Apache License 2.0 — see `LICENSE`.

Provided as is, with no warranty. This driver uses the device's own manufacturer-specific settings; that is how the W100 is meant to be configured, but you run it at your own risk.
