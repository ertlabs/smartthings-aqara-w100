# W100 display lines — what was measured

Notes from getting the W100's two extra display lines working under a SmartThings
Edge driver. Everything here was observed on real hardware; where something was
not observed, it says so.

The frame format and constants come from the Zigbee2MQTT W100 converter. The
contribution here is making them work under Edge, and the measurements of what
the device actually does.

Device under test: `Aqara/lumi.sensor_ht.agl001`, TH-S04D, paired as Zigbee,
older firmware (see *Two thermostat protocols* below).

## Manufacturer cluster

Everything goes through cluster `0xFCC0`, manufacturer code `0x115F`.

Plain attributes, read and written as normal typed attributes:

| Attribute | Type | Meaning |
|---|---|---|
| `0x00F7` | octet | Xiaomi bulk report, arrives unprompted about every 55 min: battery voltage, chip temperature, RSSI, LQI, firmware version |
| `0x0162` | uint32 | sampling period, ms |
| `0x0163` | uint32 | temperature period, ms |
| `0x0164` | uint16 | temperature threshold, hundredths of a degree |
| `0x0165` | uint8 | temperature report mode: 0 off, 1 threshold, 2 period, 3 both |
| `0x016A` | uint32 | humidity period, ms |
| `0x016B` | uint16 | humidity threshold, hundredths of a percent |
| `0x016C` | uint8 | humidity report mode |
| `0x0172` | uint32 | read-only: internal / external sensor state |
| `0x0174` | octet | newer firmware: thermostat subscription TLV |
| `0x0175` | uint16 | newer firmware: setpoint step × 100; also serves as the probe |

The display lines are not attributes. They are framed messages written to
`0xFFF2` as an octet string, with default response disabled.

## Frame envelope

```
header   : AA 71 <len> <type> <counter>
           len = #body + 3
checksum : (-sum(header)) & 0xFF
then     : <checksum> <action> 41 <#body>
then     : <body>
```

`type` is `0x44` for everything below. `action` selects what the frame does.

**The counter must increment.** This is the single thing most likely to go wrong
in a reimplementation. A fixed counter makes the device treat frames as
duplicates and silently drop them. Zigbee2MQTT increments per frame and skips ten
on restart, which implies the device tracks it across reboots.

## Secondary line (the bottom line)

Two steps, and the order matters.

**1. Switch the channel to an external source.** One frame per channel, humidity
first, then temperature:

```
action 0x02 = external, action 0x04 = back to internal

body = <4-byte timestamp, big-endian>
       <channel marker: 0x15 humidity, 0x14 temperature>
       <the W100's own EUI64>
       <8-byte source address>
       <channel select>
       15 0A 01 00 00 01 06
       <UTF-8 label>
       <channel tail>
```

For the internal variant the body ends after the W100's EUI with twelve zero
bytes.

The source address is a fixed Lumi-OUI value, `00 15 8D 00 01 9D 1B 98`. It does
not have to correspond to a real device — the W100 only uses it to tag the
channel.

**2. Push values.** Only meaningful once the channel is external.

```
action 0x05

body = <8-byte source address, same as above>
       00 <01 temperature | 02 humidity> 00 55
       <value × 100, big-endian IEEE-754 float32>
```

So 21.5 °C becomes 2150.0 and goes out as `45 06 60 00`.

Reading `0x0172` back afterwards confirms the switch took.

This does not touch the buttons. They keep reporting normally with the Secondary
line on.

## Thermostat mode (the middle line)

Turning this on also lights the control indicator in the top-left corner of the
display, which is a useful signal: the indicator goes dark the moment the
subscription is torn down.

It costs the buttons. **While thermostat mode is on, the three buttons stop
sending multistate reports entirely.** Four captures on the same unit:

| Capture | Window | Thermostat mode | Button events |
|---|---|---|---|
| 1 | 3 min | on | 0 |
| 2 | 19 s | off | 10 |
| 3 | 8 min | on | 0 |
| 4 | 10 s | off | 7 |

They come back immediately when it is switched off. The device appears to
repurpose the buttons for the thermostat UI rather than disabling them.

### Two thermostat protocols

Zigbee2MQTT picks between them by firmware:

- **newer**: write `0x0175` (step × 100), then `0x0174` (a tagged TLV carrying
  mode, setpoint, fan, limits and masks)
- **older**: a legacy `0xFFF2` frame

Probe by reading `0x0175`. On the unit under test, `0x0175` read, `0x0175` write
and `0x0174` write **all three** returned `UNSUPPORTED_ATTRIBUTE`, so this
firmware takes the legacy path.

## PMTSD, and E02

When the user changes something on the thermostat line, the device is documented
to send its state to the hub as a string of the form `P1_M0_T25.0_S2_D0`
(power, mode, target, fan speed, display) and to wait for the hub to acknowledge
and echo the resulting values. Without that, the display shows `E02`.

**This was never observed.** The device under test never sent PMTSD at all, in
any capture, with the subscription confirmed live by the control indicator.
Three hypotheses were tested and all three were wrong:

1. a stale hub address in the subscription — re-sending the subscription on
   every `doConfigure` and `driverSwitched` changed nothing
2. the wrong protocol — the legacy path is correct for this firmware, confirmed
   by the probe above
3. EUI byte order — reversing it changed nothing

So E02 is unresolved here. The driver answers PMTSD if it ever arrives, but
there has been nothing to answer.

Because the state never arrives, SmartThings thermostat capability tiles stay
permanently empty. They were removed for that reason.

## Edge platform limits worth knowing

These were all hit while building this and cost real time, so they are written
down.

- **An Edge driver cannot reach the internet.** With the `lan` permission
  granted a socket opens, but any hostname fails with `host or service not
  provided, or not known`. DNS resolution is not implemented and sockets are
  restricted to private addresses. Feeding the Secondary line from a weather
  service is therefore impossible from inside a driver.
- **An Edge driver cannot see devices handled by another driver.** It can
  enumerate its own devices and nothing else. This is why feeding the Secondary
  line from a second sensor requires that sensor to be fingerprinted into the
  same driver.
- **Driver permissions are fixed when the driver is created.** Adding `lan`
  to an existing driver fails with `400 BadRequestError: Permissions have been
  modified`. A new driver, with a new package key, is the only way.
- **The auto-generated device presentation puts only the first capability on
  the dashboard card.** A temperature/humidity sensor therefore shows
  temperature alone. To show both, create a device config with two dashboard
  states and reference it from the profile:

  ```yaml
  metadata:
    vid: <presentation id>
    mnmn: SmartThingsCommunity
  ```

  Both states must be `composite: true`, and the second needs its own label
  (`"  {{humidity.value}} {{humidity.unit}}"`, two leading spaces). With
  `composite: false` the app stops being able to open the device at all — it
  reports the device as unreachable until the profile is reverted. Note also
  that `smartthings devices:presentation` can return a stale presentation; the
  device record's own `presentationId` field is the reliable one.
- **Package and preference descriptions are capped at 300 characters.**
- **In the profile YAML, an unquoted `off` is a boolean.** An enumeration option
  keyed `off:` becomes `False:`. Quote it, or key it something else.

## Credits

Frame format, constants and the PMTSD description come from the Zigbee2MQTT
project's W100 support. Thanks to everyone who worked that out.
