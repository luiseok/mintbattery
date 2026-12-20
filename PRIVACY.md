# 개인정보 안내

[English](#privacy)

민트배터리는 측정값과 기록을 이 Mac에만 저장합니다. 앱은 네트워크 요청을 하지 않으며, 계정이나 사용 통계 수집 기능이 없습니다.

## 저장하는 항목

기록은 SQLite 파일 하나에 저장합니다. 읽지 못한 값은 비워 둡니다.

**기기마다** 다음을 저장합니다. 일련번호를 읽을 수 없는 기기는 기록하지 않습니다.

- 종류(Mac, iPhone, iPad), 기기 일련번호, 모델 식별자
- 저장 용량. Mac은 칩과 메모리 크기도, iPhone과 iPad는 셀룰러 지원 여부도 저장
- 처음 확인한 시각과 마지막으로 확인한 시각

**배터리 기록마다** 다음을 저장합니다.

- 측정 시각, 모델 식별자, 측정 방법
- 사이클 수, 성능 최대치와 배터리 상태, 이 두 값을 확인한 시각
- 최대 충전 용량, 공칭 용량, 설계 용량
- 배터리 일련번호
- 해석하기 전의 원래 값. 정해진 목록에 있는 항목만 저장합니다. 배터리 일련번호, 전압, 전류, 충전량, 충전 여부와 전원 연결 여부, 온도, 남은 용량, 제조 일자를 나타내는 숫자, 누적 사용 시간, 값이 갱신된 시각 등이 들어 있습니다. 기기가 배터리 팩 정보를 따로 알려주면 그 일련번호와 값도 포함됩니다. Mac은 macOS가 알려준 성능 최대치와 배터리 상태의 원문도 저장합니다.
- 측정한 기기의 운영체제 버전, 앱의 버전과 빌드 번호, 기록 형식의 버전

**Mac의 SSD 기록마다** 다음을 저장합니다.

- 측정 시각, 수명 사용률, 누적 쓰기량, 누적 읽기량, 전원 켜짐 횟수, 누적 사용 시간
- SSD의 모델명과 제조사
- macOS 버전과 앱 버전

**iPhone과 iPad의 저장 장치 기록마다** 다음을 저장합니다. 처음 읽었을 때와 값이 바뀌었을 때만 기록합니다.

- 측정 시각, 저장 장치의 모델명과 제조사, 저장 용량
- 기기의 운영체제 버전과 앱 버전

**Mac 배터리의 1분 간격 기록**에는 측정 시각, 전압, 전류, 충전량을 저장합니다.

기기, 배터리 기록, SSD 기록, 저장 장치 기록에는 무작위로 만든 ID가 붙고, 모든 기록에는 순서대로 번호가 붙습니다.

앱 설정에는 메뉴 막대 표시 여부와 표시할 항목, 첫 실행 안내 표시 여부, 창의 위치와 크기를 저장합니다. macOS가 이 설정 파일에 자체 값을 추가할 수 있습니다. 로그인 시 자동 실행 여부는 macOS가 관리합니다.

## 저장하지 않는 항목

- iPhone과 iPad의 UDID와 이름. 앱이 실행되는 동안 메모리에만 두고, 이름은 화면에 표시하는 데 씁니다.
- Mac의 컴퓨터 이름

## 저장 위치

- 기록: `~/Library/Application Support/com.mintreborn.battery/History.sqlite`
- 설정: `~/Library/Preferences/com.mintreborn.battery.plist`

기록 폴더와 파일의 접근 권한은 사용자 계정에만 있습니다. 앱이 파일을 따로 암호화하지는 않으므로, 같은 계정에서 실행되는 다른 앱과 관리자는 읽을 수 있습니다. Time Machine 같은 백업에도 포함될 수 있습니다.

## 보관 기간

- 1분 간격 기록은 가장 최근 기록보다 30일 넘게 오래되면 삭제합니다. 앱을 시작할 때와 실행 중 하루에 한 번 확인합니다. 앱을 실행하지 않거나 새 기록이 쌓이지 않는 동안에는 30일이 지나도 남아 있으며, 앱을 다시 실행한 뒤 삭제되기까지 하루 정도 걸릴 수 있습니다. Mac의 시계가 맞지 않으면 삭제 시점이 달라질 수 있습니다.
- 나머지 기록은 직접 삭제할 때까지 보관합니다.

## 삭제하는 방법

**기기 하나의 기록:** 설정을 열고 기록에서 해당 기기의 "기록 삭제…"를 누릅니다. 그 기기의 정보와 기록이 모두 삭제되며, 파일에 남은 흔적도 정리합니다. 정리를 마치지 못하면 앱이 알리고, 다음에 실행할 때 다시 시도합니다. 이 Mac이나 연결된 기기의 기록을 삭제하면 앱이 측정을 계속하며 새 기록을 시작합니다.

**모든 기록과 설정:** 설정에서 "로그인 시 자동 실행"을 끄고 앱을 종료합니다. 그런 다음 `~/Library/Application Support/com.mintreborn.battery` 폴더를 삭제하고, 터미널에서 다음 명령으로 설정을 지웁니다.

```sh
defaults delete com.mintreborn.battery
```

앱은 백업에 있는 사본을 삭제하지 못합니다.

## iPhone과 iPad에서 읽는 정보

앱은 macOS의 USB 서비스를 통해 케이블로 연결된 기기와만 통신합니다. 기기에 다음을 요청합니다.

- 기기 이름, 모델 식별자, 운영체제 버전, 일련번호, 저장 용량, 셀룰러 지원 여부
- 배터리 정보. 기기는 배터리에 관한 여러 값을 한꺼번에 보내며, 앱은 위에 적은 항목만 저장합니다.
- 저장 장치 정보. 기기는 저장 장치의 일련번호를 포함한 여러 값을 한꺼번에 보내며, 앱은 모델명과 제조사만 사용합니다.
- 연결에 필요한 정보. 기기 종류가 포함되며, 신뢰를 설정할 때는 기기의 공개 키와 Wi-Fi 주소도 포함됩니다.

사진, 메시지, 연락처, 앱 데이터는 요청하지 않습니다.

iPod touch 같은 다른 Apple 기기를 케이블로 연결해도 같은 정보를 요청할 수 있습니다. iPhone이나 iPad가 아니면 저장하지 않습니다.

## 이 Mac에 대한 신뢰

이 Mac을 신뢰한 적이 없는 기기를 연결하면 기기에 신뢰 여부를 묻는 창이 나타납니다. 앱이 실행 중이면 앱의 요청으로 나타날 수 있습니다. 허용할지는 기기에서 결정합니다.

신뢰하면 이 연결에 쓰는 키와 인증서가 만들어져 macOS에 저장됩니다. macOS는 이 정보를 Finder 등 기기와 통신하는 다른 프로그램에도 사용합니다. 기기에서 이 Mac에 대한 신뢰 정보가 사라졌다면 앱이 다시 요청하고, 사용자가 허용한 뒤에 저장된 정보를 바꿉니다. 앱의 기록이나 설정 파일에는 이 정보를 저장하지 않으며, 앱이나 기록을 삭제해도 신뢰는 해제되지 않습니다.

신뢰를 해제하려면 기기의 설정에서 일반, 전송 또는 iPhone(iPad) 재설정, 재설정, 위치 및 개인정보 보호 재설정을 차례로 선택합니다. 이 Mac뿐 아니라 신뢰한 모든 컴퓨터와의 신뢰가 해제되며, 위치와 개인정보 보호 설정도 초기화됩니다.

---

# Privacy

[한국어](#개인정보-안내)

MintBattery stores measurements and records only on this Mac. The app makes no network requests, requires no account, and collects no usage statistics.

## What is stored

Records are stored in a single SQLite file. Any value that cannot be read is left empty.

**For each device**, the app stores the items below. A device whose serial number cannot be read is not recorded.

- Type (Mac, iPhone, iPad), device serial number, model identifier
- Storage capacity. For a Mac, also the chip and memory size, and for an iPhone or iPad, whether it supports cellular
- When it was first and last seen

**For each battery record:**

- Measurement time, model identifier, measurement method
- Cycle count, maximum capacity and battery condition, and when the last two were checked
- Full charge capacity, nominal capacity, and design capacity
- Battery serial number
- Raw values before they are interpreted, limited to a fixed list. These include the battery serial number, voltage, current, charge level, whether it is charging or connected to power, temperature, remaining capacity, a number representing the manufacture date, total operating time, and when the values were updated. If the device reports separate battery pack information, its serial number and values are included. For a Mac, the original text of the maximum capacity and battery condition reported by macOS is stored too.
- Operating system version of the measured device, app version and build number, and version of the record format

**For each Mac SSD record:**

- Measurement time, lifespan used, data written, data read, power cycles, and power-on time
- SSD model name and manufacturer
- macOS version and app version

**For each iPhone or iPad storage record**, the app stores the items below. One is saved only when the storage is first read or when a value changes.

- Measurement time, storage model name and manufacturer, and storage capacity
- Operating system version of the device and app version

**One-minute Mac battery samples** store the time, voltage, current, and charge level.

Devices, battery records, SSD records, and storage records are also assigned random IDs, and all records and samples are numbered in order.

App settings store whether the menu bar item is shown and which values it displays, whether the first-launch notice has been shown, and the window position and size. macOS may add its own values to this file. Whether the app opens at login is managed by macOS.

## What is not stored

- The UDIDs and names of iPhones and iPads. They are kept only in memory while the app is running, and the names are used for display on screen.
- The Mac's computer name

## Where it is stored

- Records: `~/Library/Application Support/com.mintreborn.battery/History.sqlite`
- Settings: `~/Library/Preferences/com.mintreborn.battery.plist`

Only your user account has access to the records folder and file. The app does not encrypt the file, so other apps running under your account, as well as administrators, can read it. It may also be included in backups such as Time Machine.

## How long it is kept

- One-minute samples are deleted once they are more than 30 days older than the newest sample. The app checks this when it starts and once a day while it is running. While the app is not running or no new samples are added, they remain even after 30 days, and after you open the app again it can take about a day until they are deleted. Deletion timing may differ if the Mac's clock is incorrect.
- All other records are kept until you delete them.

## How to delete it

**Records of one device:** Open Settings and click "Delete Records…" next to the device under History. This deletes the device and all its records, and removes remaining traces from the file. If this cleanup cannot be completed, the app tells you and tries again the next time you open it. If you delete the records of this Mac or of a connected device, the app keeps measuring it and starts new records.

**All records and settings:** Turn off "Open at login" in Settings and quit the app. Then delete the folder `~/Library/Application Support/com.mintreborn.battery`, and delete the settings with this command in Terminal:

```sh
defaults delete com.mintreborn.battery
```

The app cannot delete copies in backups.

## What is read from an iPhone or iPad

The app only communicates with devices connected by cable, through the macOS USB service. It asks a device for:

- Its name, model identifier, operating system version, serial number, storage capacity, and whether it supports cellular
- Battery information. The device sends many battery values at once, and the app stores only those listed above.
- Storage information. The device sends many values at once, including the serial number of the storage, and the app uses only the model name and manufacturer.
- Connection details. These include the device type and, when trust is set up, the device's public key and Wi-Fi address.

It does not ask for photos, messages, contacts, or app data.

The app may ask other Apple devices connected by cable, such as an iPod touch, for the same information. If the device is not an iPhone or iPad, nothing is stored.

## Trusting this Mac

When you connect a device that has never trusted this Mac, the device asks whether to trust it. While MintBattery is running, the app may trigger this prompt. You decide on the device.

If you agree, keys and certificates for this connection are created, and macOS stores them. macOS also uses them for other software that communicates with the device, such as Finder. If the device no longer has its trust information for this Mac, the app requests trust again, and the stored keys and certificates are replaced after you agree. They are not stored in the app's records or settings, and deleting the app or its records does not revoke trust.

To revoke trust, open Settings on the device and choose General, Transfer or Reset iPhone (or iPad), Reset, Reset Location & Privacy. This applies to all computers the device has trusted, not just this Mac, and also resets location and privacy settings.
