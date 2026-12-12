--- Aqara / LUMI ureticiye ozel Zigbee kumesi (0xFCC0) yardimcilari
---
--- Attribute numaralari iki bagimsiz kaynaktan dogrulandi:
---   * Zigbee2MQTT  zigbee-herdsman-converters/src/devices/lumi.ts (satir 6184+)
---   * Hubitat      kkossev/Aqara_Climate_Sensor_W100 v1.2.2 (satir 170-176)
--- Uretici kodu 0x115F: zigbee-herdsman-converters/src/lib/lumi.ts satir 2092.

local data_types = require "st.zigbee.data_types"
local cluster_base = require "st.zigbee.cluster_base"

local lumi = {}

lumi.CLUSTER = 0xFCC0
lumi.MFG_CODE = 0x115F

lumi.ATTR = {
  -- 0x00F7: Xiaomi'ye ozel toplu rapor. 55 dakikada bir kendiliginden gelir ve
  -- icinde pil gerilimi, cip sicakligi, RSSI, LQI, yazilim surumu bulunur.
  SPECIAL_REPORT   = 0x00F7,

  SAMPLING_PERIOD  = 0x0162, -- uint32, milisaniye (cihaz kendi sensorunu okuma sikligi)
  TEMP_PERIOD      = 0x0163, -- uint32, milisaniye
  TEMP_THRESHOLD   = 0x0164, -- uint16, yuzde birlik derece
  TEMP_REPORT_MODE = 0x0165, -- uint8,  0=kapali 1=esik 2=periyot 3=esik+periyot
  HUMI_PERIOD      = 0x016A, -- uint32, milisaniye
  HUMI_THRESHOLD   = 0x016B, -- uint16, yuzde birlik yuzde
  HUMI_REPORT_MODE = 0x016C, -- uint8

  -- Termostat modu. Mod ACIKKEN tuslar normal multistate raporu yerine
  -- sifreli yuk gonderiyor, yani SmartThings tarafindan gorunmez oluyorlar.
  -- Tuslarin calismasi icin bu modun KAPALI olmasi gerekiyor. Mod yalnizca
  -- Aqara uygulamasindan kurulup kaldiriliyor.
  SENSOR_MODE      = 0x0172, -- uint32, salt okunur: ic/dis sensor
  THERMOSTAT_TLV   = 0x0174, -- octet string, yeni firmware: abonelik TLV'si
  HA_PROBE         = 0x0175, -- yoklama: desteklenmiyorsa firmware eski

  -- Ham cerceve kanali. Termostat abonelıgi ve harici sensor degerleri
  -- bu niteligin uzerinden octet string olarak gidiyor.
  LUMI_FRAME       = 0xFFF2,
}

--- Ureticiye ozel cerceve bitini ve uretici kodunu mesaja isler.
local function make_mfg_specific(message)
  message.body.zcl_header.frame_ctrl:set_mfg_specific()
  message.body.zcl_header.mfg_code =
    data_types.validate_or_build_type(lumi.MFG_CODE, data_types.Uint16, "mfg_code")
  return message
end

--- 0xFCC0 kumesine ureticiye ozel attribute yazar.
--- @param dt data_types tipi, orn. data_types.Uint32
function lumi.write(device, attr_id, dt, value)
  local data = data_types.validate_or_build_type(value, dt)
  return make_mfg_specific(cluster_base.write_attribute(
    device,
    data_types.ClusterId(lumi.CLUSTER),
    data_types.AttributeId(attr_id),
    data))
end

--- 0xFCC0 kumesinden ureticiye ozel attribute okur.
function lumi.read(device, attr_id)
  return make_mfg_specific(cluster_base.read_attribute(
    device,
    data_types.ClusterId(lumi.CLUSTER),
    data_types.AttributeId(attr_id)))
end

-- ---------------------------------------------------------------------------
-- Xiaomi TLV cozumlemesi
-- ---------------------------------------------------------------------------
-- 0x00F7 bir octet string tasir. Icerigi su ucluleri sirayla barindirir:
--     etiket (1 bayt) | ZCL veri tipi (1 bayt) | deger (tipe gore n bayt)
-- Sayisal degerler little-endian.

local TYPE_LEN = {
  [0x08] = 1, [0x10] = 1, [0x18] = 1, [0x20] = 1, [0x28] = 1, [0x30] = 1,
  [0x09] = 2, [0x19] = 2, [0x21] = 2, [0x29] = 2, [0x31] = 2, [0x38] = 2,
  [0x0a] = 3, [0x22] = 3, [0x2a] = 3,
  [0x0b] = 4, [0x23] = 4, [0x2b] = 4, [0x39] = 4,
  [0x24] = 5, [0x2c] = 5,
  [0x25] = 6, [0x2d] = 6,
  [0x26] = 7, [0x2e] = 7,
  [0x27] = 8, [0x2f] = 8, [0x3a] = 8,
}

lumi.TAG = {
  BATTERY_MV   = 0x01,
  CHIP_TEMP    = 0x03,
  RSSI         = 0x05,
  LQI          = 0x06,
  SW_BUILD     = 0x08,
}

--- Ham bayt dizesini etiket -> deger tablosuna cevirir.
--- Bilinmeyen bir veri tipiyle karsilasirsa uzunlugu bilemeyecegi icin
--- o noktada durur ve o ana kadar cozdugunu dondurur.
function lumi.parse_tlv(bytes)
  local tags = {}
  if type(bytes) ~= "string" then return tags end

  local i, n = 1, #bytes
  while i + 1 <= n do
    local tag = string.byte(bytes, i)
    local dt = string.byte(bytes, i + 1)
    i = i + 2

    if dt == 0x41 or dt == 0x42 then
      -- octet string / character string: uzunluk onde
      if i > n then break end
      local len = string.byte(bytes, i)
      i = i + 1
      if i + len - 1 > n then break end
      tags[tag] = string.sub(bytes, i, i + len - 1)
      i = i + len
    else
      local len = TYPE_LEN[dt]
      if len == nil then break end
      if i + len - 1 > n then break end
      local v = 0
      for k = len - 1, 0, -1 do
        v = v * 256 + string.byte(bytes, i + k)
      end
      tags[tag] = v
      i = i + len
    end
  end

  return tags
end

-- ---------------------------------------------------------------------------
-- Ham cerceve katmani (0xFFF2) -- v2 deneysel
-- ---------------------------------------------------------------------------
-- Bu bolum Zigbee2MQTT'nin lumi.ts dosyasindaki W100 islemlerinden turetildi
-- (w100WriteFrame, w100WriteLegacyMode, w100WriteExternal). Depodaki v1
-- surumunde yer alan zha-device-handlers tureviyle ayni sey DEGIL: orada
-- kanal basina baglama cerceveleri vardi ve ekran hic yanmadi.
--
-- Cerceve duzeni:
--   baslik   = [0xAA, 0x71, #govde + 3, tip, sayac]
--   saglama  = (-toplam(baslik)) & 0xFF
--   tam veri = baslik + [saglama, eylem, 0x41, #govde] + govde
--   tip her zaman 0x44.

local function byte_string(t)
  local parts = {}
  for i = 1, #t do parts[i] = string.char(t[i] % 256) end
  return table.concat(parts)
end

function lumi.hex(s)
  if type(s) ~= "string" then return "<yok>" end
  local out = {}
  for i = 1, #s do out[i] = string.format("%02X", string.byte(s, i)) end
  return table.concat(out)
end

--- Cihazin EUI'si, Z2M'in ieeeAddr sirasinda (en anlamli bayt onde).
--- 12 Aralik 2026'da olculdu: device.zigbee_eui ZATEN bu sirada geliyor.
--- Ilk denemede ters cevrilmisti ve cerceveye cihazin adresi TERSTEN
--- gitti; cihaz cerceveyi sessizce dusurdu. Cevirmiyoruz.
function lumi.eui_bytes(device)
  local raw = device.zigbee_eui
  if type(raw) ~= "string" or #raw ~= 8 then return nil end
  return raw
end

function lumi.build_frame(frame_type, counter, action, body)
  local header = { 0xAA, 0x71, #body + 3, frame_type, counter }
  local sum = 0
  for i = 1, #header do sum = sum + header[i] end
  local checksum = (-sum) % 256
  return byte_string(header)
    .. byte_string({ checksum, action, 0x41, #body })
    .. body
end

-- Z2M her cerceveyi artan bir sayacla gonderiyor ve sayaci yeniden
-- baslatmada 10 atliyor; cihazin sayaci izledigi anlamina geliyor. v1'de
-- sabit sayac kullaniliyordu, cerceveler yinelenmis sayilmis olabilir.
local function next_counter(device)
  local n = (device:get_field("lumi_counter") or 0) + 1
  if n > 255 then n = 1 end
  device:set_field("lumi_counter", n, { persist = true })
  return n
end

--- Termostat abonelıgi. ACIKKEN cihazin orta satiri goruntuleniyor, ama
--- uc tus normal multistate raporu gondermeyi birakiyor.
--- Yuk ve sabitler Z2M'in w100WriteLegacyMode islevinden alindi.
local HUB_MAC = "\x54\xEF\x44\x80\x71\x1A"
local SUBSCRIBE_BLOB =
  "\x08\x00\x08\x44\x15\x0A\x01\x09\xE7\xA9\xBA\xE8\xB0\x83\xE5\x8A\x9F" ..
  "\x00\x00\x00\x00\x00\x01\x01\x2A\x40"

function lumi.thermostat_mode_frame(device, on)
  local eui = lumi.eui_bytes(device)
  if eui == nil then return nil end
  local body = byte_string({ 0x68, 0x91,
    math.random(0, 255), math.random(0, 255), 0x18 }) .. eui
  if on then
    body = body .. "\x00\x00" .. HUB_MAC .. SUBSCRIBE_BLOB
  else
    body = body .. string.rep("\0", 12)
  end
  return lumi.build_frame(0x44, next_counter(device), on and 0x02 or 0x04, body)
end

-- ---------------------------------------------------------------------------
-- Harici sensor: ekranin EN ALTINDAKI "Secondary" satiri
-- ---------------------------------------------------------------------------
-- Bu, ortadaki termostat satirindan AYRI bir ozellik. Z2M'de "sensor"
-- (internal/external) olarak gecer ve korumasi thermostat_mode degil,
-- sensor == "external". Yani Secondary satiri tuslara mal OLMUYOR.
--
-- Abone etme: her kanal icin bir cerceve, eylem 0x02, govde 47 bayt:
--   zaman(4) + im(1) + cihaz EUI(8) + kaynak EUI(8) + kanal(4)
--   + sabit(7) + etiket(6) + kuyruk(9)
-- Birakma: eylem 0x04, govde 25 bayt: zaman(4) + im(1) + EUI(8) + sifir(12)
--
-- Z2M ikisini de HER ZAMAN birlikte gonderiyor, once nem sonra sicaklik,
-- ve her cerceveye ayri artan sayac veriyor.

-- Kaynak sensorun kimligi. Gercek bir cihaza karsilik gelmesi gerekmiyor;
-- cihaz bunu sadece kanal kimligi olarak tutuyor.
local FICTIVE_SENSOR = "\x00\x15\x8D\x00\x01\x9D\x1B\x98"
local LINK_CONST = "\x15\x0A\x01\x00\x00\x01\x06"

lumi.CHANNEL = {
  humidity = {
    marker = 0x15,
    select = "\x00\x02\x00\x55",
    label  = "\xE6\xB9\xBF\xE5\xBA\xA6", -- UTF-8 "nem"
    tail   = "\x00\x00\x00\x00\x00\x01\x02\x08\x65",
  },
  temperature = {
    marker = 0x14,
    select = "\x00\x01\x00\x55",
    label  = "\xE6\xB8\xA9\xE5\xBA\xA6", -- UTF-8 "sicaklik"
    tail   = "\x00\x00\x00\x00\x00\x01\x02\x07\x63",
  },
}

-- Z2M'in sirasi: once nem (0x15), sonra sicaklik (0x14).
local CHANNEL_ORDER = { "humidity", "temperature" }

local function time_bytes()
  return string.pack(">I4", os.time() & 0xFFFFFFFF)
end

--- Secondary satirini acan/kapatan cerceveleri sirayla dondurur.
function lumi.sensor_frames(device, external)
  local eui = lumi.eui_bytes(device)
  if eui == nil then return nil end
  local ts = time_bytes()
  local frames = {}
  for _, name in ipairs(CHANNEL_ORDER) do
    local ch = lumi.CHANNEL[name]
    local body
    if external then
      body = ts .. string.char(ch.marker) .. eui .. FICTIVE_SENSOR
        .. ch.select .. LINK_CONST .. ch.label .. ch.tail
    else
      body = ts .. string.char(ch.marker) .. eui .. string.rep("\0", 12)
    end
    frames[#frames + 1] = lumi.build_frame(0x44, next_counter(device),
      external and 0x02 or 0x04, body)
  end
  return frames
end

--- Harici sensor degeri. Yalnizca sensor EXTERNAL iken anlamli
--- (termostat moduyla ilgisi yok).
--- Deger yuz katiyla, big-endian IEEE-754 float32 olarak gidiyor:
--- 21,5 derece -> 2150 -> 0x45066000.
local CHANNEL_SELECT = { temperature = 0x01, humidity = 0x02 }

function lumi.external_value_frame(device, channel, value)
  local sel = CHANNEL_SELECT[channel]
  if sel == nil or type(value) ~= "number" then return nil end
  local body = FICTIVE_SENSOR .. byte_string({ 0x00, sel, 0x00, 0x55 })
    .. string.pack(">f", math.floor(value * 100 + 0.5))
  return lumi.build_frame(0x44, next_counter(device), 0x05, body)
end

-- ---------------------------------------------------------------------------
-- Termostat abonelıgi, YENI firmware yolu (0x0174 / 0x0175)
-- ---------------------------------------------------------------------------
-- Z2M'de iki ayri protokol var ve secim firmware'e gore yapiliyor:
--     const ha = await w100DetectHa(entity);
--     if (ha && on) await w100Subscribe(...);      // yeni
--     else          await w100WriteLegacyMode(...); // eski
--
-- Eski yol (yukaridaki thermostat_mode_frame) ekrani aciyor ama yeni
-- firmware'de PMTSD abonelıgini kurmuyor. Cihazin konusacak kimsesi
-- olmadigi icin ayar onaylandiginda E02 cikiyor.
--
-- Yeni yol iki yazma:
--   0x0175  uint16   adim * 100
--   0x0174  octet    etiketli TLV: mod, hedef, fan, sinirlar, maskeler
--
-- Yoklama: 0x0175 okunabiliyorsa firmware yeni. Desteklenmiyorsa cihaz
-- UNSUPPORTED_ATTRIBUTE donuyor.

-- DIKKAT: bu tablolar PMTSD'dekilerle AYNI DEGIL. PMTSD mod dizini
-- kullaniyor (0 cool, 1 heat, 2 auto); TLV ise asagidaki degerleri.
lumi.TLV_MODES = { off = 0, auto = 1, cool = 3, heat = 4 }
lumi.TLV_FAN   = { low = 1, medium = 2, high = 3, auto = 5 }

local DT_ENUM8   = 0x30
local DT_INT16   = 0x29
local DT_BITMAP8 = 0x18
local DT_BOOLEAN = 0x10

local function tlv_enum(tag, v)
  return string.char(tag, DT_ENUM8, v % 256)
end

local function tlv_temp(tag, v)
  local raw = math.floor(v * 100 + 0.5)
  if raw < 0 then raw = raw + 0x10000 end
  return string.char(tag, DT_INT16, raw & 0xFF, (raw >> 8) & 0xFF)
end

local function tlv_bitmap(tag, v)
  return string.char(tag, DT_BITMAP8, v % 256)
end

local function bits(names, lookup)
  local b = 0
  for _, n in ipairs(names) do
    local v = lookup[n]
    if v ~= nil then b = b | (1 << v) end
  end
  return b
end

--- Abonelık TLV'si. Etiket sirasi Z2M'deki ile birebir ayni.
function lumi.thermostat_tlv(st)
  st = st or {}
  local min = st.min or 5
  local max = st.max or 30
  return tlv_enum(1, lumi.TLV_MODES[st.mode or "off"] or 0)
    .. tlv_temp(2, st.setpoint or 15)
    .. tlv_enum(3, lumi.TLV_FAN[st.fan or "auto"] or 5)
    .. tlv_temp(4, min)
    .. tlv_temp(5, max)
    .. tlv_temp(6, min)
    .. tlv_temp(7, max)
    .. tlv_bitmap(8, bits({ "off", "heat", "cool", "auto" }, lumi.TLV_MODES))
    .. tlv_bitmap(9, bits({ "auto", "low", "medium", "high" }, lumi.TLV_FAN))
end

--- Gecerli etiket icermeyen veri abonelıgi kaldiriyor.
function lumi.thermostat_unsubscribe_tlv()
  return string.char(0x00, DT_BOOLEAN, 0x00)
end

-- ---------------------------------------------------------------------------
-- PMTSD: cihazin termostat arayuzu
-- ---------------------------------------------------------------------------
-- Termostat modu acikken tuslar cihazin kendi arayuzunu suruyor. Kullanici
-- bir seyi degistirince W100 0xFFF2 uzerinden ASCII bir metin gonderiyor:
--     P1_M0_T25.0_S2_D0
--   P  1 = kapali, 0 = acik
--   M  mod dizini: 0 cool, 1 heat, 2 auto
--   T  hedef sicaklik
--   S  fan dizini: 0 auto, 1 low, 2 medium, 3 high
--   D  kullanilmiyor
--
-- Metin, 08 00 08 44 iminden sonra bir uzunluk baytiyla geliyor. Im yukun
-- son dort bayti ise icerik yok demektir: cihaz durum SORUYOR.
--
-- Hub'in cevap vermesi ZORUNLU. Z2M'in kaynagindaki yorum birebir soyle:
--   "Without acknowledgement and sending back the resulting values,
--    the W100 blocks (E01/E02)."
-- Cevapsiz kalan her ayar ekranda E02 olarak gorunuyor.

local PMTSD_MARKER = "\x08\x00\x08\x44"

lumi.PMTSD_MODES = { "cool", "heat", "auto" }
lumi.PMTSD_FAN   = { "auto", "low", "medium", "high" }

--- Gelen 0xFFF2 yukunu cozer.
--- Donus: { request = bool, fields = {p=,m=,t=,s=,d=}, ack_counter = n|nil }
--- Im yoksa nil doner.
function lumi.parse_pmtsd(bytes)
  if type(bytes) ~= "string" then return nil end
  local i = string.find(bytes, PMTSD_MARKER, 1, true)
  if i == nil then return nil end

  local res = { fields = {} }
  -- Z2M (0 tabanli): request = idx == attr.length - 4
  -- Lua'da i 1 tabanli, yani i == #bytes - 3
  res.request = (i == #bytes - 3)

  if not res.request then
    local len = string.byte(bytes, i + 4) or 0
    local data = string.sub(bytes, i + 5, i + 4 + len)
    data = string.gsub(data, "%z+$", "")
    for pair in string.gmatch(data, "[^_]+") do
      local k = string.lower(string.sub(pair, 1, 1))
      local v = tonumber(string.sub(pair, 2))
      if v ~= nil then res.fields[k] = v end
    end
    res.raw = data
  end

  -- attr[3] == 0x84 ise ayrica alindi cercevesi bekleniyor; sayaci attr[4].
  if string.byte(bytes, 4) == 0x84 then
    res.ack_counter = string.byte(bytes, 5)
  end
  return res
end

--- Alindi cercevesi. Sayac cihazin gonderdiginin AYNISI olmali.
function lumi.pmtsd_ack_frame(counter)
  local body = byte_string({ 0x00, 0x00, 0x00 }) .. HUB_MAC .. "\0"
  return lumi.build_frame(0x24, counter, 0x05, body)
end

local function pmtsd_num(x)
  if x == nil then return "0" end
  if x == math.floor(x) then return string.format("%d", x) end
  return (string.gsub(string.format("%.1f", x), "%.?0+$", ""))
end

--- Sonuc cercevesi: cihaza gecerli degerleri geri yaziyoruz.
function lumi.pmtsd_frame(device, pm)
  local data = string.format("P%s_M%s_T%s_S%s_D%s",
    pmtsd_num(pm.p), pmtsd_num(pm.m), pmtsd_num(pm.t),
    pmtsd_num(pm.s), pmtsd_num(pm.d))
  local body = byte_string({ 0x00, 0x00 }) .. HUB_MAC .. PMTSD_MARKER
    .. string.char(#data) .. data
  return lumi.build_frame(0x44, next_counter(device), 0x05, body), data
end

--- 0xFFF2'ye octet string yazar. Varsayilan yanit kapatiliyor: cihaz bu
--- cerceveye ZCL yaniti beklemiyor, Z2M de boyle yapiyor.
function lumi.write_frame(device, frame)
  local data = data_types.validate_or_build_type(frame, data_types.OctetString)
  local message = cluster_base.write_attribute(
    device,
    data_types.ClusterId(lumi.CLUSTER),
    data_types.AttributeId(lumi.ATTR.LUMI_FRAME),
    data)
  message.body.zcl_header.frame_ctrl:set_mfg_specific()
  message.body.zcl_header.frame_ctrl:set_disable_default_response()
  message.body.zcl_header.mfg_code =
    data_types.validate_or_build_type(lumi.MFG_CODE, data_types.Uint16, "mfg_code")
  return message
end

return lumi
