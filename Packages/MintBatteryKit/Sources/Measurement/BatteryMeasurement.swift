import Foundation

/// The version of this app.
public struct AppVersion: Equatable, Sendable {
    public let version: String
    public let build: String

    public init(version: String, build: String) {
        self.version = version
        self.build = build
    }
}

/// One measurement of a battery. It is complete when it is made, and never changes: storing it
/// and reading it back gives an equal value. It has no fractions, and its times are whole
/// milliseconds, so that it can be written down in only one way. What only the moment tells,
/// such as the charge, is among the raw values.
public struct BatteryMeasurement: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// The meaning of these fields. Goes up when that changes.
    public let schemaVersion: Int
    public let measuredAt: Date
    public let deviceKind: DeviceKind
    public let deviceSerial: String
    public let hardwareModel: String?
    /// The version of the measured device, not of the Mac that reads it.
    public let osVersion: String
    public let source: MeasurementSource
    public let batterySerial: String?
    public let cycleCount: Int?
    public let osHealthPercent: Int?
    public let osCondition: BatteryCondition?
    /// When the two OS values were read, or texts that gave neither. Can be earlier than
    /// `measuredAt`, and even later if the clock was set back in between. Nil if nothing was read.
    public let osReportedAt: Date?
    public let fullChargeCapacityMAh: Int?
    public let nominalCapacityMAh: Int?
    public let designCapacityMAh: Int?
    /// What the values were made of, as it was read, unusable values included: JSON with sorted
    /// keys. It may hold serial numbers.
    public let rawValues: String
    public let appVersion: String
    public let appBuild: String

    /// Full charge capacity as a percentage of design capacity. Always an estimate.
    public var estimatedHealthPercent: Double? {
        BatteryReading.estimatedHealthPercent(full: fullChargeCapacityMAh, design: designCapacityMAh)
    }

    /// Takes the fields as they were stored.
    package init(
        id: UUID, schemaVersion: Int, measuredAt: Date, deviceKind: DeviceKind, deviceSerial: String,
        hardwareModel: String?, osVersion: String, source: MeasurementSource, batterySerial: String?,
        cycleCount: Int?, osHealthPercent: Int?, osCondition: BatteryCondition?, osReportedAt: Date?,
        fullChargeCapacityMAh: Int?, nominalCapacityMAh: Int?, designCapacityMAh: Int?, rawValues: String,
        appVersion: String, appBuild: String
    ) {
        self.id = id
        self.schemaVersion = schemaVersion
        self.measuredAt = measuredAt
        self.deviceKind = deviceKind
        self.deviceSerial = deviceSerial
        self.hardwareModel = hardwareModel
        self.osVersion = osVersion
        self.source = source
        self.batterySerial = batterySerial
        self.cycleCount = cycleCount
        self.osHealthPercent = osHealthPercent
        self.osCondition = osCondition
        self.osReportedAt = osReportedAt
        self.fullChargeCapacityMAh = fullChargeCapacityMAh
        self.nominalCapacityMAh = nominalCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.rawValues = rawValues
        self.appVersion = appVersion
        self.appBuild = appBuild
    }
}

extension BatteryMeasurement {
    /// Nil for a device without a usable serial number, because its history could be mixed up
    /// with another device's.
    public init?(_ reading: BatteryReading, of device: DeviceIdentity, at date: Date, app: AppVersion) {
        guard let serial = DeviceText.serial(device.serial) else { return nil }
        let hasOSValue = reading.osHealthPercent != nil || reading.osCondition != nil
        self.init(
            id: UUID(), schemaVersion: 1, measuredAt: date.inWholeMilliseconds, deviceKind: device.kind,
            deviceSerial: serial, hardwareModel: DeviceText.other(device.hardwareModel),
            osVersion: DeviceText.osVersion(device.osVersion), source: reading.source,
            batterySerial: DeviceText.serial(reading.batterySerial), cycleCount: reading.cycleCount,
            osHealthPercent: reading.osHealthPercent, osCondition: reading.osCondition,
            osReportedAt: (reading.osReportedAt ?? (hasOSValue ? date : nil))?.inWholeMilliseconds,
            fullChargeCapacityMAh: reading.fullChargeCapacityMAh, nominalCapacityMAh: reading.nominalCapacityMAh,
            designCapacityMAh: reading.designCapacityMAh, rawValues: RawValue.group(reading.raw).json,
            appVersion: app.version, appBuild: app.build)
    }
}

extension Date {
    package init(unixMilliseconds: Int64) {
        self.init(timeIntervalSince1970: Double(unixMilliseconds) / 1_000)
    }

    package var unixMilliseconds: Int64 { Int64((timeIntervalSince1970 * 1_000).rounded()) }

    /// Rounded the way it is stored, so that times compare the same before and after.
    package var inWholeMilliseconds: Date { Date(unixMilliseconds: unixMilliseconds) }
}
