<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/images/logo-dark.svg">
  <img src=".github/images/logo-light.svg" alt="MintBattery" height="48">
</picture>

[한국어](README.md)

MintBattery is a macOS app that shows and records the battery status of your Mac, iPhone, and iPad, and the SSD status of your Mac.

No prebuilt download is available yet. To use the app, you need to build it yourself.

## What it does

- **Mac:** Shows the battery's maximum capacity, cycle count, condition, full charge capacity, and charge level. Also shows the internal SSD's manufacturer, model, lifespan used, data written, power-on time, and power cycles.
- **iPhone and iPad:** When connected with a USB cable, shows the battery's maximum capacity, cycle count, full charge capacity, and charge level. Also shows the storage manufacturer, model, and capacity, and for an iPad, whether it supports cellular. Storage lifespan used and data written cannot be read. The device must trust this Mac.
- **History:** Saves a record on the first measurement, when a key value changes, and once a day. Charts and tables show changes in maximum capacity, cycle count, and SSD data written.
- **Analysis:** Records this Mac's battery voltage, current, and charge level every minute, and shows charts for the last 24 hours, 7 days, or 30 days.
- **Menu Bar:** Shows the values you choose (charge level, maximum capacity, cycle count) next to the icon.

The app measures and records only while it is running. With the menu bar item turned on, which is the default, it keeps running after you close its window.

## What it does not do

- The app does not send measurements or records anywhere. The records stay on this Mac. See [Privacy](PRIVACY.md#privacy) for what is stored and how to delete it.
- It does not measure an iPhone or iPad that is connected over Wi-Fi.

## Accuracy

The maximum capacity is the value that macOS or the device reports. If there is none, the app divides the full charge capacity by the design capacity and marks the result with "(est.)". An estimate can differ from what macOS or the device shows.

## Requirements

- To run: macOS 14 or later on a Mac with Apple silicon
- To build: Xcode 26 or later

## Building

Build the USB libraries once after cloning the repository. This downloads their source code from the internet and can take a few minutes.

```sh
git clone https://github.com/luiseok/mintbattery.git
cd mintbattery
Scripts/build-usb-libs.sh
```

Then open `MintBattery.xcodeproj` in Xcode and run it.

You do not need a developer team to build and run the app. To sign with your own certificate, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and enter your team ID.

See [Contributing](CONTRIBUTING.md#contributing) for how to run the tests.

## License

The code is licensed under the [Apache License 2.0](LICENSE).

The names MintBattery and 민트배터리, the logo, the app icon, and the menu bar icon are not covered by this license. Their files are in `.github/images`, `MintBattery/AppIcon.icon`, and `MintBattery/Assets.xcassets/MenuBarIcon.imageset`.

Other software included in the app has its own licenses. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

MintBattery is not an Apple product and is not affiliated with Apple. iPhone, iPad, Mac, and macOS are trademarks of Apple Inc.
