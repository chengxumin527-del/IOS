import Foundation

enum AndroidValues {
    static let androidNamespace = "http://schemas.android.com/apk/res/android"

    static func format(
        type: UInt8,
        data: UInt32,
        rawString: String?,
        attribute: String,
        resources: ResourceTable?
    ) -> String {
        switch type {
        case 0x00:
            return data == 1 ? "@empty" : ""
        case 0x01, 0x07:
            if let resources, let name = resources.referenceName(data) {
                return name
            }
            return String(format: "@0x%08X", data)
        case 0x02, 0x08:
            if let known = AndroidAttributes.name(for: data) {
                return "?android:attr/\(known)"
            }
            return String(format: "?0x%08X", data)
        case 0x03:
            return rawString ?? ""
        case 0x04:
            return formatNumber(Float(bitPattern: data))
        case 0x05:
            return formatComplex(data, units: ["px", "dp", "sp", "pt", "in", "mm"], scale: 1)
        case 0x06:
            return formatComplex(data, units: ["%", "%p"], scale: 100)
        case 0x10:
            return formatInteger(data, attribute: attribute)
        case 0x11:
            return String(format: "0x%X", data)
        case 0x12:
            return data == 0 ? "false" : "true"
        case 0x1C:
            return String(format: "#%08X", data)
        case 0x1D:
            return String(format: "#%06X", data & 0xFFFFFF)
        case 0x1E:
            return String(format: "#%04X", data & 0xFFFF)
        case 0x1F:
            return String(format: "#%03X", data & 0xFFF)
        default:
            if let rawString, !rawString.isEmpty { return rawString }
            return String(format: "0x%08X", data)
        }
    }

    private static func formatInteger(_ data: UInt32, attribute: String) -> String {
        let signed = Int32(bitPattern: data)
        switch attribute {
        case "layout_width", "layout_height":
            if signed == -1 { return "match_parent" }
            if signed == -2 { return "wrap_content" }
        case "orientation":
            if data == 0 { return "horizontal" }
            if data == 1 { return "vertical" }
        case "launchMode":
            let modes = ["standard", "singleTop", "singleTask", "singleInstance", "singleInstancePerTask"]
            if Int(data) < modes.count { return modes[Int(data)] }
        case "screenOrientation":
            let values = [
                "unspecified", "landscape", "portrait", "user", "behind", "sensor", "nosensor",
                "sensorLandscape", "sensorPortrait", "reverseLandscape", "reversePortrait",
                "fullSensor", "userLandscape", "userPortrait", "fullUser", "locked"
            ]
            if Int(data) < values.count { return values[Int(data)] }
        case "installLocation":
            let values = ["auto", "internalOnly", "preferExternal"]
            if Int(data) < values.count { return values[Int(data)] }
        case "protectionLevel":
            return protectionLevel(data)
        case "configChanges":
            return configChanges(data)
        case "gravity", "layout_gravity":
            return gravity(data)
        default:
            break
        }
        if signed < 0 { return String(signed) }
        return String(data)
    }

    private static func protectionLevel(_ data: UInt32) -> String {
        let bases = ["normal", "dangerous", "signature", "signatureOrSystem", "internal"]
        let base = Int(data & 0xF)
        var parts: [String] = [base < bases.count ? bases[base] : "0x\(String(base, radix: 16))"]
        let flags: [(UInt32, String)] = [
            (0x10, "privileged"), (0x20, "development"), (0x40, "appop"),
            (0x80, "pre23"), (0x100, "installer"), (0x200, "verifier"),
            (0x400, "preinstalled"), (0x800, "setup"), (0x1000, "instant"),
            (0x2000, "runtime")
        ]
        var known: UInt32 = 0xF
        for (bit, name) in flags where data & bit != 0 {
            parts.append(name)
            known |= bit
        }
        let rest = data & ~known
        if rest != 0 { parts.append(String(format: "0x%X", rest)) }
        return parts.joined(separator: "|")
    }

    private static func configChanges(_ data: UInt32) -> String {
        let flags: [(UInt32, String)] = [
            (0x0001, "mcc"), (0x0002, "mnc"), (0x0004, "locale"), (0x0008, "touchscreen"),
            (0x0010, "keyboard"), (0x0020, "keyboardHidden"), (0x0040, "navigation"),
            (0x0080, "orientation"), (0x0100, "screenLayout"), (0x0200, "uiMode"),
            (0x0400, "screenSize"), (0x0800, "smallestScreenSize"), (0x1000, "density"),
            (0x2000, "layoutDirection"), (0x4000, "colorMode")
        ]
        return flagList(data, flags: flags)
    }

    private static func gravity(_ data: UInt32) -> String {
        if data == 0 { return "no_gravity" }
        let flags: [(UInt32, String)] = [
            (0x00800003, "start"), (0x00800005, "end"),
            (0x30, "top"), (0x50, "bottom"), (0x10, "center_vertical"),
            (0x03, "left"), (0x05, "right"), (0x01, "center_horizontal"),
            (0x11, "center"), (0x77, "fill"), (0x70, "fill_vertical"), (0x07, "fill_horizontal")
        ]
        var rest = data
        var parts: [String] = []
        for (bit, name) in flags where rest & bit == bit && bit != 0 {
            parts.append(name)
            rest &= ~bit
        }
        if parts.isEmpty { return String(data) }
        if rest != 0 { parts.append(String(format: "0x%X", rest)) }
        return parts.joined(separator: "|")
    }

    private static func flagList(_ data: UInt32, flags: [(UInt32, String)]) -> String {
        if data == 0 { return "0" }
        var parts: [String] = []
        var known: UInt32 = 0
        for (bit, name) in flags where data & bit != 0 {
            parts.append(name)
            known |= bit
        }
        let rest = data & ~known
        if rest != 0 { parts.append(String(format: "0x%X", rest)) }
        return parts.isEmpty ? String(data) : parts.joined(separator: "|")
    }

    private static func formatComplex(_ data: UInt32, units: [String], scale: Float) -> String {
        let mantissa = Float(Int32(bitPattern: data & 0xFFFFFF00))
        let radix = Int((data >> 4) & 0x3)
        let multipliers: [Float] = [0.00390625, 3.051758e-5, 1.192093e-7, 4.656613e-10]
        let unitIndex = Int(data & 0xF)
        let unit = unitIndex < units.count ? units[unitIndex] : ""
        let number = mantissa * multipliers[radix] * scale
        return formatNumber(number) + unit
    }

    private static func formatNumber(_ value: Float) -> String {
        if value.isNaN || value.isInfinite { return String(value) }
        let rounded = value.rounded()
        if abs(value - rounded) < 0.001, abs(rounded) < 10_000_000 {
            return String(Int(rounded))
        }
        return String(format: "%.2f", value)
    }
}
