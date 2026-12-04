-- Copyright 2022 SmartThings
--
-- Licensed under the Apache License, Version 2.0 (the "License");
-- you may not use this file except in compliance with the License.
-- You may obtain a copy of the License at
--
--     http://www.apache.org/licenses/LICENSE-2.0
--
-- Unless required by applicable law or agreed to in writing, software
-- distributed under the License is distributed on an "AS IS" BASIS,
-- WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
-- See the License for the specific language governing permissions and
-- limitations under the License.
local capabilities = require "st.capabilities"
local st_device = require "st.device"
local clusters = require "st.zigbee.zcl.clusters"
local OnOff = clusters.OnOff
local ElectricalMeasurement = clusters.ElectricalMeasurement
local utils = require "st.utils"
local log = require "log"

local CHILD_ENDPOINT = 2
local HAS_CONFIGURED_EP2 = "_has_configured_ep2"

local ZIGBEE_WALL_METERING_SWITCH_FINGERPRINT = {
  {mfr = "Third Reality, Inc", model = "3RWP01073Z"},
  {mfr = "Third Reality, Inc", model = "3RWP2073Z"},
  {mfr = "Third Reality, Inc", model = "3RDP01072Z"},
}

local THIRDREALITY_WALL_PLUG_NAMES = {
  ["3RWP01073Z"] = "ThirdReality Smart Wall Outlet ZW1",
  ["3RWP2073Z"] = "ThirdReality Smart Wall Outlet PZ21",
  ["3RDP01072Z"] = "ThirdReality Smart Dual Plug ZP1",
}

local VOLTAGE_MEASUREMENT_MULTIPLIER_KEY = "_voltage_measurement_multiplier"
local VOLTAGE_MEASUREMENT_DIVISOR_KEY = "_voltage_measurement_divisor"
local CURRENT_MEASUREMENT_MULTIPLIER_KEY = "_current_measurement_multiplier"
local CURRENT_MEASUREMENT_DIVISOR_KEY = "_current_measurement_divisor"

local function voltage_measurement_divisor_handler(driver, device, divisor, zb_rx)
  local raw_value = divisor.value
  if raw_value == 0 then
    log.warn("Voltage scale divisor is 0; using 1 to avoid division by zero")
    raw_value = 1
  end
  device:set_field(VOLTAGE_MEASUREMENT_DIVISOR_KEY, raw_value, { persist = true })
end

local function voltage_measurement_multiplier_handler(driver, device, multiplier, zb_rx)
  device:set_field(VOLTAGE_MEASUREMENT_MULTIPLIER_KEY, multiplier.value, { persist = true })
end

local function current_measurement_divisor_handler(driver, device, divisor, zb_rx)
  local raw_value = divisor.value
  if raw_value == 0 then
    log.warn("Current scale divisor is 0; using 1 to avoid division by zero")
    raw_value = 1
  end
  device:set_field(CURRENT_MEASUREMENT_DIVISOR_KEY, raw_value, { persist = true })
end

local function current_measurement_multiplier_handler(driver, device, multiplier, zb_rx)
  device:set_field(CURRENT_MEASUREMENT_MULTIPLIER_KEY, multiplier.value, { persist = true })
end

local function voltage_measurement_handler(driver, device, value, zb_rx)
  local multiplier = device:get_field(VOLTAGE_MEASUREMENT_MULTIPLIER_KEY) or 1
  local divisor = device:get_field(VOLTAGE_MEASUREMENT_DIVISOR_KEY) or 1
  local voltage = value.value * multiplier / divisor
  local mult = 10 ^ 1
  voltage = math.floor(voltage * mult + 0.5) / mult
  if device:supports_capability(capabilities.voltageMeasurement) then
    device:emit_event_for_endpoint(zb_rx.address_header.src_endpoint.value, capabilities.voltageMeasurement.voltage({ value = voltage, unit = "V" }))
  end
end

local function current_measurement_handler(driver, device, value, zb_rx)
  local multiplier = device:get_field(CURRENT_MEASUREMENT_MULTIPLIER_KEY) or 1
  local divisor = device:get_field(CURRENT_MEASUREMENT_DIVISOR_KEY) or 1
  local current = value.value * multiplier / divisor
  local mult = 10 ^ 2
  current = math.floor(current * mult + 0.5) / mult
  if device:supports_capability(capabilities.currentMeasurement) then
    device:emit_event_for_endpoint(zb_rx.address_header.src_endpoint.value, capabilities.currentMeasurement.current({ value = current, unit = "A" }))
  end
end

local function can_handle_zigbee_wall_metering_switch(opts, driver, device, ...)
  for _, fingerprint in ipairs(ZIGBEE_WALL_METERING_SWITCH_FINGERPRINT) do
    if device:get_manufacturer() == fingerprint.mfr and device:get_model() == fingerprint.model then
      local subdriver = require("thirdreality-wall-plug")
      return true, subdriver
    end
  end
  return false
end

local function do_refresh(self, device)
  device:send(OnOff.attributes.OnOff:read(device))
  device:send(ElectricalMeasurement.attributes.ActivePower:read(device))
  device:send(ElectricalMeasurement.attributes.RMSVoltage:read(device))
  device:send(ElectricalMeasurement.attributes.RMSCurrent:read(device))
  if device:get_field(HAS_CONFIGURED_EP2) == nil then
    device:send(ElectricalMeasurement.attributes.RMSVoltage:configure_reporting(device, 5, 3600, 10):to_endpoint(CHILD_ENDPOINT))
    device:send(ElectricalMeasurement.attributes.RMSCurrent:configure_reporting(device, 5, 3600, 10):to_endpoint(CHILD_ENDPOINT))
    device:set_field(HAS_CONFIGURED_EP2, true, { persist = true })
  end
end

local function do_configure(driver, device)
  device:send(ElectricalMeasurement.attributes.ACVoltageMultiplier:read(device))
  device:send(ElectricalMeasurement.attributes.ACVoltageDivisor:read(device))
  device:send(ElectricalMeasurement.attributes.ACCurrentMultiplier:read(device))
  device:send(ElectricalMeasurement.attributes.ACCurrentDivisor:read(device))
  device:send(ElectricalMeasurement.attributes.RMSVoltage:configure_reporting(device, 5, 3600, 10))
  device:send(ElectricalMeasurement.attributes.RMSCurrent:configure_reporting(device, 5, 3600, 10))
end

local function find_child(parent, ep_id)
  return parent:get_child_by_parent_assigned_key(string.format("%02X", ep_id))
end

local function device_added(driver, device, event)
  if device.network_type == st_device.NETWORK_TYPE_ZIGBEE and
    not (device.child_ids and utils.table_size(device.child_ids) ~= 0) and
    find_child(device, CHILD_ENDPOINT) == nil then

    local name = THIRDREALITY_WALL_PLUG_NAMES[device:get_model()]
    local metadata = {
      type = "EDGE_CHILD",
      label = name,
      profile = "switch-power-energy-current",
      parent_device_id = device.id,
      parent_assigned_child_key = string.format("%02X", CHILD_ENDPOINT),
      vendor_provided_label = name,
    }
    driver:try_create_device(metadata)
  end
  do_refresh(driver, device)
end

local function device_init(driver, device)
  if device.network_type == st_device.NETWORK_TYPE_ZIGBEE then
    device:set_find_child(find_child)
  end
  if device:get_field(VOLTAGE_MEASUREMENT_DIVISOR_KEY) == nil then
    device:set_field(VOLTAGE_MEASUREMENT_DIVISOR_KEY, 10, { persist = true })
  end
  if device:get_field(CURRENT_MEASUREMENT_DIVISOR_KEY) == nil then
    device:set_field(CURRENT_MEASUREMENT_DIVISOR_KEY, 1000, { persist = true })
  end
end

local zigbee_wall_metering_switch = {
  NAME = "ThirdReality Metering Plugs",
  zigbee_handlers = {
    attr = {
      [ElectricalMeasurement.ID] = {
        [ElectricalMeasurement.attributes.ACVoltageMultiplier.ID] = voltage_measurement_multiplier_handler,
        [ElectricalMeasurement.attributes.ACVoltageDivisor.ID] = voltage_measurement_divisor_handler,
        [ElectricalMeasurement.attributes.RMSVoltage.ID] = voltage_measurement_handler,
        [ElectricalMeasurement.attributes.ACCurrentMultiplier.ID] = current_measurement_multiplier_handler,
        [ElectricalMeasurement.attributes.ACCurrentDivisor.ID] = current_measurement_divisor_handler,
        [ElectricalMeasurement.attributes.RMSCurrent.ID] = current_measurement_handler
      }
    }
  },
  capability_handlers = {
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = do_refresh
    }
  },
  lifecycle_handlers = {
    init = device_init,
    added = device_added,
    doConfigure = do_configure
  },
  can_handle = can_handle_zigbee_wall_metering_switch
}

return zigbee_wall_metering_switch
