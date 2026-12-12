--- Aqara Climate Sensor W100 (TH-S04D) icin SmartThings Edge surucusu
---
--- Hazir surucularda eksik olan uc seyi getirir:
---   1. Pil yuzdesi  -- Aqara pili standart power kumesinde tutmuyor, kendi
---                      0xFCC0/0x00F7 toplu raporunda TLV olarak gonderiyor.
---   2. Uc tus       -- endpoint 1/2/3, kume 0x0012, attribute 0x0055.
---   3. Bildirim ayarlari -- cihaz standart ZCL reporting yapilandirmasini
---                      dikkate almiyor, kendi 0xFCC0 ayarlarina bakiyor.

local capabilities = require "st.capabilities"
local ZigbeeDriver = require "st.zigbee"
local zcl_clusters = require "st.zigbee.zcl.clusters"
local data_types = require "st.zigbee.data_types"
local cluster_base = require "st.zigbee.cluster_base"
local device_management = require "st.zigbee.device_management"

local lumi = require "lumi"

local TemperatureMeasurement = zcl_clusters.TemperatureMeasurement
local RelativeHumidity = zcl_clusters.RelativeHumidity
local PowerConfiguration = zcl_clusters.PowerConfiguration

local MULTISTATE_INPUT_CLUSTER = 0x0012
local PRESENT_VALUE_ATTR = 0x0055

--- Hubitat surucusunden: endpointNames = ["plus", "center", "minus"]
local BUTTON_COMPONENT = {
  [1] = "button1", -- plus
  [2] = "button2", -- orta
  [3] = "button3", -- minus
}

--- Hubitat surucusunden: actionLookup = {hold: 0, single: 1, double: 2, release: 255}
local BUTTON_ACTION = {
  [0] = capabilities.button.button.held,
  [1] = capabilities.button.button.pushed,
  [2] = capabilities.button.button.double,
  -- 255 (release) bilincli olarak yok sayiliyor: SmartThings'in button
  -- yeteneginde ona karsilik gelen bir deger yok ve her basista ikinci bir
  -- olay uretmek otomasyonlari ikiye katlardi.
}

local SUPPORTED_BUTTON_VALUES = { "pushed", "held", "double" }

-- ---------------------------------------------------------------------------
-- Yardimcilar
-- ---------------------------------------------------------------------------

local function dbg(device, msg)
  if device.preferences == nil or device.preferences.logDebug ~= false then
    device.log.info(msg)
  end
end

--- Negatif sayilarda da dogru calisan, bir ondalik basamaga yuvarlama.
local function round1(x)
  if x >= 0 then
    return math.floor(x * 10 + 0.5) / 10
  end
  return -(math.floor(-x * 10 + 0.5) / 10)
end

local function pref_num(device, name, fallback)
  local v = device.preferences and device.preferences[name]
  return tonumber(v) or fallback
end

-- ---------------------------------------------------------------------------
-- Cihaz tipi
-- ---------------------------------------------------------------------------
-- Bu surucu iki ayri cihaz tipini yonetiyor: W100 ve ona deger besleyen
-- bagli sicaklik/nem sensoru. Ayrimi profilden yapiyoruz; yalnizca W100
-- profilinde button1 bileseni var.

-- Ileri bildirim: asagidaki olcum isleyicileri bu ikisini, tanimlandiklari
-- yerden once cagiriyor. Lua'da yerel bir degisken bildirilmeden once
-- kullanilirsa genel degiskene bakar ve nil cikar; bu yuzden burada
-- bildiriliyorlar, govdeleri asagida atanıyor.
local push_to_w100
local send_external_value

local function is_w100(device)
  local comps = device.profile and device.profile.components
  return comps ~= nil and comps.button1 ~= nil
end

-- ---------------------------------------------------------------------------
-- Olcum isleyicileri
-- ---------------------------------------------------------------------------

local function temperature_handler(driver, device, value, zb_rx)
  local raw = value.value
  -- 0x8000 ZCL'de "gecersiz olcum" demek.
  if raw == nil or raw == 0x8000 then
    dbg(device, "sicaklik: gecersiz olcum, yok sayildi")
    return
  end
  local celsius = round1(raw / 100)
  dbg(device, string.format("sicaklik: %.1f C (ham %d)", celsius, raw))
  device:emit_event(capabilities.temperatureMeasurement.temperature({
    value = celsius,
    unit = "C",
  }))
  if not is_w100(device) then
    push_to_w100(driver, device, "temperature", celsius)
  end
end

local function humidity_handler(driver, device, value, zb_rx)
  local raw = value.value
  if raw == nil then return end
  local percent = math.floor(raw / 100 + 0.5)
  dbg(device, string.format("nem: %d%% (ham %d)", percent, raw))
  device:emit_event(capabilities.relativeHumidityMeasurement.humidity(percent))
  if not is_w100(device) then
    push_to_w100(driver, device, "humidity", percent)
  end
end

-- ---------------------------------------------------------------------------
-- Pil: Xiaomi toplu raporundan
-- ---------------------------------------------------------------------------

local function special_report_handler(driver, device, value, zb_rx)
  local tags = lumi.parse_tlv(value.value)

  -- Hangi etiketin ne tasidigini olcerek ogrenmek icin hepsini kayda
  -- dusuyoruz. Aqara bunu belgelemiyor; tek yol gozlemlemek.
  local keys = {}
  for tag, _ in pairs(tags) do table.insert(keys, tag) end
  table.sort(keys)
  for _, tag in ipairs(keys) do
    local v = tags[tag]
    if type(v) == "string" then v = "<" .. #v .. " bayt>" end
    dbg(device, string.format("  TLV etiket 0x%02X = %s", tag, tostring(v)))
  end

  local mv = tags[lumi.TAG.BATTERY_MV]
  if mv ~= nil then
    local min_mv = pref_num(device, "battMinMv", 2200)
    local max_mv = pref_num(device, "battMaxMv", 3000)
    local percent
    if max_mv <= min_mv then
      percent = 0
    else
      percent = math.floor((mv - min_mv) / (max_mv - min_mv) * 100 + 0.5)
    end
    if percent > 100 then percent = 100 end
    if percent < 0 then percent = 0 end

    dbg(device, string.format("pil: %d mV -> %d%%", mv, percent))
    device:emit_event(capabilities.battery.battery(percent))
  end

  -- Etiket 0x66: kkossev bunu "acaba alternatif pil yuzdesi mi" diye
  -- isaretlemis ama dogrulamamis. Ilk olcumde 100 geldi, yeni pille uyumlu.
  -- Standart pil kumesinden deger gelmediyse bunu kullaniyoruz; geldiyse
  -- oncelik onda, cunku o belgelenmis bir alan.
  if mv == nil and tags[0x66] ~= nil then
    local candidate = tags[0x66]
    if type(candidate) == "number" and candidate >= 0 and candidate <= 100 then
      dbg(device, string.format(
        "pil (TLV 0x66, dogrulanmamis): %d%%", candidate))
      device:emit_event(capabilities.battery.battery(candidate))
    end
  end

  if tags[lumi.TAG.SW_BUILD] ~= nil then
    local build = string.format("0.0.0_%04d", tags[lumi.TAG.SW_BUILD] % 256)
    device:set_field("aqara_version", build, { persist = true })
    dbg(device, "aqara yazilim surumu: " .. build)
  end

  if tags[lumi.TAG.RSSI] ~= nil then
    dbg(device, "rssi: " .. tostring(tags[lumi.TAG.RSSI]))
  end
end

-- ---------------------------------------------------------------------------
-- Pil: standart ZCL kumesi
-- ---------------------------------------------------------------------------
-- Cihazin endpoint 1 listesinde PowerConfiguration kumesi var. Aqara bu
-- kumeyi genelde doldurmaz ama denemeye deger: dolduruyorsa TLV tahmininden
-- cok daha guvenilir.

local function battery_percentage_handler(driver, device, value, zb_rx)
  local raw = value.value
  -- 0xFF = bilinmiyor. 0 ise: bu cihazda olculmus bir deger degil, kume hic
  -- doldurulmuyor demek (11 Ara 2026'da olculdu: hem yuzde hem gerilim 0
  -- donuyor). Bunu "pil bitti" diye yazmak yanlis olur.
  if raw == nil or raw == 0 or raw == 0xFF then
    dbg(device, "pil (standart kume): bos donuyor, yok sayildi")
    return
  end
  -- ZCL bu alani yuzdenin iki kati olarak tanimlar (0-200).
  local percent = math.floor(raw / 2 + 0.5)
  if percent > 100 then percent = 100 end
  dbg(device, string.format(
    "pil (standart kume): %d%% (ham %d)", percent, raw))
  device:emit_event(capabilities.battery.battery(percent))
end

local function battery_voltage_handler(driver, device, value, zb_rx)
  local raw = value.value
  if raw == nil or raw == 0 or raw == 0xFF then return end
  -- 100 mV birimli
  dbg(device, string.format(
    "pil gerilimi (standart kume): %d mV", raw * 100))
end

-- ---------------------------------------------------------------------------
-- Tuslar
-- ---------------------------------------------------------------------------

local function button_handler(driver, device, value, zb_rx)
  local endpoint = zb_rx.address_header.src_endpoint.value
  local component_id = BUTTON_COMPONENT[endpoint]
  local event = BUTTON_ACTION[value.value]

  if component_id == nil then
    device.log.warn("bilinmeyen tus endpoint: " .. tostring(endpoint))
    return
  end
  if event == nil then
    dbg(device, string.format("tus %s: yok sayilan eylem degeri %s",
      component_id, tostring(value.value)))
    return
  end

  local component = device.profile.components[component_id]
  if component == nil then
    device.log.warn("profilde bulunamayan bilesen: " .. component_id)
    return
  end

  dbg(device, string.format("tus %s (endpoint %d) eylem %d",
    component_id, endpoint, value.value))
  device:emit_component_event(component, event({ state_change = true }))
end

-- ---------------------------------------------------------------------------
-- Aqara bildirim ayarlarini cihaza yazma
-- ---------------------------------------------------------------------------

local function apply_lumi_settings(device)
  local mode = pref_num(device, "tempReportMode", 3)
  local threshold = pref_num(device, "tempThreshold", 2) -- 0,1 C adimli
  local period = pref_num(device, "tempPeriod", 300)     -- saniye
  local humi_mode = pref_num(device, "humiReportMode", 1)
  local humi_threshold = pref_num(device, "humiThreshold", 5) -- yuzde

  dbg(device, string.format(
    "aqara ayarlari yaziliyor: mod=%d esik=%.1fC periyot=%ds",
    mode, threshold / 10, period))

  -- Sira onemli: once mod, sonra o modun kullandigi degerler.
  device:send(lumi.write(device, lumi.ATTR.TEMP_REPORT_MODE,
    data_types.Uint8, mode))
  -- Esik yuzde birlik derece ister: 2 (0,2 C) -> 20
  device:send(lumi.write(device, lumi.ATTR.TEMP_THRESHOLD,
    data_types.Uint16, threshold * 10))
  -- Periyot milisaniye ister: 300 sn -> 300000
  device:send(lumi.write(device, lumi.ATTR.TEMP_PERIOD,
    data_types.Uint32, period * 1000))

  device:send(lumi.write(device, lumi.ATTR.HUMI_REPORT_MODE,
    data_types.Uint8, humi_mode))
  device:send(lumi.write(device, lumi.ATTR.HUMI_THRESHOLD,
    data_types.Uint16, humi_threshold * 100))

  -- Yazdigimiz degerleri geri okuyoruz: CLI kaydinda gercekten oturup
  -- oturmadigi gorulsun. Cihaz pilli oldugu icin yanit gecikebilir.
  device:send(lumi.read(device, lumi.ATTR.TEMP_REPORT_MODE))
  device:send(lumi.read(device, lumi.ATTR.TEMP_THRESHOLD))
  device:send(lumi.read(device, lumi.ATTR.TEMP_PERIOD))
end

--- Yazdigimiz ayarlarin geri okunan degerlerini kayda dusurur.
local function config_readback_handler(attr_name, divisor, unit)
  return function(driver, device, value, zb_rx)
    local v = value.value
    if divisor and divisor ~= 1 then
      dbg(device, string.format("%s = %s %s (ham %s)",
        attr_name, tostring(v / divisor), unit or "", tostring(v)))
    else
      dbg(device, string.format("%s = %s", attr_name, tostring(v)))
    end
  end
end

-- ---------------------------------------------------------------------------
-- Yasam dongusu
-- ---------------------------------------------------------------------------

local function device_added(driver, device)
  for _, component_id in pairs(BUTTON_COMPONENT) do
    local component = device.profile.components[component_id]
    if component ~= nil then
      device:emit_component_event(component,
        capabilities.button.supportedButtonValues(SUPPORTED_BUTTON_VALUES,
          { visibility = { displayed = false } }))
      device:emit_component_event(component,
        capabilities.button.numberOfButtons({ value = 1 },
          { visibility = { displayed = false } }))
    end
  end
end

--- Tum baglamalari (binding) kurar. Hem ilk yapilandirmada hem de her
--- refresh'te cagriliyor: baglama idempotent bir islem, tekrari zararsiz,
--- ve boylece eksik kalan bir baglama elle duzeltilebiliyor.
local function ensure_bindings(device)
  local hub_eui = device.driver.environment_info.hub_zigbee_eui

  dbg(device, "baglamalar gonderiliyor: olcum + 0xFCC0 + tus ep 1/2/3")

  device:send(device_management.build_bind_request(
    device, TemperatureMeasurement.ID, hub_eui))
  device:send(device_management.build_bind_request(
    device, RelativeHumidity.ID, hub_eui))

  -- Aqara'nin kendi toplu raporu (pil buradan geliyor)
  device:send(device_management.build_bind_request(
    device, lumi.CLUSTER, hub_eui))

  -- Tuslarin bulundugu endpointler. Endpoint 1 plus, 2 orta, 3 minus.
  -- Dorduncu parametre kaynak endpoint; verilmezse kutuphane cihazin o
  -- kumeyi tasidigi ilk endpointi seciyor, yani 2 ve 3 bos kalir.
  for endpoint = 1, 3 do
    device:send(device_management.build_bind_request(
      device, MULTISTATE_INPUT_CLUSTER, hub_eui, endpoint))
  end
end

--- Tus endpoint'leri icin raporlama yapilandirmasi gonderir.
---
--- Bind TEK BASINA YETMIYOR. Cihaz, genMultistateInput.presentValue icin
--- raporlama yapilandirilmadigi surece tus basislarini hic gondermiyor.
--- Zigbee2MQTT issue #32584'te olculmus degerler:
---   azami aralik 65535 (ZCL varsayilani) -> cihaz hic gondermiyor
---   azami aralik 3600                    -> calisiyor, ama saat basi
---                                           son degeri tekrarliyor
---                                           (hayalet tus olaylari)
---   azami aralik 0                       -> temiz calisiyor
--- Bu yuzden asgari de azami de 0.
local function configure_button_reporting(device)
  dbg(device, "tus raporlamasi yapilandiriliyor: ep 1/2/3, aralik 0/0")
  for endpoint = 1, 3 do
    local message = cluster_base.configure_reporting(
      device,
      data_types.ClusterId(MULTISTATE_INPUT_CLUSTER),
      data_types.AttributeId(PRESENT_VALUE_ATTR),
      data_types.Uint16.ID,
      0,   -- asgari aralik
      0,   -- azami aralik
      0)   -- bildirilecek degisim
    message.address_header.dest_endpoint =
      data_types.validate_or_build_type(endpoint, data_types.Uint8, "dest_endpoint")
    device:send(message)
  end
end

local function do_configure(driver, device)
  -- Bagli sensor bu surucuye ait ama W100 degil: binding, tus raporlamasi
  -- ve lumi ayarlari onda yok. Platformun kendi varsayilanlari yetiyor.
  if not is_w100(device) then
    device.log.info("bagli sensor yapilandirildi")
    device:send(TemperatureMeasurement.attributes.MeasuredValue:read(device))
    device:send(RelativeHumidity.attributes.MeasuredValue:read(device))
    return
  end
  ensure_bindings(device)
  configure_button_reporting(device)

  device:send(TemperatureMeasurement.attributes.MeasuredValue:configure_reporting(
    device, 10, 300, 10))
  device:send(RelativeHumidity.attributes.MeasuredValue:configure_reporting(
    device, 10, 3600, 100))

  -- Asil is: cihazin kendi bildirim ayarlari
  apply_lumi_settings(device)

  -- Ilk degerleri hemen oku
  device:send(TemperatureMeasurement.attributes.MeasuredValue:read(device))
  device:send(RelativeHumidity.attributes.MeasuredValue:read(device))
  device:send(lumi.read(device, lumi.ATTR.SPECIAL_REPORT))
end

--- v2 DENEYSEL: termostat abonelıgini acar/kapatir.
--- ACIKKEN cihazin ekranindaki orta satir goruntuleniyor, ama uc tus
--- normal multistate raporu gondermeyi birakiyor. Ikisi birlikte olmuyor.
-- ---------------------------------------------------------------------------
-- NEDEN BURADA HAVA DURUMU KODU YOK
-- ---------------------------------------------------------------------------
-- Secondary satirini bir hava servisinden beslemek denendi ve olcerek elendi.
-- Surucuye lan izni verilince soket aciliyor, ama istek su hatayla donuyor:
--     host or service not provided, or not known
-- SmartThings bunu bilerek engelliyor: Edge kutuphanelerinde DNS cozumlemesi
-- uygulanmamis ve soketler yalnizca ozel agdaki IP adreslerine baglanabiliyor.
-- Yani bir Edge surucusu internete cikamiyor. Kod hatasi degil, platform siniri.
--
-- Calisan yol: dis sicakligi olcen sensoru de BU surucuye baglamak. Bir surucu
-- baska surucudeki cihazi goremez ama kendi cihazlarini gorur. Asagidaki
-- "bagli sensor" bolumu bunu yapiyor.

--- Bagli sensorun olcumunu, bu surucudeki W100'lerin Secondary satirina
--- yazar. Surucu yalnizca KENDI cihazlarini gorebildigi icin sensorun de bu
--- surucuye bagli olmasi sart; baska surucudeki bir cihaz gorunmez.
function push_to_w100(driver, source, channel, value)
  if source.preferences and source.preferences.linkToW100 == false then
    return
  end
  local sent = 0
  for _, dev in ipairs(driver:get_devices()) do
    if is_w100(dev) then
      local prefs = dev.preferences or {}
      if prefs.secondarySource == "sensor" then
        send_external_value(dev, channel, value)
        sent = sent + 1
      end
    end
  end
  if sent > 0 then
    source.log.info(string.format("bagli sensor -> %d W100: %s %s",
      sent, channel, tostring(value)))
  end
end

--- Hedef sicaklik adimi. Z2M varsayilani 0,5 derece.
local SETPOINT_STEP = 0.5

--- Cihazda tuttugumuz PMTSD durumundan TLV icin okunabilir hal uretir.
local function thermostat_view(device)
  local p = device:get_field("pmtsd_p") or 1
  local m = device:get_field("pmtsd_m") or 0
  local s = device:get_field("pmtsd_s") or 0
  return {
    mode     = (p == 1) and "off" or (lumi.PMTSD_MODES[m + 1] or "auto"),
    setpoint = device:get_field("pmtsd_t") or 15,
    fan      = lumi.PMTSD_FAN[s + 1] or "auto",
    min      = 5,
    max      = 30,
  }
end

--- Eski (legacy) abonelık cercevesi. Yeni firmware'de yalnizca ESKI
--- abonelıgi temizlemek icin kullaniyoruz.
local function send_legacy_mode(device, on)
  local frame = lumi.thermostat_mode_frame(device, on)
  if frame == nil then
    device.log.warn("legacy cerceve olusturulamadi (EUI yok)")
    return
  end
  device.log.info(string.format("legacy termostat modu %s",
    on and "ACILIYOR" or "KAPANIYOR"))
  device:send(lumi.write_frame(device, frame))
end

--- Termostat abonelıgi. Z2M yeni firmware'de legacy cerceveyi DEGIL,
--- 0x0175 + 0x0174 yazmalarini kullaniyor; E02'nin sebebi buydu.
--- 12 Aralik 2026 olcumu: BU cihazda 0x0174 ve 0x0175 desteklenmiyor,
--- ucunde de UNSUPPORTED_ATTRIBUTE dondu. Yani firmware eski ve legacy
--- yol dogru olan. Yeni firmware yolunu yine de tutuyoruz, cunku OTA
--- sonrasi degisebilir; ama varsayilan legacy.
local function ha_supported(device)
  return device:get_field("ha_supported") == true
end

local function apply_thermostat_mode(device, on)
  local ha = ha_supported(device)

  if on then
    if ha then
      local st = thermostat_view(device)
      local tlv = lumi.thermostat_tlv(st)
      device.log.info(string.format(
        "termostat abonelıgi (yeni firmware): mod %s, hedef %.1f, fan %s, TLV: %s",
        st.mode, st.setpoint, st.fan, lumi.hex(tlv)))
      device:send(lumi.write(device, lumi.ATTR.HA_PROBE,
        data_types.Uint16, math.floor(SETPOINT_STEP * 100 + 0.5)))
      device:send(lumi.write(device, lumi.ATTR.THERMOSTAT_TLV,
        data_types.OctetString, tlv))
    else
      send_legacy_mode(device, true)
    end
  else
    send_legacy_mode(device, false)
    if ha then
      device:send(lumi.write(device, lumi.ATTR.THERMOSTAT_TLV,
        data_types.OctetString, lumi.thermostat_unsubscribe_tlv()))
    end
  end

  -- Yoklama. Cevap gelirse handler ha_supported'i isaretliyor; cihaz
  -- desteklemiyorsa UNSUPPORTED_ATTRIBUTE donuyor ve handler hic calismiyor.
  device:send(lumi.read(device, lumi.ATTR.HA_PROBE))
end

--- v2 DENEYSEL: ekranin EN ALTINDAKI "Secondary" satirini acar/kapatir.
--- Ortadaki termostat satirindan ayri bir ozellik; tuslara mal olmuyor.
local function apply_sensor_mode(device, external)
  local frames = lumi.sensor_frames(device, external)
  if frames == nil then
    device.log.warn("harici sensor: cerceve olusturulamadi (EUI yok)")
    return
  end
  device.log.info(string.format("harici sensor %s, %d cerceve",
    external and "ACILIYOR" or "KAPANIYOR", #frames))
  for i = 1, #frames do
    device.log.info(string.format("  cerceve %d: %s", i, lumi.hex(frames[i])))
    device:send(lumi.write_frame(device, frames[i]))
  end
  -- Sonucu okuyalim: 0x0172 salt okunur durum, harici aktifse degisiyor.
  device:send(lumi.read(device, lumi.ATTR.SENSOR_MODE))
end

--- v2 DENEYSEL: Secondary satirinda gosterilecek degeri gonderir.
function send_external_value(device, channel, value)
  local frame = lumi.external_value_frame(device, channel, value)
  if frame == nil then
    device.log.warn("harici deger: cerceve olusturulamadi")
    return
  end
  device.log.info(string.format("harici %s %.1f gonderiliyor, cerceve: %s",
    channel, value, lumi.hex(frame)))
  device:send(lumi.write_frame(device, frame))
end

--- Secondary satiri yeni acildiginda bos kaliyordu: oraya ancak bagli
--- sensor BIR SONRAKI raporunu gonderdiginde yaziyorduk. Uyuyan bir
--- sensorde bu yarim saati bulabiliyor (12 Aralik 2026 olcumu: surucu
--- yeniden kuruldu, satir 03:00 boyunca bos kaldi, ancak sensor elle
--- isitilinca doldu). Burada son bilinen degerleri hemen gonderiyoruz.
local function seed_from_linked_sensors(driver, device)
  if driver == nil then return end
  for _, src in ipairs(driver:get_devices()) do
    if not is_w100(src) and (src.preferences or {}).linkToW100 ~= false then
      local t = src:get_latest_state("main",
        capabilities.temperatureMeasurement.ID,
        capabilities.temperatureMeasurement.temperature.NAME)
      local h = src:get_latest_state("main",
        capabilities.relativeHumidityMeasurement.ID,
        capabilities.relativeHumidityMeasurement.humidity.NAME)
      if type(t) == "table" then t = t.value end
      if type(h) == "table" then h = h.value end
      if t ~= nil or h ~= nil then
        device.log.info("Secondary satiri son bilinen degerlerle dolduruluyor")
      end
      if t ~= nil then send_external_value(device, "temperature", t) end
      if h ~= nil then send_external_value(device, "humidity", h) end
      return
    end
  end
end

-- ---------------------------------------------------------------------------
-- PMTSD: cihazin termostat arayuzu
-- ---------------------------------------------------------------------------
-- Termostat modu acikken tuslar bu arayuzu suruyor. Kullanici bir seyi
-- degistirdiginde cihaz degeri gonderiyor ve hub'dan cevap bekliyor.
-- Cevap gelmezse ekranda E02 cikiyor (Z2M kaynagindaki yorum: "Without
-- acknowledgement and sending back the resulting values, the W100 blocks").
--
-- Bu bolum yalnizca cihaza CEVAP veriyor. SmartThings tarafinda termostat
-- yetenegi (mod / fan / sicaklik kutulari) YOK: cihaz PMTSD'yi hic
-- gondermedigi icin kutular bos kaliyordu, olcerek kaldirildi.

local PMTSD_KEYS = { "p", "m", "t", "s", "d" }

local function pmtsd_state(device)
  return {
    p = device:get_field("pmtsd_p") or 1,  -- 1 = kapali
    m = device:get_field("pmtsd_m") or 0,  -- 0 = cool
    t = device:get_field("pmtsd_t") or 24,
    s = device:get_field("pmtsd_s") or 0,  -- 0 = auto
    d = device:get_field("pmtsd_d") or 0,
  }
end

local function store_pmtsd(device, pm)
  for _, k in ipairs(PMTSD_KEYS) do
    device:set_field("pmtsd_" .. k, pm[k], { persist = true })
  end
end

--- Cihaza gecerli degerleri geri yazar. E02'yi onleyen sey bu.
local function send_pmtsd(device, pm, ack_counter)
  if ack_counter ~= nil then
    device:send(lumi.write_frame(device, lumi.pmtsd_ack_frame(ack_counter)))
  end
  local frame, data = lumi.pmtsd_frame(device, pm)
  device.log.info("PMTSD cevap: " .. data)
  device:send(lumi.write_frame(device, frame))
end

--- 0x0175 yalnizca YENI firmware'de okunabiliyor. Cevap gelmesi tek
--- basina yeterli isaret; eski firmware UNSUPPORTED_ATTRIBUTE donuyor ve
--- bu islev hic cagrilmiyor.
local function ha_probe_handler(driver, device, value, zb_rx)
  if device:get_field("ha_supported") ~= true then
    device.log.info("0x0175 okunabildi: firmware YENI, HA yoluna geciliyor")
    device:set_field("ha_supported", true, { persist = true })
  end
end

local function pmtsd_handler(driver, device, value, zb_rx)
  local parsed = lumi.parse_pmtsd(value.value)
  if parsed == nil then
    dbg(device, "0xFFF2 geldi ama PMTSD imi yok: " .. lumi.hex(value.value))
    return
  end

  local pm = pmtsd_state(device)
  if parsed.request then
    device.log.info("PMTSD: cihaz durum soruyor")
  else
    device.log.info("PMTSD cihazdan: " .. (parsed.raw or ""))
    for _, k in ipairs(PMTSD_KEYS) do
      if parsed.fields[k] ~= nil then pm[k] = parsed.fields[k] end
    end
    store_pmtsd(device, pm)
  end
  send_pmtsd(device, pm, parsed.ack_counter)
end

--- Surucu guncellenince ya da degistirilince abonelikleri yeniden kurar.
--- Gerekli, cunku abonelik cihazin icinde duruyor ve icinde hub'in adresi
--- var. Surucu degisince infoChanged tetiklenmiyor, tercih degismedigi icin
--- de yeniden gonderilmiyordu; cihaz eski (ve bir donem hatali) adresle
--- kalmis oluyordu. Z2M de configure adiminda ayni seyi yapiyor.
local function do_configure_and_restore(driver, device)
  do_configure(driver, device)
  if not is_w100(device) then return end
  local prefs = device.preferences or {}
  if prefs.secondarySource == "sensor" then
    device.log.info("abonelik yenileniyor: bagli sensor")
    apply_sensor_mode(device, true)
    seed_from_linked_sensors(driver, device)
  end
  if prefs.thermostatMode == true then
    device.log.info("abonelik yenileniyor: termostat modu")
    apply_thermostat_mode(device, true)
  end
end

local function info_changed(driver, device, event, args)
  if not is_w100(device) then return end
  local old = args.old_st_store and args.old_st_store.preferences or {}
  local prefs = device.preferences or {}

  -- v2 DENEYSEL: once abonelık, sonra deger. Sirasi onemli; Z2M de
  -- sensor external degilken deger komutlarini hic gondermiyor.
  if old.secondarySource ~= prefs.secondarySource then
    apply_sensor_mode(device, prefs.secondarySource == "sensor")
    if prefs.secondarySource == "sensor" then
      seed_from_linked_sensors(driver, device)
    end
  end

  -- Ayri ozellik: ortadaki termostat satiri. ACIKKEN tuslar susuyor.
  if old.thermostatMode ~= prefs.thermostatMode then
    apply_thermostat_mode(device, prefs.thermostatMode == true)
  end

  local watched = {
    "tempReportMode", "tempThreshold", "tempPeriod",
    "humiReportMode", "humiThreshold",
  }

  for _, key in ipairs(watched) do
    if old[key] ~= prefs[key] then
      apply_lumi_settings(device)
      return
    end
  end
end

local function do_refresh(driver, device)
  if not is_w100(device) then
    device:send(TemperatureMeasurement.attributes.MeasuredValue:read(device))
    device:send(RelativeHumidity.attributes.MeasuredValue:read(device))
    return
  end
  -- Baglamalari da tazeliyoruz: tus olaylari gelmiyorsa ilk suphe burasi.
  ensure_bindings(device)
  configure_button_reporting(device)
  device:send(TemperatureMeasurement.attributes.MeasuredValue:read(device))
  device:send(RelativeHumidity.attributes.MeasuredValue:read(device))
  device:send(lumi.read(device, lumi.ATTR.SPECIAL_REPORT))
  device:send(PowerConfiguration.attributes.BatteryPercentageRemaining:read(device))
  device:send(PowerConfiguration.attributes.BatteryVoltage:read(device))

  -- Teshis okumalari yalnizca ayrintili kayit acikken. Uclunun de yanitini
  -- isleyen bir handler yok, sadece ham kayda dusuyorlar; pilli bir cihazi
  -- her refresh'te bunun icin uyandirmanin anlami yok.
  -- 0x0175 cevap veriyorsa firmware yeni, UNSUPPORTED_ATTRIBUTE donuyorsa eski.
  if device.preferences and device.preferences.logDebug == true then
    device:send(lumi.read(device, lumi.ATTR.HA_PROBE))
    device:send(lumi.read(device, lumi.ATTR.THERMOSTAT_TLV))
    device:send(lumi.read(device, lumi.ATTR.SENSOR_MODE))
  end

  -- Cocuk kilidi burada yok, cunku cihazin disina cikmiyor: arti ve eksi
  -- birlikte basili tutularak acilip kapaniyor, uygulamadan okunamiyor.
  -- Onerilen iki attribute da UNSUPPORTED_ATTRIBUTE donuyor.

  -- Refresh ayni zamanda "ayarlari yeniden yaz" dugmesi gorevi goruyor.
  -- Pilli cihaz ilk yazmayi kacirmis olabilir; bu her zaman elle tekrar
  -- denemeye imkan verir.
  apply_lumi_settings(device)
end

-- ---------------------------------------------------------------------------
-- Surucu
-- ---------------------------------------------------------------------------

local w100_driver = {
  supported_capabilities = {
    capabilities.temperatureMeasurement,
    capabilities.relativeHumidityMeasurement,
    capabilities.battery,
    capabilities.button,
    capabilities.refresh,
  },

  -- Zigbee kutuphanesinin "health check" ozelligi kullanimdan kaldiriliyor;
  -- kapatinca her acilista gelen uyari da kayboluyor.
  health_check = false,

  lifecycle_handlers = {
    added = device_added,
    doConfigure = do_configure_and_restore,
    -- Sucuru degistirildiginde SmartThings doConfigure gondermiyor, sadece
    -- driverSwitched gonderiyor. Ayarlarin o yolda da yazilmasi icin ikisini
    -- de ayni islevle karsiliyoruz.
    driverSwitched = do_configure_and_restore,
    infoChanged = info_changed,
  },

  capability_handlers = {
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = do_refresh,
    },
  },

  zigbee_handlers = {
    attr = {
      [TemperatureMeasurement.ID] = {
        [TemperatureMeasurement.attributes.MeasuredValue.ID] = temperature_handler,
      },
      [RelativeHumidity.ID] = {
        [RelativeHumidity.attributes.MeasuredValue.ID] = humidity_handler,
      },
      [PowerConfiguration.ID] = {
        [PowerConfiguration.attributes.BatteryPercentageRemaining.ID] =
          battery_percentage_handler,
        [PowerConfiguration.attributes.BatteryVoltage.ID] =
          battery_voltage_handler,
      },
      [MULTISTATE_INPUT_CLUSTER] = {
        [PRESENT_VALUE_ATTR] = button_handler,
      },
      [lumi.CLUSTER] = {
        [lumi.ATTR.SPECIAL_REPORT] = special_report_handler,
        [lumi.ATTR.TEMP_REPORT_MODE] =
          config_readback_handler("temp_report_mode"),
        [lumi.ATTR.TEMP_THRESHOLD] =
          config_readback_handler("temp_threshold", 100, "C"),
        [lumi.ATTR.TEMP_PERIOD] =
          config_readback_handler("temp_period", 1000, "sn"),
        [lumi.ATTR.LUMI_FRAME] = pmtsd_handler,
        [lumi.ATTR.HA_PROBE] = ha_probe_handler,
      },
    },
  },
}

local driver = ZigbeeDriver("aqara-w100", w100_driver)
driver:run()
