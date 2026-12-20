<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/images/logo-ko-dark.svg">
  <img src=".github/images/logo-ko-light.svg" alt="민트배터리" height="48">
</picture>

[English](README.en.md)

민트배터리는 Mac, iPhone, iPad의 배터리 상태와 Mac의 SSD 상태를 보여주고 기록하는 macOS 앱입니다.

아직 내려받을 수 있는 배포 파일이 없습니다. 사용하려면 직접 빌드해야 합니다.

## 하는 일

- **Mac:** 배터리의 성능 최대치, 사이클 수, 배터리 상태, 최대 충전 용량, 충전량을 보여줍니다. 내장 SSD의 제조사, 모델명, 수명 사용률, 누적 쓰기량, 누적 사용 시간, 전원 켜짐 횟수도 보여줍니다.
- **iPhone과 iPad:** USB 케이블로 연결하면 배터리의 성능 최대치, 사이클 수, 최대 충전 용량, 충전량을 보여줍니다. 저장 장치의 제조사, 모델명, 용량과 iPad의 셀룰러 지원 여부도 보여줍니다. 저장 장치의 수명 사용률과 누적 쓰기량은 읽을 수 없습니다. 기기에서 이 Mac을 신뢰해야 합니다.
- **기록:** 처음 측정했을 때, 주요 값이 바뀌었을 때, 그리고 하루에 한 번 기록합니다. 성능 최대치, 사이클 수, SSD 누적 쓰기량의 변화를 그래프와 표로 볼 수 있습니다.
- **분석:** 이 Mac 배터리의 전압, 전류, 충전량을 1분마다 기록해 최근 24시간, 7일, 30일의 그래프로 보여줍니다.
- **메뉴 막대:** 충전량, 성능 최대치, 사이클 수 중에서 고른 값을 아이콘 옆에 표시합니다.

앱이 실행 중일 때만 측정하고 기록합니다. 메뉴 막대 표시를 켜 두면(기본값) 창을 닫아도 계속 실행됩니다.

## 하지 않는 일

- 앱은 측정값과 기록을 어디에도 보내지 않습니다. 기록은 이 Mac에만 저장됩니다. 저장하는 항목과 삭제하는 방법은 [개인정보 안내](PRIVACY.md)에 있습니다.
- Wi-Fi로 연결된 iPhone과 iPad는 측정하지 않습니다.

## 값의 정확도

성능 최대치는 macOS나 기기가 알려주는 값입니다. 알려준 값이 없으면 최대 충전 용량을 설계 용량으로 나누어 계산하고 "(추정)"이라고 표시합니다. 추정값은 macOS나 기기가 표시하는 값과 다를 수 있습니다.

## 요구 사항

- 실행: macOS 14 이상, Apple Silicon Mac
- 빌드: Xcode 26 이상

## 빌드

저장소를 내려받은 뒤 처음 한 번 USB 라이브러리를 빌드합니다. 이 과정에서 소스 코드를 인터넷에서 내려받으며, 몇 분 걸릴 수 있습니다.

```sh
git clone https://github.com/luiseok/mintbattery.git
cd mintbattery
Scripts/build-usb-libs.sh
```

그런 다음 Xcode에서 `MintBattery.xcodeproj`를 열고 실행합니다.

개발자 팀이 없어도 빌드하고 실행할 수 있습니다. 자신의 인증서로 서명하려면 `Config/Local.xcconfig.example`을 `Config/Local.xcconfig`로 복사하고 팀 ID를 입력합니다.

테스트 방법은 [기여 안내](CONTRIBUTING.md)에 있습니다.

## 라이선스

코드는 [Apache License 2.0](LICENSE)으로 배포합니다.

민트배터리와 MintBattery라는 이름, 로고, 앱 아이콘, 메뉴 막대 아이콘은 이 라이선스에 포함되지 않습니다. 해당 파일은 `.github/images`, `MintBattery/AppIcon.icon`, `MintBattery/Assets.xcassets/MenuBarIcon.imageset`에 있습니다.

앱에 들어 있는 다른 소프트웨어에는 각자의 라이선스가 적용됩니다. 목록은 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.

민트배터리는 Apple의 제품이 아니며 Apple과 관련이 없습니다. iPhone, iPad, Mac, macOS는 Apple Inc.의 상표입니다.
