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

## Licence

Apache License 2.0 — see `LICENSE`.

Provided as is, with no warranty. This driver uses the device's own manufacturer-specific settings; that is how the W100 is meant to be configured, but you run it at your own risk.
