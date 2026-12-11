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
local messages = require "st.zigbee.messages"
local zb_const = require "st.zigbee.constants"
local zdo_messages = require "st.zigbee.zdo"
local mgmt_bind_req = require "st.zigbee.zdo.mgmt_bind_request"
local zcl_clusters = require "st.zigbee.zcl.clusters"
local data_types = require "st.zigbee.data_types"
local cluster_base = require "st.zigbee.cluster_base"
local device_management = require "st.zigbee.device_management"

local lumi = require "lumi"

local TemperatureMeasurement = zcl_clusters.TemperatureMeasurement
local RelativeHumidity = zcl_clusters.RelativeHumidity
local PowerConfiguration = zcl_clusters.PowerConfiguration
local Basic = zcl_clusters.Basic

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
end

local function humidity_handler(driver, device, value, zb_rx)
  local raw = value.value
  if raw == nil then return end
  local percent = math.floor(raw / 100 + 0.5)
  dbg(device, string.format("nem: %d%% (ham %d)", percent, raw))
  device:emit_event(capabilities.relativeHumidityMeasurement.humidity(percent))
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
    device.log.info(string.format("  TLV etiket 0x%02X = %s", tag, tostring(v)))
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
      device.log.info(string.format(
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
    device.log.info("pil (standart kume): bos donuyor, yok sayildi")
    return
  end
  -- ZCL bu alani yuzdenin iki kati olarak tanimlar (0-200).
  local percent = math.floor(raw / 2 + 0.5)
  if percent > 100 then percent = 100 end
  device.log.info(string.format(
    "pil (standart kume): %d%% (ham %d)", percent, raw))
  device:emit_event(capabilities.battery.battery(percent))
end

local function battery_voltage_handler(driver, device, value, zb_rx)
  local raw = value.value
  if raw == nil or raw == 0 or raw == 0xFF then return end
  -- 100 mV birimli
  device.log.info(string.format(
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
      device.log.info(string.format("%s = %s %s (ham %s)",
        attr_name, tostring(v / divisor), unit or "", tostring(v)))
    else
      device.log.info(string.format("%s = %s", attr_name, tostring(v)))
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

  device.log.info("baglamalar gonderiliyor: olcum + 0xFCC0 + tus ep 1/2/3")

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

--- Cihazda kalmis termostat abonelıgini (PMTSD) iptal eder.
---
--- Abonelik acikken tuslar normal multistate raporu yerine sifreli yuk
--- gonderiyor, yani hic gorunmuyorlar. Abonelik fabrika sifirlamasini ve
--- Matter'dan Zigbee'ye gecisi atlatiyor, bu yuzden temiz gorunen bir
--- cihazda bile kalmis olabiliyor.
local function clear_thermostat_subscription(device)
  local raw = lumi.eui_bytes(device)
  if raw == nil then
    device.log.warn("EUI okunamadi, PMTSD iptali atlandi")
    return
  end

  -- 11 Ara 2026'da olculdu: SmartThings'in device.zigbee_eui degeri zaten
  -- okunabilir sirada (en anlamli bayt onde), yani Z2M'in ieeeAddr dizesiyle
  -- ayni. Ters cevirmeye gerek yok.
  device.log.info("EUI: " .. lumi.hex(raw))

  local counter = (device:get_field("pmtsd_counter") or 0) + 1
  if counter > 255 then counter = 1 end
  device:set_field("pmtsd_counter", counter, { persist = true })

  local body = lumi.build_legacy_mode_body(raw, false)
  local frame = lumi.build_frame(0x44, counter, 0x04, body)

  device.log.info(string.format(
    "PMTSD iptali gonderiliyor (sayac %d, %d bayt): %s",
    counter, #frame, lumi.hex(frame)))

  device:send(lumi.write_frame(device, frame))
end

--- Cihazin baglama tablosunu okutur (ZDO Mgmt_Bind_req).
---
--- Bind yanitinin "basarili" donmesi, kaydin DOGRU adrese yazildigini
--- kanitlamiyor. Bu istek cihazin gercekte ne tuttugunu gosteriyor: hangi
--- kume, hangi kaynak endpoint, hangi hedef. Tus olaylari gelmiyorsa
--- cevabi burada aramak gerekiyor.
local function dump_binding_table(device)
  device.log.info("hub EUI (bind hedefi): "
    .. lumi.hex(device.driver.environment_info.hub_zigbee_eui))

  local addr_header = messages.AddressHeader(
    zb_const.HUB.ADDR,
    zb_const.HUB.ENDPOINT,
    device:get_short_address(),
    zb_const.ZDO_ENDPOINT,
    zb_const.ZDO_PROFILE_ID,
    mgmt_bind_req.BINDING_TABLE_REQUEST_CLUSTER_ID)

  local body = zdo_messages.ZdoMessageBody({
    zdo_body = mgmt_bind_req.MgmtBindRequest(0),
  })

  device.log.info("baglama tablosu isteniyor")
  device:send(messages.ZigbeeMessageTx({
    address_header = addr_header,
    body = body,
  }))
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
  device.log.info("tus raporlamasi yapilandiriliyor: ep 1/2/3, aralik 0/0")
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

local function info_changed(driver, device, event, args)
  local watched = {
    "tempReportMode", "tempThreshold", "tempPeriod",
    "humiReportMode", "humiThreshold",
  }
  local old = args.old_st_store and args.old_st_store.preferences or {}

  for _, key in ipairs(watched) do
    if old[key] ~= device.preferences[key] then
      apply_lumi_settings(device)
      return
    end
  end
end

local function do_refresh(driver, device)
  -- Baglamalari da tazeliyoruz: tus olaylari gelmiyorsa ilk suphe burasi.
  ensure_bindings(device)
  configure_button_reporting(device)
  device:send(TemperatureMeasurement.attributes.MeasuredValue:read(device))
  device:send(RelativeHumidity.attributes.MeasuredValue:read(device))
  device:send(lumi.read(device, lumi.ATTR.SPECIAL_REPORT))
  device:send(PowerConfiguration.attributes.BatteryPercentageRemaining:read(device))
  device:send(PowerConfiguration.attributes.BatteryVoltage:read(device))

  -- Teshis: termostat modu hangi protokolle yonetiliyor?
  -- 0x0175 cevap veriyorsa firmware yeni (0x0174 ile abonelik),
  -- UNSUPPORTED_ATTRIBUTE donuyorsa eski (PMTSD cercevesi).
  -- Bu mod ACIK oldugunda tuslar sifreli yuk gonderiyor ve gorunmez oluyor.
  device:send(lumi.read(device, lumi.ATTR.HA_PROBE))
  device:send(lumi.read(device, lumi.ATTR.THERMOSTAT_TLV))
  device:send(lumi.read(device, lumi.ATTR.SENSOR_MODE))

  -- Cocuk kilidi icin burada yapilacak bir sey yok: cihazin kendi yerel
  -- islevi, arti ve eksi birlikte basili tutularak acilip kapaniyor.
  -- Bir donem calismiyor gorunmesinin sebebi eksi tusunun kaydedilmemesiydi,
  -- yani kombinasyon hic tamamlanmiyordu. Ayri bir sorun degildi.
  --
  -- Uygulamadan acip kapatmak mumkun degil. 0xFCC0 uzerinde onerilen iki
  -- attribute 11 Aralik 2026'da okundu, ikisi de UNSUPPORTED_ATTRIBUTE
  -- dondu: 0x0277 ve 0x0202. Zigbee2MQTT'nin W100 tanimi da cocuk kilidi
  -- icin bir attribute tanimlamiyor. Kilit yalnizca cihazin icinde yasiyor.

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
    doConfigure = do_configure,
    -- Sucuru degistirildiginde SmartThings doConfigure gondermiyor, sadece
    -- driverSwitched gonderiyor. Ayarlarin o yolda da yazilmasi icin ikisini
    -- de ayni islevle karsiliyoruz.
    driverSwitched = do_configure,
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
      },
    },
  },
}

local driver = ZigbeeDriver("aqara-w100", w100_driver)
driver:run()
