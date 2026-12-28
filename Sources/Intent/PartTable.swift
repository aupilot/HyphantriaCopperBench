/// Ratings of common regulators and motor drivers, keyed by part-number prefix. Only parts whose rating
/// is well known are listed; the rating is the datasheet's maximum output current, a ceiling rather than
/// the actual draw. Extend it as boards need: a longer prefix wins over a shorter one.
enum PartTable {
    struct Entry {
        let prefix: String
        let role: PartRole
        /// Amperes.
        let current: Double
    }

    static let entries: [Entry] = [
        // Switching regulators
        .init(prefix: "LTC3624", role: .switchingRegulator, current: 2),
        .init(prefix: "LT8645S", role: .switchingRegulator, current: 8),
        .init(prefix: "TPS6213", role: .switchingRegulator, current: 3),
        .init(prefix: "TPS5430", role: .switchingRegulator, current: 3),
        .init(prefix: "TPS54331", role: .switchingRegulator, current: 3),
        .init(prefix: "LMR14030", role: .switchingRegulator, current: 3.5),
        .init(prefix: "LMR33630", role: .switchingRegulator, current: 3),
        .init(prefix: "LM2596", role: .switchingRegulator, current: 3),
        .init(prefix: "MP1584", role: .switchingRegulator, current: 3),
        .init(prefix: "MAX15062", role: .switchingRegulator, current: 0.3),
        // Linear regulators
        .init(prefix: "AMS1117", role: .linearRegulator, current: 1),
        .init(prefix: "LM1117", role: .linearRegulator, current: 0.8),
        .init(prefix: "LD1117", role: .linearRegulator, current: 0.8),
        .init(prefix: "TLV1117", role: .linearRegulator, current: 0.8),
        .init(prefix: "LM317", role: .linearRegulator, current: 1.5),
        .init(prefix: "LM7805", role: .linearRegulator, current: 1.5),
        .init(prefix: "L7805", role: .linearRegulator, current: 1.5),
        .init(prefix: "TPS709", role: .linearRegulator, current: 0.15),
        .init(prefix: "AP2112", role: .linearRegulator, current: 0.6),
        .init(prefix: "MCP1700", role: .linearRegulator, current: 0.25),
        // Motor drivers (per output)
        .init(prefix: "DRV8833", role: .motorDriver, current: 1.5),
        .init(prefix: "DRV8825", role: .motorDriver, current: 1.5),
        .init(prefix: "TB6612", role: .motorDriver, current: 1.2),
        .init(prefix: "L298", role: .motorDriver, current: 2),
        .init(prefix: "L293", role: .motorDriver, current: 0.6),
    ]

    static func lookup(_ partNumber: String?) -> Entry? {
        guard let number = partNumber?.uppercased(), !number.isEmpty else { return nil }
        return entries.filter { number.hasPrefix($0.prefix) }.max { $0.prefix.count < $1.prefix.count }
    }

    /// Part-number prefixes of motor drivers whose rating is not listed above.
    static let motorDriverPrefixes = ["DRV8", "DRV10", "A4988", "A4950", "TMC2", "TMC5", "VNH", "BTN79", "BTS79", "MP6550", "ZXBM"]
    /// Voltage references and temperature sensors: parts to keep away from heat.
    /// ESD and TVS protection arrays: their GND pin is not evidence that a net is ground.
    static let protectionPrefixes = ["TPD", "ESD", "PESD", "TVS", "SMBJ", "SMAJ", "SMF", "PRTR", "USBLC", "IP4", "RCLAMP", "SP05", "SRV05",
                                     "NUP", "CDSOT", "D3V3", "D5V0"]
    /// Common three-lead transistors and diode pairs, which share their packages with small regulators.
    static let discretePrefixes = ["2N", "BC8", "BC5", "BSS", "BSN", "MMBT", "PMV", "IRLML", "IRFML", "AO34", "SI23", "DMG", "DMN", "DMP", "FDN", "FDV",
                                   "NTR", "BAT54", "BAT64", "BAV", "BAW", "BAS", "MMBD", "MMBZ"]
    static let referencePrefixes = ["REF", "LM4040", "LM4041", "LT6656", "LT1009", "LT1021", "ADR", "MAX607", "MAX6126", "TL431", "TLV431", "ISL21"]
    static let temperatureSensorPrefixes = ["TMP", "LM75", "LM35", "DS18B20", "MCP9808", "MCP970", "SHT", "HDC", "SI70", "NCT", "MAX3185", "MAX6675", "TC74", "ADT7"]
}
