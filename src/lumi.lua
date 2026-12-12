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

return lumi
