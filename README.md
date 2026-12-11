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

The W100 does not honour standard ZCL reporting configuration. You can write `maximum report interval = 300` through a generic driver, read it back as 300, and the device will still report on its own schedule — with gaps of 30 to 50 minutes.

That is not cosmetic. If you drive a thermostat or a boiler from this sensor, a SmartThings rule of the form *"when temperature ≤ X for 10 minutes, turn on"* is only re-evaluated when a new temperature event arrives. When the room sits just above the threshold and the sensor goes quiet, the rule is never re-evaluated and the heating never starts. Measured here: **5 hours with no heating** while the room slowly cooled.

The W100 keeps its reporting rules in Aqara's manufacturer-specific cluster `0xFCC0`, which generic drivers cannot reach. This driver writes them:

| Attribute | Meaning | Range |
|---|---|---|
| `0x0165` | reporting mode: off / threshold / period / threshold+period | 0–3 |
| `0x0164` | temperature threshold | 0.2–3.0 °C |
| `0x0163` | temperature period | 1–600 s |
| `0x016C` | humidity reporting mode | 0–3 |
| `0x016B` | humidity threshold | 2–10 % |

All writes use manufacturer code `0x115F`. With mode 3, threshold 0.2 °C and period 300 s, you get a guaranteed 5-minute heartbeat plus an immediate report on any 0.2 °C move.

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

### Battery life

At period 300 s the device reports roughly 290 times a day against about 24 at the factory default, so expect a correspondingly shorter battery life than the rated figure. If your rule already waits several minutes before acting, raise the period to 600 s; the behaviour is unchanged and the traffic halves.

## How battery is read

Aqara does not populate the standard `PowerConfiguration` cluster on this device — both `BatteryVoltage` and `BatteryPercentageRemaining` read back as `0`. The driver deliberately ignores a `0` there rather than reporting an empty battery.

Instead the value comes from Aqara's bundled report, cluster `0xFCC0` attribute `0x00F7`, which arrives on its own roughly every 55 minutes as a tag-length-value blob. The observed tags on this model:

```
0x03  chip temperature
0x05  RSSI (Aqara's own encoding)
0x0A  parent NWK address
0x0C  ?
0x0D  ?
0x13  ?
0x64  temperature, cached
0x65  humidity, cached
0x66  battery percentage      <-- used
0x67  ?
```

**Caveat:** tag `0x01` (battery voltage in mV), which other Aqara devices send, is absent on this model. Tag `0x66` reads `100` on a device with fresh batteries, which is consistent, but it has not been observed declining over time yet — so treat the battery figure as provisional. The driver logs it as unverified. Reports confirming or refuting it are welcome.

## Buttons

The three buttons sit on separate Zigbee endpoints, which is why drivers that only fingerprint endpoint 1 lose them.

| Endpoint | Component | Button |
|---|---|---|
| 1 | `button1` | plus |
| 2 | `button2` | centre |
| 3 | `button3` | minus |

Each reports `pushed`, `held` and `double` from cluster `0x0012`, attribute `0x0055`. The device also sends a release event, which this driver ignores on purpose — emitting it would fire every automation twice.

### Binding is not enough

This is the part that costs people days. **The W100 sends nothing at all for a button press until reporting is configured on that endpoint.** A bind request returns `SUCCESS` and still leaves the buttons silent, because the device falls back to the ZCL default maximum reporting interval of `65535`, and at that value it suppresses presses entirely.

The driver therefore sends a `ConfigureReporting` for `0x0055` to endpoints 1, 2 and 3 on both `doConfigure` and `refresh`:

| Maximum interval | Result |
|---|---|
| `65535` (ZCL default) | no button events at all |
| `3600` | presses arrive, but the device also replays the last value hourly — phantom button events |
| `0` | presses arrive, no replays |

So both the minimum and the maximum are set to `0`. Measured on a real device; the interval behaviour was first reported in [Zigbee2MQTT issue #32584](https://github.com/Koenkk/zigbee2mqtt/issues/32584).

The device accepts the configuration (`ConfigureReportingResponse: SUCCESS`) but does not persist it — a later `ReadReportingConfiguration` returns `NOT_FOUND` while the buttons keep working. That is why `refresh` re-sends it.

### Wake the device before configuring it

The W100 is a sleepy end device, and `doConfigure` sends a burst of about a dozen packets. On the test device the later packets in that burst were repeatedly lost: endpoints 1 and 2 answered the `ConfigureReporting`, endpoint 3 never did, and the minus button stayed silent for hours while the other two worked. Everything else was identical across the three endpoints, which made it look like a hardware fault.

It was not. **Press a button on the device, then immediately hit `refresh`.** The device stays awake for a moment after a press, the remaining packets land, and the third button starts reporting.

If one button never fires while the others do, this is the first thing to try — before re-pairing, and well before suspecting the hardware.

The same fault has a second symptom that looks unrelated: **the child lock stops working.** It is a device-local function, toggled by holding plus and minus together, so it needs no driver support — but if one of those two buttons is not registering, the combination can never complete. On the test device the child lock came back by itself the moment the third button started reporting. One cause, two symptoms.

### The child lock cannot be exposed to the app

The lock is device-local and there is no attribute to drive it from a driver. Two manufacturer-specific attributes on `0xFCC0` have been suggested as candidates; both were read on a W100 running the older firmware and both answered `UNSUPPORTED_ATTRIBUTE`:

| Attribute | Read result |
|---|---|
| `0x0277` | `UNSUPPORTED_ATTRIBUTE` |
| `0x0202` | `UNSUPPORTED_ATTRIBUTE` |

Zigbee2MQTT's W100 definition does not expose a child lock either, which is consistent: the lock appears to live entirely in the device's own firmware and never reaches the wire. So a `switch` capability for it would have nothing to write to, and the driver does not offer one. If a newer firmware ever exposes it, the attribute will have to be found by measurement, not by guesswork.

Because of this the driver keeps the burst as short as it can: it configures endpoints 1-3 only, and `refresh` re-sends both the bindings and the reporting configuration so a missed packet can always be retried by hand.

## Not implemented

- The W100's thermostat-binding mode, external temperature sensor input and display control. The attributes are known (`0x0172`, `0x0173`, `0x016F`) but untested here.
- High/low temperature and humidity alarms (`0x0166`, `0x0167`, `0x016D`, `0x016E`).

Pull requests welcome.

## Credits

No code was copied from these projects — SmartThings Edge drivers are Lua against a different API — but the protocol knowledge came from them and each was cross-checked against the other:

- **[kkossev/Hubitat](https://github.com/kkossev/Hubitat)** — the Hubitat W100 driver (Apache 2.0). Source of the TLV battery structure, the button endpoint map and the action value lookup.
- **[Koenkk/zigbee-herdsman-converters](https://github.com/Koenkk/zigbee-herdsman-converters)** — Zigbee2MQTT device converters (MIT). Source of the `0xFCC0` attribute IDs, data types, scales and the `0x115F` manufacturer code.
- **[Mariano-Github/Edge-Drivers-Beta](https://github.com/Mariano-Github/Edge-Drivers-Beta)** — the Lua pattern for manufacturer-specific attribute writes on SmartThings Edge.

Where the two primary sources disagreed, the device settled it: Zigbee2MQTT gives `temp_period` a range of 1–600 s and kkossev's driver 1–10 s. A write of 300 000 ms was accepted and read back, so 1–600 is correct.

## Licence

Apache License 2.0 — see [LICENSE](LICENSE).

Provided as is, with no warranty. This driver writes to a manufacturer-specific Zigbee cluster; that is how the device is meant to be configured, but you run it at your own risk.
