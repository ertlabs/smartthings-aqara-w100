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

The lock is device-local and nothing about it reaches the Zigbee link. Four independent measurements say so:

1. The two attributes suggested as candidates, `0x0277` and `0x0202`, both answer `UNSUPPORTED_ATTRIBUTE`.
2. The `0x00F7` heartbeat bundle carries no tag that moves with the lock.
3. Holding plus and minus to toggle the lock emits **no frame at all** — the device treats the gesture as local input and suppresses the button reports too.
4. Every manufacturer-specific attribute that does exist and is small enough to hold a flag reads identically with the lock on and off:

| Attribute | Lock on | Lock off |
|---|---|---|
| `0x00FF` | empty | empty |
| `0x0009` | 0 | 0 |
| `0x0168` | 0 | 0 |
| `0x016F` | 0 | 0 |
| `0x0170` | 2 | 2 |
| `0x0171` | 4 | 4 |
| `0x0173` | false | false |

So a `switch` capability for the child lock would have nothing to write to, and its state cannot even be displayed. The driver does not offer one. Zigbee2MQTT's W100 definition does not expose a child lock either, which is consistent.

### What is actually on cluster `0xFCC0`

Measured by reading attributes one at a time on a W100 with the older firmware. Values are whatever this device happened to hold; the point of the table is which attributes answer at all.

**Present** — read returned `SUCCESS`:

| Attribute | Type | Value seen | Apparent meaning |
|---|---|---|---|
| `0x0009` | Uint8 | 0 | unknown |
| `0x00F7` | OctetString | TLV bundle | the Xiaomi heartbeat |
| `0x00FF` | OctetString | empty | unknown |
| `0x0165` | Uint8 | 3 | temperature report mode |
| `0x0166` | Int16 | -2000 | low temperature alarm, -20.00 °C |
| `0x0167` | Int16 | 6000 | high temperature alarm, 60.00 °C |
| `0x0168` | Uint8 | 0 | unknown |
| `0x0169` | Uint32 | 1000 | a period, milliseconds |
| `0x016D` | Int16 | 0 | low humidity alarm, 0% |
| `0x016E` | Int16 | 9999 | high humidity alarm, 99.99% |
| `0x016F` | Uint8 | 0 | unknown |
| `0x0170` | Uint8 | 2 | unknown |
| `0x0171` | Uint8 | 4 | unknown |
| `0x0172` | Uint32 | 0 | sensor mode, 0 = internal |
| `0x0173` | Boolean | false | unknown |

`0x0163`, `0x0164`, `0x016B` and `0x016C` are not in the table because the driver writes them; their write responses return `SUCCESS`, so they exist too.

**Absent** — read returned `UNSUPPORTED_ATTRIBUTE`:

`0x000A`, `0x00F0`, `0x0160`, `0x0161`, `0x0174`, `0x0175`, `0x0176`, `0x0177`, `0x0178`, `0x0179`, `0x017A`, `0x017B`, `0x017C`, `0x017D`, `0x017E`, `0x017F`, `0x0180`, `0x0181`, `0x0200`, `0x0201`, `0x0202`, `0x0203`, `0x0204`, `0x0276`, `0x0277`, `0x0278`

A practical note for anyone repeating this: the device drops most of a long burst. Thirty-four reads sent back to back produced twelve answers. Sent in pages of six, 1.2 seconds apart, every single read was answered.

Because of this the driver keeps the burst as short as it can: it configures endpoints 1-3 only, and `refresh` re-sends both the bindings and the reporting configuration so a missed packet can always be retried by hand.

### The secondary display line: frames accepted, screen stays blank

The W100's LCD has a middle line, blank in normal use, which Aqara uses to show a reading from an external sensor. Driving it from a driver was attempted and measured in full. **It does not work on this device**, but the measurements are worth recording because the frame format turned out to be correct.

The mechanism is a framed payload written to manufacturer-specific attribute `0xFFF2` on cluster `0xFCC0`, manufacturer code `0x115F`. Three actions exist:

| Action byte | Purpose | Body length |
|---|---|---|
| `0x02` | link a channel | 47 |
| `0x05` | send a value | 16 |
| `0x04` | unlink a channel | 25 |

Frame header: `AA 71`, then total-length-minus-six, then `0x44`, a counter, then a checksum equal to `(512 - sum of the first five bytes) & 0xFF`. Then the action byte, `0x41` (octet string) and the body length.

The link body is a timestamp (4 bytes, big-endian), a channel marker, the device's own IEEE, a source-sensor IEEE, a channel selector (`00 01 00 55` temperature, `00 02 00 55` humidity), a constant, a UTF-8 label, and a nine-byte tail whose meaning is unknown. The value body is the source IEEE, the channel selector, and the value multiplied by 100 as a big-endian IEEE-754 float32 — 21.5 °C becomes `45 06 60 00`.

Counters are not what you would guess: link frames use `0x13` for temperature and `0x12` for humidity, but **both** value frames use `0x12`.

What was measured:

| Step | Result |
|---|---|
| Link temperature channel only | write `SUCCESS`, `0x0172` unchanged at 0 |
| Link **both** channels | write `SUCCESS`, `0x0172` becomes **2** |
| Value frames, counters `0x12` and `0x13` | all `SUCCESS`, display unchanged |
| Write `0x0172` = 3 directly | `SUCCESS`, read back as 3, display unchanged |
| Unlink both channels, write `0x0172` = 0 | restored, read back as 0 |

Two findings matter beyond the display itself:

- **Both channels must be linked** before the device changes mode. Linking temperature alone is accepted and does nothing.
- **External mode does not hijack the device's own measurement.** With `0x0172` at 2 and an external value of 24.0 °C supplied, the device kept reporting its own sensor — 25.2 °C in the app, 25.2 °C on its own screen. Anything that depends on this device's temperature, such as a heating automation, is unaffected by the mode.

A `SUCCESS` on a `0xFFF2` write means only that the device accepted the octet string. `0xFFF2` is a container; the device acknowledges the ZCL write whether or not it acts on the frame inside. Do not read it as confirmation.

Buttons were verified working after the rollback: all three endpoints reported twice in order.

The device never requested a value on its own, and the display never changed. The firmware here reports `ApplicationVersion 0x29` and does not support `SWBuildID`, so it cannot be compared against the versions where this reportedly works. The frame builders are left in `lumi.lua`, byte-verified but uncalled.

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
