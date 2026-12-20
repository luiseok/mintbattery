# MintBattery

A macOS app that shows and records the state of the batteries of a Mac and of iPhones and iPads connected over USB, and of the internal SSD. Swift 6, SwiftUI and Swift Charts, macOS 14 or later, Apple silicon only. Needs Xcode 26 or later.

## Structure

- `MintBattery/`: the app. Windows, menu bar item, settings, and what the views show (`AnalysisContent`, `HistoryContent`, `RecordedDevices`). `Views/Formatting.swift` turns values into text.
- `MintBatteryTests/`: tests of the app. They run inside the app, which then neither measures nor opens the user's history.
- `Packages/MintBatteryKit/`: no user interface, and no USB libraries.
  - `Measurement`: reads this Mac, interprets what was read, and defines the types of the values.
  - `History`: the SQLite file (GRDB), when to record, and queries. Uses only `Measurement`.
  - `Monitoring`: when to measure, for this Mac and for USB devices, and the series for the charts.
  - `CStorageBridge`: C code that reads the SMART values of the SSD.
- `Packages/MintBatteryUSB/`: `USBDevices` reads iPhones and iPads through `CUSBBridge`, the C code around libimobiledevice. `Vendor/` has the built libraries and is not committed.
- `Scripts/`: `build-usb-libs.sh` builds the libraries from pinned sources. `check-usb-libs.sh` checks them, also in each build of the app.
- `Config/`: the build settings. Change them here and not in the project file.

## Commands

Run them in the root folder.

```sh
Scripts/build-usb-libs.sh                            # once, and after a change of this script
swift test --package-path Packages/MintBatteryKit    # works without the USB libraries
swift test --package-path Packages/MintBatteryUSB    # uses fake devices
xcodebuild test -project MintBattery.xcodeproj -scheme MintBattery
```

A started app uses the real history of the user. A Debug build takes another file from the environment variable `MB_DB_PATH`. It makes the folder of that file private, so use a new folder.

## Data

- A measured value that could not be read is `nil`. Never replace it with 0 or a default.
- An estimated maximum capacity is always marked as an estimate, and is kept apart from the values that the system reports. It is calculated from the stored capacities, not stored.
- Records are append-only. They are never changed, and only deleted for a whole device. Samples are the exception: they are deleted once they are more than 30 days older than the newest one (see `pruneSamples`).
- Never edit a migration in `Schema.swift` that has shipped. Add a new one, which raises `user_version` by one. If the meaning of the fields of `BatteryMeasurement` changes, raise its `schemaVersion` too, together with a migration.
- Units: mV, mA (negative while discharging), mAh, bytes, and whole milliseconds in UTC.
- A device is identified by its kind and serial number. Without a serial number it is shown, but not recorded.
- Never store UDIDs, device names or the computer name.
- Data from devices is not trusted: limit its length, check its range, and do not let it trap.
- The app makes no network requests.
- No real serial numbers, UDIDs or device names in code, tests, logs or screenshots. Use `TESTDEVICE01` and `TESTBATTERY01`.

## Texts

- The texts in the code are Korean. `Localizable.xcstrings` and `InfoPlist.xcstrings` need a Korean and an English text for each key, with the same placeholders. Xcode adds new keys only while the project is open in it.
- macOS shows English to users who have chosen neither Korean nor English (`DEVELOPMENT_LANGUAGE` in `Config/App.xcconfig`). This is why the Korean texts must be in the catalog, too.
- The app is called 민트배터리 in Korean and MintBattery in English.
- Use the terms that macOS uses in each language, such as 성능 최대치 and Maximum Capacity.
- Korean texts are formal (합니다체), and short elements are nouns. English ones are short and plain.
- No interpuncts and no bullet characters, also in documents. `InterpunctTests` and `LocalizationTests` check the texts.
- The scheme runs the tests in Korean.
- If what the app stores or reads changes, update `PRIVACY.md` in both languages.
