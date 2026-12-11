# Aqara Climate Sensor W100 — SmartThings Edge Driver

A SmartThings Edge driver for the **Aqara Climate Sensor W100** (`TH-S04D`, Zigbee model `lumi.sensor_ht.agl001`), paired over **Zigbee** (not Matter/Thread).

It adds the three things the stock and generic drivers do not provide.

| | Stock / generic drivers | This driver |
|---|---|---|
| Temperature | yes | yes, 0.1 °C |
| Humidity | yes | yes |
| **Battery** | **always 0 %** | **works** |
| **Three buttons** | **missing** | **plus / centre / minus** |
| **Reporting settings** | standard ZCL only — **the device ignores them** | **Aqara's own settings, as device preferences** |

## The problem this solves

The W100 does not honour standard ZCL (Zigbee Cluster Library) reporting configuration for its temperature and humidity. You can write `maximum report interval = 300` through a generic driver, read it back as 300, and the device will still report on its own schedule — with gaps of 30 to 50 minutes.

That is not cosmetic. If you drive a thermostat or a boiler from this sensor, a SmartThings rule of the form *"when temperature ≤ X for 10 minutes, turn on"* is only re-evaluated when a new temperature event arrives. When the room sits just above the threshold and the sensor goes quiet, the rule is never re-evaluated and the heating never starts. Measured here: **5 hours with no heating** while the room slowly cooled.

The W100 keeps its reporting rules in Aqara's manufacturer-specific cluster `0xFCC0`, which generic drivers cannot reach. This driver writes them, and exposes them as ordinary device preferences.

Note the asymmetry, because it is easy to misread: the device ignores ZCL reporting configuration for temperature and humidity, but **requires** it for the buttons, which send nothing at all until it is written.

## Supported device

```
Manufacturer : Aqara  (also matches LUMI)
Model        : lumi.sensor_ht.agl001
Product      : TH-S04D / Climate Sensor W100
```

The device must be paired as **Zigbee**. If it is currently on Thread/Matter, factory reset it (press the button 10 times), switch it to Zigbee protocol in the Aqara Home app, then pair it in SmartThings. An Aqara hub is not required for the protocol switch — the app alone is enough.

## Installation

1. Accept the channel invitation with the Samsung account that owns your hub:

   **CHANNEL_INVITATION_URL**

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
| Verbose logging | on | turn it off once you are happy |

Because the W100 is a sleepy battery device, a settings write may not land until its next check-in. **`Refresh` re-sends all of them** — use it if a value does not take.

At period 300 s the device reports roughly 290 times a day against about 24 at the factory default, so expect a correspondingly shorter battery life. If your rule already waits several minutes before acting, raise the period to 600 s; the behaviour is unchanged and the traffic halves.

Battery percentage does not come from the standard `PowerConfiguration` cluster, which reads back as `0` on this device. It comes from Aqara's own bundled report instead. Treat the figure as provisional: it reads 100 % on fresh batteries, but has not yet been observed declining over time.

## Buttons

The three buttons sit on separate Zigbee endpoints, which is why drivers that only fingerprint endpoint 1 lose them.

| Endpoint | Component | Button |
|---|---|---|
| 1 | `button1` | plus |
| 2 | `button2` | centre |
| 3 | `button3` | minus |

Each reports `pushed`, `held` and `double`. The device also sends a release event, which this driver ignores on purpose — emitting it would fire every automation twice.

**If one button never fires while the others do:** press any button on the device, then immediately hit `Refresh`. This is a sleepy device and it drops part of the configuration burst; a press keeps it awake long enough for the rest to land. Try this before re-pairing, and well before suspecting the hardware. A child lock that has stopped responding is the same fault — the lock needs plus and minus together, so it cannot complete while one of them is silent.

Measurements taken on this device, including the ones that led nowhere, are in `MEASUREMENTS.md`.

## Licence

Apache License 2.0 — see `LICENSE`.

Provided as is, with no warranty. This driver writes to a manufacturer-specific Zigbee cluster; that is how the device is meant to be configured, but you run it at your own risk.
