import Foundation

public enum HIDPPFeatureTable {
    public static let knownFeatures: [UInt16: String] = [
        0x0000: "ROOT",
        0x0001: "FEATURE_SET",
        0x0002: "FEATURE_INFO",
        0x0003: "DEVICE_FW_VERSION",
        0x0004: "DEVICE_UNIT_ID",
        0x0005: "DEVICE_NAME",
        0x0006: "DEVICE_GROUPS",
        0x0007: "DEVICE_FRIENDLY_NAME",
        0x0011: "PROPERTY_ACCESS",
        0x0020: "CONFIG_CHANGE",
        0x0021: "CRYPTO_ID",
        0x00C0: "DFU_CONTROL",
        0x00C1: "DFU_CONTROL_SIGNED",
        0x00C2: "DFU_CONTROL_BOLT",
        0x00C3: "DFU_CONTROL_2",
        0x00D0: "DFU",
        0x1000: "BATTERY_STATUS",
        0x1001: "BATTERY_VOLTAGE",
        0x1004: "UNIFIED_BATTERY",
        0x1300: "LED_CONTROL",
        0x1602: "PASSWORD_AUTHENTICATION",
        0x1800: "GENERIC_TEST",
        0x1802: "DEVICE_RESET",
        0x1803: "GPIO_ACCESS",
        0x1805: "OOB_STATE",
        0x1806: "CONFIG_DEVICE_PROPS",
        0x1807: "CHANGE_HOST_V2",
        0x1814: "CHANGE_HOST",
        0x1815: "HOSTS_INFO",
        0x1830: "POWER_MODES",
        0x1861: "BATTERY_LEVELS_CALIBRATION",
        0x1890: "RF_TEST",
        0x1891: "RF_TEST_BLE",
        0x18A1: "LED_TEST",
        0x18B0: "MONITOR_MODE",
        0x1981: "BACKLIGHT",
        0x1982: "BACKLIGHT_V2",
        0x1983: "BACKLIGHT_V3",
        0x19C0: "FORCE_SENSING_BUTTON_CONFIG",
        0x1B00: "REPROG_CONTROLS",
        0x1B01: "REPROG_CONTROLS_V2",
        0x1B02: "REPROG_CONTROLS_V2_2",
        0x1B03: "REPROG_CONTROLS_V3",
        0x1B04: "REPROG_CONTROLS_V4",
        0x1B05: "CONTROL_LIST",
        0x1BC0: "REPORT_HID_USAGE",
        0x1D4B: "WIRELESS_DEVICE_STATUS",
        0x1DF0: "REMAINING_PAIRING",
        0x1DF3: "PERSISTENT_REMAPPABLE_ACTION",
        0x1E00: "ENABLE_HIDDEN",
        0x1E02: "MANAGE_DEACTIVATABLE_FEATURES",
        0x1E22: "SPI_DIRECT_ACCESS",
        0x1E30: "I2C_DIRECT_ACCESS",
        0x1EB0: "TDE_ACCESS_TO_NVM",
        0x1F20: "ADC_MEASUREMENT",
        0x2001: "LEFT_RIGHT_SWAP",
        0x2005: "SWAP_BUTTON_CANCEL",
        0x2006: "POINTER_AXIS_ORIENTATION",
        0x2100: "VERTICAL_SCROLLING",
        0x2110: "SMART_SHIFT",
        0x2111: "SMART_SHIFT_ENHANCED",
        0x2120: "HI_RES_SCROLLING",
        0x2121: "HIRES_WHEEL",
        0x2130: "LOWRES_WHEEL",
        0x2150: "THUMB_WHEEL",
        0x2200: "MOUSE_POINTER",
        0x2201: "ADJUSTABLE_DPI",
        0x2202: "EXTENDED_ADJUSTABLE_DPI",
        0x2205: "ANGLE_SNAPPING",
        0x2230: "ANGLE_TUNING",
        0x2240: "SURFACE_TUNING",
        0x2250: "XY_STATS",
        0x2251: "WHEEL_STATS",
        0x2400: "HYBRID_SWITCHES_STATE",
        0x40A0: "FN_INVERSION",
        0x40A2: "NEW_FN_INVERSION",
        0x40A3: "FN_INVERSION_FOR_MULTI_HOST_DEVICES",
        0x4100: "ENCRYPTION",
        0x4220: "LOCK_KEY_STATE",
        0x4520: "KEYBOARD_DISABLE_KEYS",
        0x4521: "DISABLE_KEYS",
        0x4522: "DISABLE_KEYS_BY_USAGE",
        0x4531: "DUAL_PLATFORM",
        0x4540: "MULTI_PLATFORM",
        0x4600: "CROWN",
        0x6010: "TOUCHPAD_FW_ITEMS",
        0x6012: "TOUCHPAD_SW_ITEMS",
        0x6100: "TOUCHPAD_RAW_XY",
        0x6110: "TOUCHMOUSE_RAW_POINTS",
        0x6500: "GESTURE",
        0x6501: "GESTURE_2",
        0x8010: "GKEY",
        0x8020: "MKEYS",
        0x8030: "MR",
        0x8040: "BRIGHTNESS_CONTROL",
        0x8051: "LOGI_GAMING_LED",
        0x8060: "REPORT_RATE",
        0x8061: "EXTENDED_ADJUSTABLE_REPORT_RATE",
        0x8070: "COLOR_LED_EFFECTS",
        0x8071: "RGB_EFFECTS",
        0x8080: "PER_KEY_LIGHTING",
        0x8081: "PER_KEY_LIGHTING_V2",
        0x8090: "MODE_STATUS",
        0x8100: "ONBOARD_PROFILES",
        0x8110: "MOUSE_BUTTON_SPY",
        0x8120: "GAMING_ATTACHMENTS",
        0x8123: "FORCE_FEEDBACK",
        0x8300: "SIDETONE",
        0x8310: "EQUALIZER",
        0x8320: "HEADSET_OUT",
        0x9001: "PMW3816_AND_PMW3826",
        0x9205: "SQUAL",
        0x9300: "MLX90393_MULTI_SENSOR",
    ]

    public static func name(for featureID: UInt16) -> String {
        knownFeatures[featureID] ?? "UNKNOWN"
    }

    public static func typeFlagDescriptions(_ flags: UInt8) -> [String] {
        var names: [String] = []
        if (flags & 0x80) != 0 { names.append("OBSOLETE") }
        if (flags & 0x40) != 0 { names.append("SW_HIDDEN") }
        if (flags & 0x20) != 0 { names.append("ENG_HIDDEN") }
        if (flags & 0x10) != 0 { names.append("MANUFACTURING_DEACTIVATABLE") }
        if (flags & 0x08) != 0 { names.append("COMPLIANCE_DEACTIVATABLE") }
        if (flags & 0x04) != 0 { names.append("BIT_0x04") }
        if (flags & 0x02) != 0 { names.append("BIT_0x02") }
        if (flags & 0x01) != 0 { names.append("BIT_0x01") }
        return names
    }
}

public enum HIDPPErrorNames {
    public static func hidpp10ErrorName(_ code: UInt8) -> String {
        switch code {
        case 0x00: return "SUCCESS"
        case 0x01: return "ERR_INVALID_SUBID"
        case 0x02: return "ERR_INVALID_ADDRESS"
        case 0x03: return "ERR_INVALID_VALUE"
        case 0x04: return "ERR_CONNECT_FAIL"
        case 0x05: return "ERR_TOO_MANY_DEVICES"
        case 0x06: return "ERR_ALREADY_EXISTS"
        case 0x07: return "ERR_BUSY"
        case 0x08: return "ERR_UNKNOWN_DEVICE"
        case 0x09: return "ERR_RESOURCE_ERROR"
        case 0x0A: return "ERR_REQUEST_UNAVAILABLE"
        case 0x0B: return "ERR_INVALID_PARAM_VALUE"
        case 0x0C: return "ERR_WRONG_PIN_CODE"
        default: return HexFormat.hex8(code)
        }
    }

    public static func hidpp20ErrorName(_ code: UInt8) -> String {
        switch code {
        case 0x00: return "NO_ERROR"
        case 0x01: return "UNKNOWN"
        case 0x02: return "INVALID_ARGUMENT"
        case 0x03: return "OUT_OF_RANGE"
        case 0x04: return "HW_ERROR"
        case 0x05: return "LOGITECH_INTERNAL"
        case 0x06: return "INVALID_FEATURE_INDEX"
        case 0x07: return "INVALID_FUNCTION_ID"
        case 0x08: return "BUSY"
        case 0x09: return "UNSUPPORTED"
        case 0x0A: return "UNKNOWN_DEVICE"
        default: return HexFormat.hex8(code)
        }
    }
}

public enum HIDPPDeviceTypes {
    public static func name(for rawType: UInt8) -> String {
        switch rawType {
        case 0: return "Keyboard"
        case 1: return "RemoteControl"
        case 2: return "Numpad"
        case 3: return "Mouse"
        case 4: return "Touchpad"
        case 5: return "Trackball"
        case 6: return "Presenter"
        case 7: return "Receiver"
        case 8: return "Headset"
        case 9: return "Webcam"
        case 10: return "SteeringWheel"
        case 11: return "Joystick"
        case 12: return "Gamepad"
        case 13: return "Dock"
        case 14: return "Speaker"
        case 15: return "Microphone"
        case 16: return "IlluminationLight"
        case 17: return "ProgrammableController"
        case 18: return "CarSimPedals"
        case 19: return "Adapter"
        default: return "Unknown(\(HexFormat.hex8(rawType)))"
        }
    }
}
