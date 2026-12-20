import GRDB

/// Conventions for every table:
/// - times are whole milliseconds since 1970-01-01 UTC, UUIDs are uppercase text
/// - NULL means the value could not be read
/// - `seq` is the order of recording, which the clock cannot change
/// - `os_version` is the version of the measured device, not of the Mac that reads it
enum Schema {
    /// Never edit a migration that has shipped; add a new one. Every migration must raise
    /// `user_version` by one: older versions of the app read it to recognize a newer file.
    static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { try $0.execute(sql: v1) }
        migrator.registerMigration("v2") { try $0.execute(sql: v2) }
        return migrator
    }()

    private static let v1 = """
        CREATE TABLE devices (
            id TEXT NOT NULL PRIMARY KEY,
            kind TEXT NOT NULL CHECK (kind IN ('mac', 'iphone', 'ipad')),
            serial TEXT NOT NULL CHECK (trim(serial) <> ''),
            hardware_model TEXT,
            chip TEXT,
            memory_bytes INTEGER CHECK (memory_bytes > 0),
            storage_bytes INTEGER CHECK (storage_bytes > 0),
            first_seen_at INTEGER NOT NULL,
            last_seen_at INTEGER NOT NULL CHECK (last_seen_at >= first_seen_at),
            UNIQUE (serial, kind)
        ) STRICT;

        CREATE TABLE battery_measurements (
            seq INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            device_id TEXT NOT NULL REFERENCES devices (id) ON DELETE CASCADE,
            schema_version INTEGER NOT NULL CHECK (schema_version > 0),
            measured_at INTEGER NOT NULL,
            hardware_model TEXT,
            cycle_count INTEGER CHECK (cycle_count >= 0),
            os_health_percent INTEGER CHECK (os_health_percent BETWEEN 1 AND 100),
            os_condition TEXT CHECK (os_condition IN ('normal', 'service_recommended')),
            os_reported_at INTEGER
                CHECK (os_reported_at IS NOT NULL OR (os_health_percent IS NULL AND os_condition IS NULL)),
            full_charge_capacity_mah INTEGER CHECK (full_charge_capacity_mah > 0),
            nominal_capacity_mah INTEGER CHECK (nominal_capacity_mah > 0),
            design_capacity_mah INTEGER CHECK (design_capacity_mah > 0),
            battery_serial TEXT,
            raw_values TEXT NOT NULL CHECK (json_valid(raw_values)),
            source TEXT NOT NULL CHECK (source IN ('mac_local', 'usb_ios')),
            os_version TEXT NOT NULL,
            app_version TEXT NOT NULL,
            app_build TEXT NOT NULL
        ) STRICT;
        CREATE INDEX battery_measurements_by_device ON battery_measurements (device_id);
        CREATE INDEX battery_measurements_by_time ON battery_measurements (device_id, measured_at);

        CREATE TABLE storage_measurements (
            seq INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            device_id TEXT NOT NULL REFERENCES devices (id) ON DELETE CASCADE,
            measured_at INTEGER NOT NULL,
            percentage_used INTEGER NOT NULL CHECK (percentage_used >= 0),
            bytes_written INTEGER NOT NULL CHECK (bytes_written >= 0),
            bytes_read INTEGER NOT NULL CHECK (bytes_read >= 0),
            power_cycles INTEGER NOT NULL CHECK (power_cycles >= 0),
            power_on_hours INTEGER NOT NULL CHECK (power_on_hours >= 0),
            model TEXT,
            manufacturer TEXT,
            os_version TEXT NOT NULL,
            app_version TEXT NOT NULL
        ) STRICT;
        CREATE INDEX storage_measurements_by_device ON storage_measurements (device_id);
        CREATE INDEX storage_measurements_by_time ON storage_measurements (device_id, measured_at);

        CREATE TABLE battery_samples (
            seq INTEGER PRIMARY KEY,
            device_id TEXT NOT NULL REFERENCES devices (id) ON DELETE CASCADE,
            measured_at INTEGER NOT NULL,
            voltage_mv INTEGER CHECK (voltage_mv > 0),
            amperage_ma INTEGER,
            charge_percent INTEGER CHECK (charge_percent BETWEEN 0 AND 100)
        ) STRICT;
        CREATE INDEX battery_samples_by_time ON battery_samples (device_id, measured_at);

        PRAGMA user_version = 1;
        """

    /// `storage_parts` has which storage an iPhone or iPad has: a row at first, and one when a value
    /// changed. They do not say how worn it is, which `storage_measurements` is for.
    private static let v2 = """
        ALTER TABLE devices ADD COLUMN is_cellular INTEGER CHECK (is_cellular IN (0, 1));

        CREATE TABLE storage_parts (
            seq INTEGER PRIMARY KEY,
            id TEXT NOT NULL UNIQUE,
            device_id TEXT NOT NULL REFERENCES devices (id) ON DELETE CASCADE,
            measured_at INTEGER NOT NULL,
            model TEXT,
            manufacturer TEXT,
            capacity_bytes INTEGER CHECK (capacity_bytes > 0),
            os_version TEXT NOT NULL,
            app_version TEXT NOT NULL,
            CHECK (model IS NOT NULL OR manufacturer IS NOT NULL OR capacity_bytes IS NOT NULL)
        ) STRICT;
        CREATE INDEX storage_parts_by_device ON storage_parts (device_id);

        PRAGMA user_version = 2;
        """
}
