# 기여 안내

[English](#contributing)

버그와 제안은 [GitHub Issues](https://github.com/luiseok/mintbattery/issues)에 올리고, 변경은 Pull Request로 보내 주세요. 큰 변경은 먼저 이슈에서 이야기해 주세요.

## 개인정보를 올리지 마세요

이슈, 로그, 스크린샷, 테스트, 커밋에 실제 일련번호, UDID, 기기 이름을 넣지 마세요. 배터리 일련번호도 마찬가지입니다. 앱의 기록 파일 `History.sqlite`에는 일련번호가 들어 있으므로 올리지 마세요. 테스트에는 `TESTDEVICE01`, `TESTBATTERY01` 같은 값을 쓰세요.

## 빌드와 테스트

Xcode 26 이상과 Apple Silicon Mac이 필요합니다. 처음 한 번 USB 라이브러리를 빌드합니다. `Scripts/build-usb-libs.sh`가 바뀌면 다시 빌드해야 합니다.

```sh
Scripts/build-usb-libs.sh
```

다음 명령은 저장소 폴더에서 실행합니다.

```sh
# 측정, 저장, 측정 주기. USB 라이브러리가 없어도 실행됩니다.
swift test --package-path Packages/MintBatteryKit

# iPhone과 iPad 읽기. 가짜 기기를 사용합니다.
swift test --package-path Packages/MintBatteryUSB

# 앱
xcodebuild test -project MintBattery.xcodeproj -scheme MintBattery
```

Xcode에서 실행한 앱은 설치한 앱과 같은 기록 파일을 사용합니다. Debug 빌드에서는 환경 변수 `MB_DB_PATH`로 다른 파일을 지정할 수 있습니다. 앱은 그 파일이 있는 폴더를 현재 사용자만 접근할 수 있게 바꾸므로, 전용 폴더를 사용하세요.

## 화면 문구

- 코드에는 한국어 문구를 씁니다. `MintBattery/Localizable.xcstrings`에 한국어와 영어를 모두 넣습니다. 한국어 값은 코드의 문구와 같게 씁니다.
- 한국어와 영어의 자리표시자(`%@`, `%lld`)는 같아야 합니다.
- 가운뎃점과 글머리 기호 문자를 쓰지 않습니다. 항목은 쉼표나 "와", "과"로 나눕니다. Markdown 목록은 써도 됩니다.
- 추정한 값에는 항상 추정이라고 표시합니다.

앱 테스트에서 번역, 자리표시자, 금지된 문자를 확인합니다.

## 라이선스

기여한 내용은 [Apache License 2.0](LICENSE)으로 배포됩니다.

---

# Contributing

[한국어](#기여-안내)

Please report bugs and share ideas in [GitHub Issues](https://github.com/luiseok/mintbattery/issues), and send changes as pull requests. Please discuss large changes in an issue first.

## Keep personal data out

Do not put real serial numbers, UDIDs, or device names into issues, logs, screenshots, tests, or commits. This includes battery serial numbers. The app's records file, `History.sqlite`, contains serial numbers, so do not upload it. In tests, use values such as `TESTDEVICE01` and `TESTBATTERY01`.

## Building and testing

You need Xcode 26 or later and a Mac with Apple silicon. Build the USB libraries once, and again whenever `Scripts/build-usb-libs.sh` has changed:

```sh
Scripts/build-usb-libs.sh
```

Run these commands from the repository folder:

```sh
# Measuring, storing, and scheduling. Works without the USB libraries.
swift test --package-path Packages/MintBatteryKit

# Reading iPhones and iPads. Uses fake devices.
swift test --package-path Packages/MintBatteryUSB

# The app
xcodebuild test -project MintBattery.xcodeproj -scheme MintBattery
```

Running the app from Xcode uses the same records file as an installed copy. In Debug builds, you can set the `MB_DB_PATH` environment variable to use a different file. The app restricts that file's folder to your user account, so use a dedicated folder.

## UI text

- Strings in the code are written in Korean. `MintBattery/Localizable.xcstrings` must include both Korean and English, and the Korean value must match the string in the code.
- The placeholders (`%@`, `%lld`) must be the same in both languages.
- Do not use interpuncts or bullet characters. Separate items with commas or "and". Markdown lists are fine.
- Always mark estimated values as estimates.

The app's tests check translations, placeholders, and disallowed characters.

## License

Contributions are licensed under the [Apache License 2.0](LICENSE).
