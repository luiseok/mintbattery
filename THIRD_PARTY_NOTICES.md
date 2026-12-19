# Third-party notices

MintBattery contains the software below. Each project keeps its own license, and the license of MintBattery does not change it.

The license texts are in the settings window of the app, under the name of each project, and in the folder `MintBattery/Licenses` of the repository. All files and scripts named here are in the repository: <https://github.com/luiseok/mintbattery>

## GRDB

- Version: 7.12.1
- Source: <https://github.com/groue/GRDB.swift/releases/tag/v7.12.1>
- License: MIT (`GRDB.txt`)
- Copyright (C) 2015-2025 Gwendal Roué

## USB libraries

These libraries read iPhones and iPads that are connected with a cable. They are separate files in the app, built from the unchanged sources below by `Scripts/build-usb-libs.sh`. You may replace them with your own versions, see the end of this file.

### libimobiledevice

- Version: 1.4.0
- Source: <https://github.com/libimobiledevice/libimobiledevice/releases/download/1.4.0/libimobiledevice-1.4.0.tar.bz2>
- License: LGPL-2.1-or-later (`LGPL-2.1.txt`)
- Copyright (c) 2008-2025 Nikias Bassen, Martin Szulecki, Jonathan Beck, Zach C., Bryan Forbes, Joshua Hill and others, named in the source files

The command line tools, one of which is under the GPL, and the code in the folder `3rd_party` are not built.

### libimobiledevice-glue

- Version: 1.3.3
- Source: <https://github.com/libimobiledevice/libimobiledevice-glue/releases/download/1.3.3/libimobiledevice-glue-1.3.3.tar.bz2>
- License: LGPL-2.1-or-later (`LGPL-2.1.txt`)
- Copyright (c) 2009-2024 Nikias Bassen, Martin Szulecki, Hector Martin, Federico Mena Quintero

It contains SHA-1, SHA-256 and SHA-512 code from LibTomCrypt by Tom St Denis, which is free for all purposes.

### libplist

- Version: 2.8.1
- Source: <https://github.com/libimobiledevice/libplist/releases/download/2.8.1/libplist-2.8.1.tar.bz2>
- License: LGPL-2.1-or-later (`LGPL-2.1.txt`)
- Copyright (c) 2008-2026 Nikias Bassen, Martin Szulecki, Jonathan Beck, Zach C., Joshua Hill and others, named in the source files

It contains code from others under the MIT license:

- jsmn, Copyright (c) 2010 Serge A. Zaitsev (`jsmn.txt`)
- time64, Copyright (c) 2007-2010 Michael G Schwern (`time64.txt`)

### libusbmuxd

- Version: 2.1.1
- Source: <https://github.com/libimobiledevice/libusbmuxd/releases/download/2.1.1/libusbmuxd-2.1.1.tar.bz2>
- License: LGPL-2.1-or-later (`LGPL-2.1.txt`)
- Copyright (C) 2009-2019 Nikias Bassen, Paul Sladen, Martin Szulecki, Hector Martin

The command line tools, which are under the GPL, are not built.

### OpenSSL

The app contains its two libraries, libssl and libcrypto.

- Version: 3.5.10
- Source: <https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz>
- License: Apache-2.0 (`OpenSSL.txt`)
- Copyright (c) 1998-2026 The OpenSSL Project Authors
- Copyright (c) 1995-1998 Eric A. Young, Tim J. Hudson

## Replacing a USB library

You may change the USB libraries and use MintBattery with your versions, and you may examine the app to make that work. You need a copy of the repository and a Mac with Apple silicon and Xcode.

### Build from a changed source

1. Run `Scripts/build-usb-libs.sh` once. It leaves the sources in `build/usb-libs`.
2. Unpack a source there, change it, and pack it again as a file with the same name and the same top folder. For libplist:

   ```sh
   cd build/usb-libs
   tar -xf libplist-2.8.1.tar.bz2
   # Change the files in libplist-2.8.1.
   tar -cjf libplist-2.8.1.tar.bz2 libplist-2.8.1
   shasum -a 256 libplist-2.8.1.tar.bz2
   ```

3. Put the new checksum at the top of `Scripts/build-usb-libs.sh`.
4. Run `Scripts/build-usb-libs.sh` again. The result is in `Packages/MintBatteryUSB/Vendor`, and an app that you build after that contains it.

To use another version, change its number and its checksum at the top of the script. The release page of the project on GitHub shows the SHA-256 checksum next to each file. Take it from there, not from the file that you downloaded.

### Replace a library in the finished app

The new file needs the same name and a compatible interface. It is in `Packages/MintBatteryUSB/Vendor/<library>.xcframework/macos-arm64`. Quit the app, copy the file into it, and sign the library and then the app again, because macOS does not start an app that was changed after it was signed:

```sh
app=/Applications/MintBattery.app
library=libplist-2.0.12.dylib
cp "Packages/MintBatteryUSB/Vendor/libplist.xcframework/macos-arm64/$library" "$app/Contents/Frameworks/"
codesign --force --sign - "$app/Contents/Frameworks/$library"
codesign --force --sign - "$app"
```

Before Terminal can change an app in the Applications folder, macOS may ask you to allow it in System Settings, Privacy & Security, App Management.

The `-` signs the app for this Mac only, without a developer account. Do not add `--options runtime`: with it, macOS only loads libraries that are signed by the same developer. With your own developer certificate, sign all libraries in `Contents/Frameworks` and then the app with it. To macOS, the app is now from another developer, so it may ask again for permissions you gave before.
