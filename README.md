# AI Limit

> [!WARNING]
> OpenAI, Anthropic, Google 등 서비스 제공사와 **관련 없는 비공식 개인 프로젝트**입니다. 일부 연결은 비공식 API를 사용하며, 서비스 약관에 따라 계정이 제한될 수 있습니다. 각 서비스의 약관을 확인하고 본인 책임으로 사용하세요.
>
> This is an **unofficial personal project**, not affiliated with OpenAI, Anthropic, Google, or any other provider. Some connections use unofficial APIs, and providers may restrict your account under their terms. Check each service's terms and use it at your own risk.

macOS 14 이상에서 개인 AI 구독과 코딩 도구의 **보고된 사용량**을 보여 주는 Swift 6 메뉴 막대 앱과 WidgetKit 확장입니다. 한국어·영어 UI(macOS 언어 설정을 따름), 라이트/다크/시스템 테마, **서비스별 여러 계정**, 계정별 연결 동의와 선택적 로컬 토큰 보기를 제공합니다.

**현재 검증 범위:** 9개 공급자의 합성 계약 fixture, 상태/보안/로컬 기록 회귀 테스트, unsigned 앱·확장 빌드, 실제 macOS 메뉴/설정 앱 실행을 검증했습니다. **Antigravity만 실제 `agy` 1.6.4 로그인으로 조회를 확인**했고 나머지 공급자의 실계정은 미검증입니다. Apple Team 서명을 사용한 실제 App Group 공유·WidgetKit 갤러리 등록은 미검증입니다.

**외부 앱 없는 직접 로그인:** Codex·Claude·Cursor·Copilot·Devin(이전 Windsurf)·Grok·Kiro의 자체 인증→사용량 조회 경로와 Perplexity의 앱 소유 웹 세션 연결을 구현했습니다. **Antigravity는 예외로 공식 CLI `agy`로만 조회합니다.** 나머지 서비스에는 공급자 CLI/에디터 설치, 다른 앱의 로그인 파일, 사용자의 GitHub App 등록이 필요하지 않습니다. 공개 네이티브 클라이언트와 내부 API를 사용하는 **비공식 연동**이며, 구현 존재·업체 정책·실계정 성공은 별개입니다.

## 빌드와 실행

외부 Swift package나 프로젝트 생성기는 필요하지 않습니다. `AILimit.xcodeproj`의 공유 scheme은 `AILimit`이며 local package를 참조합니다.

아래 unsigned 빌드는 **컴파일 검증용**입니다. 키체인에 실제 계정을 저장하거나 실사용 앱으로 실행하지 마세요. 실사용에는 아래의 로컬 인증서 서명 또는 Apple Team 서명을 사용하세요.

```sh
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test

# 앱 상태 흐름 테스트. 앱을 실행하지 않고 가짜 저장소·네트워크만 사용합니다.
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild test -project AILimit.xcodeproj -scheme AILimit \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO

env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project AILimit.xcodeproj -scheme AILimit \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath .build/xcode CODE_SIGNING_ALLOWED=NO build
```

### 메뉴 막대 앱을 로컬 인증서로 실행

**다시 빌드하기 전에 실행 중인 AI Limit을 종료하세요.** 실행 중인 번들을 덮어쓰면 서명과 실행 코드가 불일치할 수 있습니다.

```sh
# 사용 가능한 코드 서명 인증서를 확인하고 아래 인자를 실제 이름 또는 SHA-1로 교체합니다.
security find-identity -v -p codesigning
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  bash scripts/build-local-signed.sh "<인증서 이름 또는 SHA-1>"
open .build/local-signed/Build/Products/Debug/AILimit.app
```

스크립트는 앱·내장 확장·내부 라이브러리를 Xcode로 서명하고 `codesign --verify --deep --strict`로 검증합니다. 같은 인증서와 번들 ID를 계속 사용하세요. 인증서 생성·신뢰 변경·키체인 항목 삭제나 ACL 수정은 하지 않습니다.

Apple이 발급하지 않은 인증서로 서명하면 macOS가 키체인 승인을 빌드마다 따로 저장하므로, **새로 빌드한 뒤 한 번** 다시 묻습니다. 본인이 실행한 **AI Limit**의 요청인지 확인한 뒤 **항상 허용**을 선택하세요. 모든 계정의 로그인은 키체인 항목 하나에 저장되어 계정 수만큼 묻지 않습니다. 계정마다 항목을 따로 쓰던 이전 버전에서 업데이트하면 옮기는 동안 계정마다 한 번씩 물을 수 있습니다. 모든 앱에 접근을 허용하도록 키체인 설정을 바꾸지 마세요.

로컬 서명은 **메뉴 막대 앱용**입니다. 임시 entitlement에서 App Group만 제외하고 확장의 sandbox는 유지합니다. 원본 Apple Team용 entitlement는 변경하지 않으며, 로컬 빌드의 스냅샷은 앱 내부에만 저장됩니다. 실제 데스크톱 위젯 공유는 아래 **실제 위젯을 사용하기 위한 서명** 절차가 필요합니다.

Dock 아이콘 대신 메뉴 막대의 아이콘을 클릭하세요. **가장 적게 남은 한도**(예: `7%`)와 그 서비스의 로고가 표시되고, 계정을 고정하면 그 계정의 로고와 값이 표시됩니다. 표시할 계정이 없으면 계기판 아이콘이 나옵니다. 오른쪽 위 격자 아이콘(**사용량 대시보드**)으로 전체 화면을 열고, 계정 카드를 누르면 해당 계정 관리로 이동합니다. 연결이 없으면 **서비스 연결**로 시작합니다. `ailimit://settings`는 대시보드, `ailimit://provider/codex`는 서비스 관리, `ailimit://account/<로컬 연결 ID>`는 정확한 계정을 엽니다. 앱을 종료하면 백그라운드 수집도 종료됩니다.

메뉴에서 대시보드·계정·위젯 안내를 열면 메뉴 팝업을 먼저 닫아 대상 창을 가리지 않습니다.

### 사용량 중심 대시보드

- 첫 화면은 계정별 **5시간 한도·주간 한도·로컬 토큰·리셋·연결 상태** 카드입니다. 모든 화면의 기본 수치와 막대를 **남은 비율**로 통일했습니다. `80% 남음`이면 막대도 80%입니다. Codex는 응답의 실제 기간을 시간·주 단위로 표시하고, 기간이 없으면 5시간/주간으로 추정하지 않습니다.
- 메뉴 패널과 대시보드는 **계정별 남은 한도를 먼저**, 그 아래에 **이번 주 / 이번 달 토큰 총량·API 환산액(USD)**을 표시합니다. Mac 시간대로 월요일·매월 1일부터 현재까지, 읽기에 동의한 로컬 기록만 합산합니다. 같은 폴더를 여러 계정에 연결하거나 OMP 세션을 복사·분기해도 요청을 중복 합산하지 않습니다. 계정 한도 합계나 실제 청구액은 아닙니다. 로컬 연결이 없으면 반복되는 빈 수치 대신 선택 기능 안내와 연결 버튼을 표시합니다.
- **집계 기준**에서 단가 기준일·갱신 시각·미산정 요청 수를 확인합니다. 미지원 모델도 알려진 토큰 총량에는 포함하며, 표시 금액은 단가와 과금 항목이 확인된 요청의 소계입니다. 기록 없음·미연결·명시적 0을 구분하고, 읽기 누락은 `일부 기록`, 단가 누락은 `금액 일부`로 표시합니다.
- 주·월 집계는 OMP의 Codex/Claude 요청 기록과 Claude 기본 로그를 지원합니다. **Codex 기본 로그의 누적·상속 카운터는 주·월 합계에서 제외**하며 OMP 기록 연결을 안내합니다. 기존 최근 세션 카운터는 유지합니다. 주·월 모아보기는 메뉴 패널·대시보드 기능이며 위젯에는 표시하지 않습니다.
- 환산은 **2026-12-27 기준 표준·글로벌 API 토큰 단가**로 과거 로컬 기록까지 다시 계산한 비교용 추정액입니다. 실제 과거 요금·구독 결제액·도구 추가요금·세금·할인·Fast/Batch/지역 가산을 재현하지 않습니다. Claude 캐시 TTL이 없으면 기본 5분 쓰기 단가를 가정하고, 1시간 부분이 기록된 경우 이를 구분합니다. OpenAI 캐시 쓰기는 30분 단가를 가정합니다. 지원 모델 ID와 요청별 긴 문맥 단가는 `APIPriceCatalog.swift`에 명시되어 있습니다. 출처: [OpenAI](https://developers.openai.com/api/docs/pricing), [Claude](https://platform.claude.com/docs/en/about-claude/pricing).
- 정상은 청록, 한도 임박은 주황, 소진·초과는 빨강이며 단계마다 다른 아이콘을 함께 표시합니다. 소진된 한도는 막대 바탕도 붉게 표시합니다. 알 수 없는 값과 무제한에는 가짜 0%/100% 막대를 만들지 않습니다. 상세에서는 원본 사용률과 초과분도 확인할 수 있습니다.
- 연결된 로컬 토큰은 구독 한도와 구분해 표시합니다. **이 Mac 최근 세션** 또는 **오늘/최근 7일 로컬 기록**의 실제 관찰값이며, 한도 퍼센트를 토큰 수로 변환하지 않고 없는 total을 입력·출력 합계로 만들지 않습니다. **로컬 기록 연결**에서 Codex/Claude·출처·대상 계정을 선택하거나 계정 관리 → **로컬 기록 · 별도 읽기 동의**에서 폴더를 연결합니다. 현재 원격 계정의 전체 사용량과 동일하다고 가정하지 않습니다.
- 리셋은 **`2시간 15분 후 리셋 (15:30)`**처럼 상대 시간과 실제 시각을 함께 표시합니다. 시각은 Mac의 현지 시간대·24시간제로 표시하고, 다른 날이면 월·일도 붙입니다. 작은 위젯도 같은 줄에 상대 시간과 시각을 표시합니다. 시각이 없으면 날짜와 `시각 알 수 없음`, 이미 지났으면 `리셋 지남 · 갱신 필요`로 표시하며 정확한 전체 날짜는 상세·툴팁에 유지합니다.
- 리셋 정밀도는 안내 문구와 별도로 저장합니다. 설명이 붙은 정확한 타임스탬프는 시각을 유지합니다. 날짜 전용 값은 `YYYY-MM-DD` 그대로 저장·표시하여 시간대 변경으로 날짜가 밀리지 않으며, 해당 현지 날짜가 끝난 뒤에만 리셋 경과로 판정합니다. 근사값·정밀도 미확인 값에는 정확한 시각이나 경과 시점을 만들지 않습니다. 기존 15분 경과 표시는 그대로 적용됩니다. 이전 날짜 전용 캐시에 원래 달력 날짜가 없으면 다음 정상 조회까지 날짜 갱신 안내를 표시합니다.
- **Codex 리셋권:** 메뉴 카드와 위젯에는 남은 개수, 클릭한 상세에는 각 리셋권의 사용기한을 표시합니다. 한도 리셋 시각·크레딧 잔액과는 별개입니다. 직접 로그인과 CLI 연결을 지원하며, 서버가 정보를 주지 않으면 `정보 없음`/`—`로 표시하고 0개로 추정하지 않습니다. 상세가 일부만 제공되면 나머지 개수의 기한 미제공을 안내합니다. 기한이 지난 캐시는 이전 관찰값으로 표시하며 임의 차감하지 않습니다. **조회 전용**으로 리셋권을 사용하거나 구매하지 않습니다.
- 위젯은 서비스 로고와 계정명을 먼저 표시하고(자리가 있으면 서비스 이름도 표시) 리셋권·관찰 상태를 분리합니다. 긴 이름은 가운데를 줄이며 전체 계정명과 공급자는 도움말·접근성 설명에 유지합니다. 로컬 토큰 수는 축약 표기하고 일부 기록·오래됨·읽기 오류는 별도 기호로 알립니다. 긴 입출력 표기도 이웃 계정으로 넘치지 않으며, 생략하지 않은 값과 상태는 도움말·접근성 설명에 남깁니다.
- 메뉴와 대시보드는 **소진 → 임박 → 나머지** 순으로 계정을 보여 줍니다. 같은 단계에서는 기본 순서를 유지해 수치가 바뀔 때마다 카드가 움직이지 않습니다.
- 메뉴 패널은 계정이 하나면 440pt 1열, 둘 이상이면 740pt 2열이며 높이는 내용에 맞춥니다. 화면보다 길면 스크롤하고 아래에 계정이 더 있다고 표시합니다. 대시보드는 기본 창에서 3열입니다.
- 왼쪽 목록에서 서비스별 상태와 가장 적게 남은 한도를 확인합니다. 같은 서비스에 계정이 둘 이상이면 계정마다 한 줄씩 표시합니다. 저장하지 않은 계정 이름이 있으면 다른 계정으로 이동하기 전에 저장할지 묻습니다.
- 단축키: **⌘R** 새로고침(대시보드·메뉴는 전체, 계정 화면은 해당 계정), **⌘,** 앱 설정.
- 대시보드 상단의 간결한 통계는 등록된 계정 수, 사용량을 확인한 적이 있는 계정 수, 연결 확인이 필요한 계정 수입니다. 빈 대시보드에는 의미 없는 0개 통계를 표시하지 않으며, 계정 한도 합계나 수집하지 않은 추세를 만들지 않습니다.
- 계정 카드 → **계정 관리**에서는 상세 사용량과 현재 상태에 맞는 복구 동작을 먼저 보여 줍니다. 직접 로그인·수동 세션·CLI에 맞는 안내로 이동하며, 실패한 계정만 다시 조회하거나 서비스에서 확인할 수 있습니다. 재시도 유예 중에는 해당 시각을 표시하고 새 조회를 막습니다. 기존 계정의 **로그인 관리 · 재연결**, **로컬 기록 · 별도 읽기 동의**는 필요할 때 펼칩니다.
- 카드 상단에서 연결 상태와 원래 관찰 시각을 확인합니다. 새로고침 실패·재로그인 필요 시 이전 관찰값은 회색으로 유지하고, 15분 경과·리셋 경과도 별도로 표시합니다. 이전 수치를 임의로 초기화하거나 현재 정상값처럼 강조하지 않습니다. 날짜 전용 리셋의 날짜·정밀도는 상세와 접근성 설명에서 중복하지 않습니다.
- 왼쪽 아래 **화면 모드**에서 시스템·라이트·다크를 선택합니다. 위젯도 기간별 남은 한도와 로컬 토큰을 함께 표시하며, 표시되지 않은 계정 수는 첫 행 계정명 오른쪽의 `+N`으로 표시합니다.
- 계정 삭제를 위해 진행 중 조회를 기다리는 동안 변경한 화면 모드도 보존합니다.

### 한도 추이

계정 상세에서 최근 24시간·7일·30일의 남은 비율을 그래프로 봅니다. 앱이 실행 중일 때 확인한 값만 기록하며, 앱이 꺼져 있던 구간은 선을 잇지 않습니다. 값이 1%p 이상 달라지거나 30분이 지났을 때만 저장하고 30일이 지나면 지웁니다.

### 앱 설정

왼쪽 아래 **앱 설정**에서 다음을 바꿉니다. 알림과 자동 실행은 기본으로 꺼져 있습니다.

- **자동 갱신 주기:** 1·3·5·10분. 저전력 모드에서는 10분 이상 간격으로 조회합니다. 오프라인이면 자동 조회를 멈췄다가 연결되면 바로 다시 조회합니다.
- **업데이트 확인:** 누를 때만 GitHub의 공개 릴리스를 확인합니다. 자동으로 확인하거나 설치하지 않습니다.
- **진단 기록 내보내기:** 연결 문제를 찾기 위한 텍스트 파일입니다. 앱을 켠 뒤의 요청 주소·상태 코드·응답 항목 이름과 공급자별 연결 상태만 담습니다. 토큰·쿠키·계정 이름·사용량 값은 담지 않으며 자동으로 전송하지 않습니다. 응답 형식 오류가 나면 이 파일에서 달라진 항목을 확인하세요.

한도 알림과 자동 실행은 다음과 같이 동작합니다.

- **임박·소진 알림:** 한도가 10% 이하로 남거나 모두 소진되면 단계마다 한 번 알립니다. 새 주기가 시작되면 다시 알립니다.
- **리셋·회복 알림:** 임박·소진했던 한도가 리셋되거나 20% 이상으로 회복되면 알립니다. 여유 있던 한도의 리셋은 알리지 않습니다.
- 알림을 켤 때만 macOS 알림 권한을 요청합니다. 켠 시점이나 계정을 처음 조회한 시점에 이미 임박·소진한 한도는 알리지 않습니다. 조회 실패나 이전 관찰값으로는 알리지 않습니다.
- 알림에는 계정 이름·한도 이름·남은 비율·리셋 시각이 표시되며, 누르면 해당 계정을 엽니다. 한 계정의 알림은 최신 내용으로 바뀝니다.
- 앱이 실행 중일 때 자동 조회에서 확인한 변화만 알립니다. 앱을 종료하면 알림도 오지 않습니다.
- **로그인할 때 AI Limit 실행:** 현재 위치의 앱을 macOS 로그인 항목에 등록합니다. 시스템 설정에서 허용이 필요하면 안내합니다. 앱을 옮겼다면 껐다가 다시 켜세요.

### 실제 위젯을 사용하기 위한 서명

1. Xcode Settings → Accounts에서 본인의 Apple 개발 계정을 준비하세요.
2. 앱과 `AILimitWidgets` target에 **동일한 실제 Development Team**을 지정하세요.
3. 두 entitlement와 Info.plist의 App Group은 `$(DEVELOPMENT_TEAM).dev.bazzi.ai-limit.shared`입니다. 해당 팀의 macOS App Group 권한과 provisioning/signing 설정을 두 target에 일치시키세요.
4. 서명 빌드에서는 `CODE_SIGNING_ALLOWED=NO`를 제거하고 `DEVELOPMENT_TEAM=<실제 Team ID>`를 전달하세요. 전역 `xcode-select`는 변경할 필요가 없습니다.
5. containing app을 한 번 실행한 뒤 macOS 데스크톱의 **위젯 편집**에서 AI Limit을 추가하세요.

앱은 외부 CLI 실행을 위해 sandbox를 사용하지 않습니다. 확장만 sandbox를 사용하며 Shared 모듈만 링크합니다. App Store 배포용 구성이 아닙니다. 직접 외부 배포에는 별도의 적합한 Apple 배포 서명/공증 절차가 필요합니다. 로컬 자체 서명 인증서는 Apple Team의 App Group 접근 검증을 대신하지 않습니다.

설정의 **위젯 추가 및 공유 안내** 또는 메뉴의 **위젯 안내**는 연결 유무와 관계없이 열 수 있습니다. 마지막 저장 결과를 **공유 저장 성공 / 앱 내부에만 저장됨 / 저장 실패**로 구분하며, 아직 저장 결과가 없으면 경로 접근 여부만 안내합니다. App Group이 없으면 앱 내부 fallback에 저장하지만 확장은 이 경로를 읽지 않습니다. 공유 저장 성공도 실제 WidgetKit 등록이나 즉시 갱신을 보증하지 않습니다.

## 배포 빌드

`scripts/build-release.sh`는 Release 앱을 보관하고 Developer ID로 서명한 뒤 공증·스테이플·Gatekeeper 확인까지 진행합니다. Release 구성에는 Hardened Runtime과 dSYM이 켜져 있습니다. Apple Developer Program의 **Developer ID Application** 인증서가 필요하며 이 경로는 아직 실제 인증서로 검증하지 않았습니다.

```sh
# 공증 자격 증명은 한 번만 키체인에 저장합니다.
xcrun notarytool store-credentials "ai-limit-notary"
bash scripts/build-release.sh <Team ID> "ai-limit-notary"
```

결과는 `.build/release`에 저장됩니다. 버전은 `App/Info.plist`와 `WidgetExtension/Info.plist`의 `CFBundleShortVersionString`을 함께 올리고 같은 번호의 `v0.0.0` 태그로 릴리스를 만드세요. **업데이트 확인**이 이 태그를 읽습니다. push와 PR에서는 GitHub Actions가 서명 없는 빌드와 전체 테스트를 실행합니다.

## 연결 가능한 서비스

| 서비스 | 연결 방식 | 표시하는 관찰값 |
|---|---|---|
| Codex 계정 한도 | 브라우저 OAuth PKCE | 한도별 사용률·리셋·플랜·제공된 크레딧 |
| Claude | 브라우저 OAuth PKCE, **정책 제한 주의** | 5시간·주간·모델별 한도·리셋 |
| Antigravity | 공식 CLI `agy usage --json`, 직접 로그인 없음 | 모델 그룹별 5시간·주간 한도의 잔여율·리셋 |
| Cursor | 브라우저 PKCE 승인 + token polling | 현재 청구 기간 포함 사용량·USD 한도·pool 사용률 |
| GitHub Copilot | Device OAuth, 개발자 앱 등록 불필요 | 내부 quota API의 플랜·잔여 한도·제공된 크레딧·리셋 |
| Devin(이전 Windsurf) | Devin 브라우저 PKCE, 계정 호환성 조건부 | Codeium seat의 일간·주간 잔여율·리셋·플랜 |
| Perplexity | 앱 전용 임시 WKWebView 웹 세션, **OAuth 아님** | 크레딧 금액 잔액·당기 사용·구매·grant·갱신일 |
| Grok | xAI Device OAuth | Build/통합 크레딧 사용률·기간·제공된 추가 사용 USD 금액 |
| Kiro | AWS Builder ID Device Flow | 실제 월간·무료 체험·보너스 크레딧·리셋 |

**ChatGPT 일반 채팅과 Gemini 웹앱의 자동 연결은 이 앱의 9개 공급자 범위에 포함되지 않습니다.** 서비스 열기만 제공합니다. Gemini 웹 quota RPC 구현은 공개 소스에서 발견됐지만 자체 웹 로그인 연결은 별도 검증이 필요합니다. Codex 숫자를 ChatGPT 채팅 한도로, Antigravity 숫자를 Gemini 웹앱 한도로 표시하지 않습니다.

### 여러 계정 연결

1. 대시보드의 **계정 추가**에서 서비스를 선택합니다. 또는 왼쪽 **계정 관리**에서 Codex 등을 선택한 뒤 **계정 추가**를 누릅니다.
2. `개인`, `업무`처럼 구분할 **계정 이름**을 입력하고 로그인 동의 후 로그인합니다. 새 계정은 실제 quota 확인에 성공한 뒤 저장됩니다.
3. 기존 연결은 유지됩니다. 계정 관리의 **계정** 선택기로 전환하고, 저장된 이름은 **이름 저장**으로 변경합니다.
4. **새로고침·재로그인·계정 삭제·메뉴 막대 고정**은 선택한 계정에만 적용됩니다. 메뉴에는 같은 공급자의 계정도 별도 카드로 표시하고, 위젯 편집에서도 계정을 개별 선택합니다.

Codex 브라우저가 기존 OpenAI 계정으로 자동 로그인한다면 브라우저에서 OpenAI 로그아웃 후 추가할 계정으로 다시 로그인하세요. 이미 저장한 AI Limit 연결은 유지됩니다. 확인되지 않은 계정 선택용 OAuth 파라미터나 다른 앱의 인증 저장소를 사용하지 않습니다.

Codex는 알려진 workspace ID와 subject가 모두 같거나 같은 토큰인 중복 연결을 거절합니다. 같은 조직의 다른 구성원은 workspace ID만 같다는 이유로 거절하지 않습니다. 기존 계정 재로그인에서 알려진 workspace/subject가 바뀌면 기존 연결을 유지하고 새 계정 추가를 안내합니다. 신원 필드가 없는 계정을 임의로 동일인으로 판단하지 않으며, 계정 이름은 사용자가 정한 표시용 이름입니다.

다른 서비스도 재로그인에서 확인한 신원(Claude 계정·조직, GitHub 사용자, Devin 사용자·조직, Kiro 프로필, Cursor·Grok 토큰의 사용자, Perplexity 이메일)이 저장된 계정과 다르면 기존 연결을 유지합니다. 저장된 신원이나 새 신원을 알 수 없거나 고급 수동 세션·CLI로 바꾸는 경우에는 비교하지 않습니다. 중복 연결 거절은 Codex에만 적용합니다.

이전 단일 연결은 **기본 계정**으로 유지됩니다. 기존 Keychain 키·snapshot ID·메뉴 고정·위젯 선택을 보존하며, 마이그레이션 때문에 토큰을 읽거나 복사하지 않습니다. 새 계정에는 별도 UUID를 부여합니다. 삭제된 위젯 계정은 다른 계정으로 자동 대체되지 않습니다.

CLI 모드는 선택한 도구의 현재 로그인 저장소를 사용합니다. 서로 다른 Codex CLI 계정을 표시하려면 각 계정에 **서로 다른 CODEX_HOME**을 직접 지정하세요. 같은 저장소를 두 번 선택해도 별도 원격 계정으로 바뀌지 않습니다. 직접 OAuth 연결은 CLI 저장소가 필요하지 않습니다.


### CLI 연결

기존에 설치·로그인한 도구가 있는 사용자를 위한 **선택적 읽기 전용 연결**입니다. 설정에서 `고급: 기존 CLI / 수동 세션 연결`을 켜면 입력이 보입니다. Antigravity는 이 방식만 지원하므로 입력이 항상 보입니다. 기본 직접 로그인은 이 도구를 사용하지 않습니다. 기존 CLI/수동 연결을 자동 변환하거나 토큰을 추출하지 않으며, 사용자가 새 로그인·quota 검증을 완료하면 교체합니다.

- Codex 조회: `-s read-only -a never app-server`; initialize → initialized → account/read → account/rateLimits/read. API-key 계정은 개인 구독 조회로 인정하지 않습니다. 별도 `CODEX_HOME`은 직접 선택했을 때만 조회에 전달합니다. `account/login/start`는 더 이상 호출하지 않습니다.
- Antigravity: `--version`과 [`usage --json`](https://antigravity.google/docs/cli/commands/usage)만 실행합니다. `agy` 1.5.22 이상이 필요합니다. 이 명령은 매번 Google에서 값을 새로 받아오므로 자동 조회는 갱신 주기 설정과 관계없이 최소 10분 간격이며, **새로고침**은 바로 조회합니다. `agy`에 로그인된 계정 하나의 한도만 볼 수 있습니다.
- Copilot 기존 모드: 사용자가 이미 로그인한 `gh`를 선택하면 `gh api --include`로만 조회합니다. 자체 OAuth 모드는 `gh`를 사용하지 않으며 기존 토큰을 추출하지도 않습니다.
- Kiro: `chat --no-interactive /usage`; 일반 pipes만 사용하며 PTY나 credential DB를 읽지 않습니다.

선택한 실행 파일이 없어지면 다시 선택해야 합니다. 다른 실행 파일로 몰래 대체하지 않습니다. 계정 이름이 응답에 없으면 **선택한 CLI 로그인 계정**으로만 표시합니다.

### 직접 로그인 절차

1. 계정 관리에서 **로그인하여 연결** 또는 **로그인 관리 · 재연결**을 펼치고 해당 정책·계정·권한 제약을 읽습니다.
2. 비공식 연동 동의 후 **서비스 이름 + 로그인**을 누릅니다. GitHub App 등록은 필요하지 않습니다.
3. 브라우저 PKCE는 열린 공급자 로그인 화면을 사용합니다. Copilot·Grok·Kiro는 이 창에서 요청한 기기 코드만 승인하세요. 네이티브 클라이언트 ID를 사용하므로 승인 화면의 앱 이름은 AI Limit와 다를 수 있고, 승인 권한은 사용량 읽기보다 넓을 수 있습니다.
4. Perplexity는 앱이 소유한 **임시 웹 창**에서 로그인합니다. Google/Apple의 내장 브라우저 제한이나 기업 SSO/Cloudflare로 거부될 수 있습니다. 외부 브라우저 쿠키를 가져오는 대체 경로를 자동 실행하지 않습니다.
5. 로그인 후 **실제 quota 조회까지 성공해야** 선택한 연결을 저장합니다. 기존 계정과 다른 계정은 그때까지 유지합니다. **인증 취소**·대시보드 복귀·설정 창 닫기·서비스/계정 전환·앱 정상 종료는 진행 중 인증을 취소하며, 이미 시작한 저장 transaction은 마칩니다.
6. **계정 삭제**는 해당 계정의 앱 Keychain·설정과 공유·앱 내부 snapshot 사본 모두에서 삭제입니다. 사본 정리에 실패하면 알리고 **표시 정리 다시 시도**를 제공하며, 앱을 다시 시작할 때도 남은 표시를 정리합니다. 다른 계정은 유지합니다. 공급자에서 승인한 권한은 해당 서비스의 계정 설정에서 별도로 철회하세요.

이전 **등록형 GitHub App + 개인 billing API** 경로는 제거했습니다. 해당 연결을 사용했다면 Copilot 화면에서 다시 로그인하세요. 기존 토큰을 다른 클라이언트 토큰으로 재해석하지 않습니다. 새 연결은 `/copilot_internal/user`의 quota이며, 이전 월간 총 사용/할인/순 청구 보고서와 섞지 않습니다.

### Antigravity에 직접 로그인이 없는 이유

[Antigravity 약관](https://antigravity.google/terms) 6조는 Antigravity의 OAuth 토큰을 공식 프로그램 밖의 타사 앱에서 직접 쓰는 것을 금지하고, 수정하지 않은 CLI를 헤드리스 모드로 실행하는 것은 허용합니다(2026-12-29 확인). 그래서 앱은 Google 로그인과 내부 API 호출을 제공하지 않으며, 네트워크 허용 목록에도 Google 주소가 없습니다.

이전 버전에서 Google로 로그인했다면 앱을 처음 실행할 때 해당 연결을 끄고 앱 전용 Keychain의 토큰을 지웁니다. 계정 이름·메뉴 고정·위젯 선택은 유지되며 `agy`로 다시 연결할 수 있습니다. 승인한 권한은 [Google 계정의 연결된 앱](https://myaccount.google.com/connections)에서 직접 해제하세요. 이전에 만든 `~/Library/Application Support/AI Limit/antigravity-oauth.json`은 더 이상 사용하지 않으므로 삭제해도 됩니다.

### 인증 수명과 보안 경계

- PKCE S256, 암호학적 난수 state/verifier, loopback의 정확한 host/port/path/state와 단일 code를 검증합니다. listener는 **127.0.0.1**에만 bind하며 제한 시간·취소·잘못된 callback·점유된 포트를 처리합니다. 브라우저를 열기 전에 listener가 준비됩니다.
- callback: Codex `http://localhost:1455/auth/callback`, Claude `http://localhost:53692/callback`, Devin `http://127.0.0.1:57891/callback`. Cursor는 callback listener 대신 공급자의 승인 polling을 사용합니다.
- Device Flow는 서버 lifetime 내에서 pending/slow_down을 처리하며 무기한 기다리지 않습니다. 기기 코드와 callback code는 설정·snapshot에 저장하지 않습니다.
- access/refresh 토큰·반환된 만료·계정/project/클라이언트 등록 정보는 앱 전용 Keychain 레코드에만 보관합니다. provider binding을 검증하고, 알려진 만료 120초 전부터 갱신합니다. 회전된 refresh는 quota 조회 전에 저장해 quota 실패로 잃지 않습니다.
- refresh가 없는 웹/Devin 세션은 실제 알려진 만료에서 재로그인합니다. 알 수 없는 수명을 임의 30일·영구 토큰으로 만들지 않습니다. Copilot의 실제 비만료 토큰은 허용합니다.
- Perplexity는 nonpersistent WKWebsiteDataStore만 사용합니다. 허용된 Secure/HttpOnly session cookie와 연속 chunk를 선별하고 `/api/auth/session`으로 검증합니다. 성공·취소·실패 후 해당 임시 창의 데이터만 정리합니다.
- 계정별 single-flight, 작업 취소 후 drain, generation 검증이 연결 교체/삭제 뒤 늦은 quota 응답의 복구를 막습니다. 새 연결 검증 중 token 회전은 해당 계정의 메모리에 격리되어 기존 연결이나 다른 계정을 덮어쓰지 않습니다.

### 구현 근거와 서비스별 제한

2026-09-28 공개 소스 조사, 2026-09-29 구현 검증 기준입니다. 아래는 **기술 구현 근거**이지 공급자 승인이나 실계정 성공 보증이 아닙니다. 사용자의 token/secret을 공개 클라이언트 식별자와 혼동하지 않습니다.

| 서비스 | 인증·조회 구현 근거 | 제한 |
|---|---|---|
| Codex | [OpenCode PKCE](https://github.com/anomalyco/opencode/blob/7945de208964a49300d7f770d1a71d078db9a4c4/packages/opencode/src/plugin/openai/codex.ts), [wham usage](https://github.com/steipete/CodexBar/blob/22fbf3559024c9106e3f59847f86e490cafce87b/Sources/CodexBarCore/Providers/Codex/CodexOAuth/CodexOAuthUsageFetcher.swift) | 개인 Codex 구독, ChatGPT 일반 채팅과 별개 |
| Claude | [pi-mono PKCE](https://github.com/badlogic/pi-mono/blob/11894012dd461232eb075bc890538b6866860a10/packages/ai/src/auth/oauth/anthropic.ts), [직접 usage 구현](https://github.com/flukelaster/LLM-Usage-Widget/tree/4e9ba459dff930af19d325dab4443892c4f2ce9b/Sources/UsageWidget/Providers/Claude) | [Anthropic 정책](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use)은 타사 Claude.ai 로그인 제공을 명시적으로 제한. 구현됐다는 사실이 허가를 뜻하지 않음 |
| Antigravity | [공식 `agy usage` 문서](https://antigravity.google/docs/cli/commands/usage), [약관 6조](https://antigravity.google/terms) | 공식 CLI 실행만 사용. 직접 인증·내부 API 없음 |
| Copilot | [Device Flow](https://github.com/steipete/CodexBar/blob/22fbf3559024c9106e3f59847f86e490cafce87b/Sources/CodexBarCore/Providers/Copilot/CopilotDeviceFlow.swift), [internal quota](https://github.com/steipete/CodexBar/blob/22fbf3559024c9106e3f59847f86e490cafce87b/Sources/CodexBarCore/Providers/Copilot/CopilotUsageFetcher.swift) | 공개 클라이언트 재사용·내부 endpoint, 플랜별 반환 필드 차이 |
| Kiro | [Quotio 자체 인증](https://github.com/nguyenphutrong/quotio/blob/e0ad2858e8cf25240f7736c955491004288dc12c/Packages/QuotioCore/Sources/QuotioInfrastructure/Accounts/MonitorOAuthAuthorizer.swift), [현재 management client](https://github.com/hj01857655/kiro-account-manager/blob/4c3a8d959514c27d1d092b22cd9a4695fb812dee/src-tauri/src/clients/kiro_client.rs) | Builder ID / us-east-1 경로. 소셜 전용·기업 IdC 계정 지원으로 확대하지 않음. 실제 받은 profile ARN만 사용 |
| Cursor | [pi-cursor PKCE](https://github.com/Rahularya01/pi-cursor/blob/7a2ab5e43911b173320bfe06b6ea0cd0ad7a6f76/src/auth/oauth.ts), [동일 토큰 quota](https://github.com/Rahularya01/pi-cursor/blob/7a2ab5e43911b173320bfe06b6ea0cd0ad7a6f76/src/usage.ts) | 표준 Device Flow로 부르지 않음. 미제공 플랜/사용률을 Pro/0%로 추정하지 않음 |
| Grok | [xAI 공식 인증](https://github.com/xai-org/grok-build/tree/f0e3be1100ef5252488e3be8bb0e91cf68d8c305/crates/codegen/xai-grok-login/src), [동일 토큰 billing·USD cents](https://github.com/xai-org/grok-build/blob/f0e3be1100ef5252488e3be8bb0e91cf68d8c305/crates/codegen/xai-grok-shell/src/extensions/billing.rs) | Build/통합 크레딧이며 모든 Grok 웹 메시지 제한은 아님. 공식 client의 권한은 read-only가 아님 |
| Devin(이전 Windsurf) | [Devin PKCE](https://github.com/router-for-me/CLIProxyAPI/blob/acdace936fa7df2905500c7f5e0a97d683138dea/sdk/auth/devin.go), [동일 session→seat quota](https://github.com/router-for-me/CLIProxyAPI/blob/acdace936fa7df2905500c7f5e0a97d683138dea/internal/auth/devin/record.go) | 모든 기존 Windsurf 계정 호환성 미확인. 조직/이전 상태에 따라 거부될 수 있음. Devin 클라우드 작업 잔액 아님 |
| Perplexity | [자체 웹 로그인과 session](https://github.com/can1357/oh-my-pi/blob/cbe9bc206d07c4395ff465623e229d279d0dd437/packages/ai/src/registry/oauth/perplexity.ts), [credit consumer](https://github.com/steipete/CodexBar/blob/22fbf3559024c9106e3f59847f86e490cafce87b/Sources/CodexBarCore/Resources/Plugins/perplexity.js) | 두 경로를 앱에 연결했으나 실계정 미검증. 내장 브라우저 SSO·Cloudflare·별도 HTTP session 제약. credit ≠ Pro 검색 횟수 |

Gemini 웹에는 [쿠키 기반 quota RPC](https://github.com/HanaokaYuzu/Gemini-API/blob/8c5b1dcbf54ecf093551cc20bd25cef438190ba8/src/gemini_webapi/client.py#L824-L911)가 있으므로 “기술적으로 자동 조회 불가능”이라고 단정하지 않습니다. 현재 앱의 지원 범위에는 추가하지 않았습니다. [개인용 Gemini CLI/Code Assist 종료](https://developers.google.com/gemini-code-assist/docs/deprecations/code-assist-individuals)는 Gemini 웹의 종료나 기업용 계정의 일괄 종료와 다릅니다.

### 고급 수동 웹 세션 연결

직접 로그인과 별도로 고급 연결을 선택한 경우에만 사용하는 절차입니다. 서비스 링크에서 로그인한 뒤 개발자 도구 **Network**에서 본인의 사용량 요청 **Cookie header**를 직접 복사하세요. 외부 사이트나 채팅에 비밀을 보내지 마세요. 다른 앱/브라우저의 저장소를 앱이 자동 탐색하지 않습니다.

- Claude: 수동 `sessionKey`는 OAuth 토큰과 다른 인증입니다. 이 필드에는 API 키/Claude Code OAuth를 받지 않고, 여러 조직을 임의 선택하지 않습니다. 이 경로도 Anthropic의 타사 세션 중개 허가를 의미하지 않습니다.
- Cursor: 본인 usage-summary 요청의 Cookie header를 입력합니다.
- Perplexity: 허용된 authjs/next-auth session family의 Cookie를 입력합니다. `.0`, `.1` 등 조각은 0부터 빠짐없이 포함해야 합니다. 여러 family 중 첫 완전한 family만 전송합니다.
- Devin(이전 Windsurf): 본인의 Application/Storage에서 `devin_session_token`, `devin_auth1_token`, `devin_account_id`, `devin_primary_org_id`를 직접 복사해 **정확히 이 네 필드**의 JSON을 입력합니다. 여러 줄 입력은 **입력 내용 보기**를 켜서 사용할 수 있습니다.
- Grok: 본인의 `grok login`이 생성한 `~/.grok/auth.json`에서 `https://auth.x.ai::<client-id>` 항목의 **key bearer 값만** 직접 가져옵니다. 파일 전체·refresh_token·`xai-` API 키·Cookie는 입력하지 마세요. 앱은 이 파일을 읽거나 갱신하지 않습니다.

세션은 읽기보다 넓은 계정 권한을 가질 수 있습니다. 만료되면 사용자가 새 값을 입력해야 합니다. 연결 테스트가 실패하면 기존 연결과 Keychain 값은 교체하지 않습니다. 서비스 변경/접속 제한 시 해당 계정만 실패 상태가 됩니다. Grok가 기간만 제공하면 사용률을 만들어 내지 않고 서비스 확인/재연결 안내를 표시합니다.

## 숫자의 의미

- 없는 값과 `0`을 구별합니다. 알려진 used/positive limit 또는 명시된 percent만으로 비율을 계산합니다.
- 표시용 잔여율과 bar는 0–100 범위로 제한하며 원본 관찰값은 바꾸지 않습니다. 110% 사용이면 요약은 `초과 0% 남음`, 상세는 `110% 사용 · 10%p 초과`도 표시합니다.
- 잔액만 있고 한도가 없으면 bar를 만들지 않습니다. 무제한은 응답이 명시한 경우에만 표시합니다.
- Claude/Cursor의 확인된 cents 금액은 100:1로 환산합니다. 통화가 없는 Claude 금액은 표시하지 않습니다.
- Perplexity는 cents 기반 **크레딧 금액**을 100:1로 환산합니다. USD나 토큰으로 추정하지 않고, grant별 소진 순서/사용률도 만들지 않습니다.
- Grok onDemand/prepaid 값은 공식 동일 REST decoder의 `Cent = USD cents` 근거에 따라 100:1로 USD 환산합니다. 포함 크레딧 사용률과 분리하며 period-only 응답은 사용량 미제공입니다.
- Copilot premium/chat `credits_used`는 같은 pool일 수 있으므로 더하지 않습니다. placeholder 0/0이나 누락 quota를 무제한/100% 잔여로 바꾸지 않고, 반환된 단위와 플랜별 필드만 표시합니다.
- 서로 다른 공급자·계정의 한도를 합산하거나 평균내지 않습니다. 메뉴 막대에는 모든 계정 중 **가장 적게 남은 한도 하나**의 남은 비율만 표시하고, 계정을 고정하면 그 계정에서 가장 적게 남은 한도를 표시합니다. 소수점은 버리고 1% 미만은 `<1%`로 표시합니다. 15분이 지났거나 리셋이 지난 값은 표시하지 않으며, 고정한 계정에 현재 값이 없거나 잔액만 제공되면 `—`로, 무제한이면 `무제한`으로 표시합니다. 계정과 한도 이름은 VoiceOver로 읽습니다.

### 선택적 로컬 토큰

웹/CLI quota와 **별개로, 계정마다** 폴더 읽기 동의를 받습니다. 웹 계정 연결 없이도 사용할 수 있고, 웹 계정과 로그 계정이 같다고 가정하지 않습니다. 새 계정에는 다른 계정의 폴더·동의를 복사하지 않습니다. 파일 캐시와 실패 시 이전 관찰은 계정·공급자·폴더·기록 종류별로 격리합니다. 새 종류/폴더를 선택하면 기존 로컬 기록 연결을 교체합니다.

**로컬 기록 연결**에서는 서비스(Codex/Claude), 서비스 기본 기록/OMP, 기존 계정/새 로컬 전용 계정을 명시적으로 선택합니다. 탐색만으로 로그인·폴더 읽기를 시작하지 않습니다. 새 로컬 전용 계정은 원격 로그인 없이 폴더 선택·읽기 동의 후 저장하며, 미저장 이름을 버려야 하는 이동은 먼저 확인합니다.

선택을 마치면 해당 폴더 선택 영역을 펼쳐 스크롤하고 기본 컨트롤에 포커스를 요청합니다. 버튼·토글의 키보드 포커스는 macOS의 **키보드 탐색** 설정을 따르며, 보조 기술 포커스도 시스템 설정을 존중합니다. 앱에서 사용자 전역 설정을 변경하지 않습니다.

**로컬 기록 연결 해제**는 확인한 계정의 읽기 동의·로컬 표시만 철회합니다. 원격 로그인·마지막 한도 관찰·재시도 시각·계정 이름·메뉴 고정·다른 계정·원본 파일은 유지합니다. 같은 기록을 다른 계정에서 계속 읽는다면 중복 제거된 주·월 합계도 유지됩니다. 동의 저장에 실패하면 기존 연결을 유지하고, 동의 철회 후 캐시 정리에 실패하면 읽기는 중단한 채 **표시 정리 다시 시도**를 제공합니다. 재시도는 저장된 표시만 다시 쓰며, 그사이 새로 연결한 폴더와 동의는 바꾸지 않습니다.

- Codex: `~/.codex`를 선택하면 `sessions`, `archived_sessions`만 읽습니다. 전체 파일에서 가장 최근의 유효 세션 누적 token_count **하나**를 표시합니다. 100→150은 250이 아니라 150입니다. 상속 문맥이 포함될 수 있고 계정/오늘/주간 총량으로 합산하지 않습니다. total은 제공된 total_tokens만 사용합니다.
- Claude: `~/.claude/projects`를 선택합니다. request/message ID로 중복을 제거하고 최종 complete cumulative record를 사용합니다. 사용자 Calendar/timezone의 오늘/최근 7 civil days를 집계합니다. cache read/write/input/output은 별개이며 모두 제공되고 overflow가 없을 때만 total을 계산합니다.
- **OMP**: Codex 또는 Claude 계정 관리 → **로컬 기록 · 별도 읽기 동의** → **OMP 세션 폴더 선택 및 읽기 동의**에서 `~/.omp/agent/sessions`를 선택합니다. Codex 카드에서는 `openai-codex`, Claude 카드에서는 `anthropic` 요청만 읽습니다. 최근 세션 토큰은 카드·위젯에 바로 표시하고, **이 Mac의 로컬 토큰**을 펼치면 오늘·최근 7일과 입력/출력/캐시 세부 항목을 확인할 수 있습니다.
- OMP는 요청별 usage를 집계합니다. 제공된 `totalTokens`를 우선하고, 없으면 입력·출력·캐시 읽기·캐시 쓰기가 모두 있을 때만 overflow 없이 더합니다. OMP의 입력과 캐시 항목은 분리된 값이며, 추론은 출력의 세부 항목이므로 다시 더하지 않습니다. 파일 복사와 분기에서 보존된 항목의 중복을 제거하고 충돌·불명확한 상속·미완성 기록은 partial로 표시합니다. 최근 세션에는 상속된 기록이 포함될 수 있습니다.
- OMP 수치는 **이 Mac의 해당 공급자 기록**입니다. 여러 계정이 같은 OMP 기록 폴더를 사용해도 현재 로그인한 특정 계정의 총량으로 간주하지 않습니다. 기록 종류를 바꾸면 이전 종류의 토큰을 재사용하지 않습니다.
- 프롬프트/응답 본문은 저장·출력하지 않습니다. JSONL을 스트리밍으로 읽고 timestamp/ID/usage만 메모이즈합니다. scan당 5초, 128 MiB, 새로 읽거나 바뀐 파일 2,000개, record당 8 MiB 제한입니다. 바뀌지 않은 파일은 개수 제한에 포함하지 않습니다. newline이 없는 진행 중 record는 보류했다가 완성되면 집계합니다.
- 오류/예산 초과 시 partial로 표시하고 이전 완전한 결과가 있으면 유지합니다. 빈 폴더/삭제된 기록은 사용량 0의 증거가 아닙니다. quota와 token 관찰 시각은 독립적입니다.
- 예산 때문에 중단한 파일은 다음 스캔에서 이어 읽습니다. 파일 수·시간 제한으로 중단한 디렉터리 순회도 위치와 이미 읽은 기록을 보존해 뒤쪽 파일까지 진행합니다. 순회 중에도 이전 순회에서 읽은 기록을 계속 합산해 합계가 줄었다 늘지 않으며, 전체 순회가 끝나면 삭제된 파일을 캐시에서 제거합니다. 파일 뒤에 기록이 추가되면 이미 읽은 부분의 앞뒤 표본을 확인하고 추가된 부분만 읽습니다. 파일이 교체·축소되거나 표본이 다르면 처음부터 다시 읽습니다. Claude 중간 레코드는 같은 요청의 완료 레코드로 해소하고, OMP 충돌 요청의 모든 fork 사본은 읽는 순서와 무관하게 제외합니다.
- OMP usage가 잘못되어 제외되는 레코드도 읽을 수 있는 timestamp·entry ID를 유지합니다. 잘못된 usage나 공급자 변경으로 충돌한 요청은 fork 사본까지 제외하고, 같은 짧은 ID를 다른 시각에 사용한 별도 요청은 유지합니다.
- 계정별 최근 세션·오늘·최근 7일과 주·월 합계는 모두 스캔 시각 이하의 기록만 사용합니다. 미래 시각의 기록과 그 기록의 충돌·파싱 오류는 해당 시각 전까지 집계에 반영하지 않으며, 파일이 바뀌지 않아도 시각에 도달한 다음 스캔에서 반영합니다. 시각을 확인할 수 없는 오류는 계속 partial로 처리합니다.
- 이전 버전이 저장한 Codex `기본한도 - 18000초` / `추가 기간 한도 · 604800초` 제목도 snapshot을 읽을 때 5시간/주간 표시로 정리합니다. 사용량·리셋·원래 관찰 시각은 바꾸지 않습니다. 앱 실행 중 빌드만 갱신했다면 앱을 재시작해야 새 표시 코드가 적용됩니다.

## 갱신과 위젯

앱은 시작·깨우기·수동 요청을 같은 coordinator 경로로 처리하고, 설정한 주기(기본 1분)마다 다시 조회합니다. 응답이나 키체인 승인을 기다리는 계정이 있어도 다른 계정은 계속 조회합니다. 키체인 읽기 승인을 기다리는 중에도 앱을 종료할 수 있으며, 이미 교환한 새 토큰은 저장을 마친 뒤 종료합니다. 메뉴 열기·앱 창 활성화·위젯 링크로 앱 진입 시에는 최근 성공이 60초 이내여도 즉시 조회를 요청합니다. **계정별 single-flight**로 진행 중인 요청은 공유하며 전체 최대 3개 동시 수집을 유지합니다. 429는 해당 계정의 Retry-After를 존중하고 없거나 0이면 5분 유예합니다. 그 밖의 실패가 이어지면 자동 조회 간격을 2·4·8·16분, 최대 30분으로 늘리고 성공하면 되돌립니다. 메뉴·창을 열면 일시적 실패는 바로 다시 조회하지만 거절된 로그인은 유예를 지킵니다. **새로고침** 버튼과 재로그인은 유예 없이 조회합니다. 실패해도 마지막 성공 값과 원시각은 남깁니다. 한 계정의 교체/삭제는 그 계정의 작업만 취소하고 늦은 응답을 버립니다.

위젯은 App Group snapshot만 읽습니다. 네트워크·Keychain·CLI 접근 코드가 없습니다. small/medium/large는 각각 한 번에 **1/4/8개 계정**을 표시합니다. 계정이 더 많으면 **1분마다 다음 계정으로 전환**하며, 마지막 차례의 남는 자리는 앞쪽 계정으로 채웁니다. 1시간 분량의 화면을 미리 만들어 두므로 전환 때문에 reload를 더 요청하지 않습니다. 급한 계정을 항상 보려면 위젯 편집에서 **1분마다 다른 계정 표시**를 끄세요. 표시할 계정이 적으면(중간 2개, 큰 크기 4개 이하) 막대와 한도별 리셋을 추가하고, 중간 1개·큰 크기 2개까지는 한 열로 넓게 표시합니다. 내용이 높이를 넘으면 글자와 한도 수를 줄여 맞춥니다. 나머지는 첫 행 계정명 오른쪽의 `+N`으로 표시합니다. 계정마다 최대 두 한도(한 열 배치에서는 중간 3개, 큰 크기 3~6개까지)와 로컬 토큰 요약을 보여 주며, 알려진 가장 제한적인 한도가 뒤에 있어도 요약에 포함합니다. 계정이 많은 중간·큰 위젯은 가장 제한적인 한도의 이름과 리셋만 표시합니다. 재로그인·조회 실패는 이유를 글자로 표시합니다. 시스템이 개인정보를 가리는 상황에서는 계정 이름과 수치를 숨깁니다. 저장 파일의 일부 계정만 손상되면 나머지 계정은 계속 표시합니다. 전체 한도 이름·리셋·토큰 값은 도움말·접근성 설명과 계정 상세에서 확인합니다.

위젯 편집에서 선택을 비우면 한도가 소진되거나 임박한 계정부터 표시하고, 나머지는 공급자 기본 순서입니다. 직접 선택한 계정은 선택한 순서를 지킵니다. 명시적으로 선택한 계정이 삭제되면 빈 상태를 표시하며 다른 계정으로 대체하지 않습니다. 15분 경과 또는 리셋 도달 후 `이전 값`을 표시하며, 지난 리셋을 사용량 0으로 바꾸지 않습니다. 앱은 연결 상태·한도 단계·계정이 바뀌면 바로, 그 밖의 수치 변화는 최대 10분에 한 번 위젯 reload를 요청합니다. 실제 표시 갱신은 WidgetKit 예산에 따릅니다. **위젯을 단순히 보는 이벤트와 정확한 1분 갱신은 WidgetKit에서 보장되지 않습니다.** 위젯을 누르면 앱을 열어 즉시 조회하며, 앱 종료 중에는 1분 수집을 하지 않습니다.

## 저장과 개인정보

- 설정: `~/Library/Application Support/AI Limit/connections-v1.json`. 파일명은 유지하되 schemaVersion **2**로 atomic 저장합니다. v1 연결 ID와 pin을 마이그레이션하고, 중복/잘못된 ID·알 수 없는 schema는 거절합니다. 손상된 설정은 자동 덮어쓰기하지 않고 재설정 동작을 제공합니다.
- 손상된 설정의 **재설정**은 삭제 범위를 확인한 뒤에만 실행합니다. 모든 앱 연결·화면 모드·메뉴 고정·앱 전용 Keychain 인증정보·공유/fallback 스냅샷이 대상이며, CLI 로그인·원본 로그·공급자 승인 권한은 삭제하지 않습니다. 진행 중 작업·종료 중에는 실행하지 않습니다. 캐시 정리 → 앱 인증정보 삭제 → 기본 설정 저장 순서로 진행하고, 실패하면 손상 상태를 유지하며 완료된 삭제는 되돌리지 않는다고 안내합니다. 권한 문제 해결 후 재시도할 수 있습니다.
- 알림 기록: 같은 폴더의 `quota-alerts-v1.json`. 알림을 반복하지 않도록 로컬 연결 ID·한도 이름·알린 단계·리셋 시각·마지막 조회 시각만 저장합니다. 두 알림을 모두 끄거나 설정을 초기화하면 삭제합니다.
- 한도 추이: 같은 폴더의 `usage-history-v1.json`. 로컬 연결 ID·한도 ID·시각·사용 비율만 저장합니다. 계정을 삭제하거나 설정을 초기화하면 함께 지웁니다.
- 직접 인증 토큰과 수동 세션: 앱 전용 Keychain generic-password, service `dev.bazzi.ai-limit.credentials`의 **항목 하나**에 모든 계정의 로그인을 로컬 연결 ID별로 저장합니다. 이전 버전의 계정별 항목은 읽을 때 옮긴 뒤 삭제하며, 옮기지 못하면 그대로 둡니다. 이전 빌드가 만든 항목을 macOS가 삭제하지 못하게 하면 토큰을 덮어써서 지웁니다. 읽은 로그인은 앱이 실행되는 동안 메모리에 유지합니다. access/refresh·만료·계정 binding·project·AWS 동적 client 등록 정보를 계정별로 구분해 저장합니다. 설정에는 `directAuthentication` 모드와 비밀 없는 참조만 둡니다. 다른 앱의 인증 저장소를 읽거나 복사하지 않습니다.
- 공유 파일: App Group의 `snapshot-v1.json`, schemaVersion **2**, ISO8601 날짜. v1도 읽으며 계정 ID·사용자가 정한 표시 이름·계정별 관찰을 공유합니다. 공급자 이메일·조직/원격 계정 ID·credential·로컬 경로는 자동 공유하지 않습니다. 표시 이름에 사용자가 직접 입력한 내용은 위젯에도 표시됩니다.
- 앱 복원 시 공유 스냅샷과 앱 전용 fallback 중 더 최신 관찰을 선택합니다. ISO8601 저장 시각이 같은 초로 겹치면 파일의 수정 시각으로 쓰기 순서를 판정하여 오래된 공유 파일이 최신 fallback을 덮어쓰지 않게 합니다. 위젯은 여전히 App Group 파일만 읽습니다.
- 수동 세션은 공급자 이름과 함께 저장하고, 읽을 때 연결의 공급자와 다르면 보내지 않습니다. 이전 버전에서 저장한 세션은 그대로 읽으며 다시 연결하면 이 방식으로 바뀝니다.
- 교환한 새 토큰을 Keychain에 저장하지 못하면 앱이 실행되는 동안 메모리에 유지하면서 저장을 다시 시도하고 계정에 표시합니다. 만료 전이라도 서버가 토큰을 거절하면(401) 한 번 갱신합니다.
- 계정 저장·삭제는 설정 파일 → Keychain 순서로 진행하고, 실패하면 이전 설정과 로그인을 유지합니다. 사용량 확인을 마친 로그인은 저장 중에 앱을 종료해도 저장을 끝냅니다.
- HTTP: 허용된 HTTPS origin만, ephemeral session, cookie/cache 저장 없음, cross-origin redirect 거부, 20초/2 MiB 제한. 원본 body/header/stderr를 로그에 남기지 않습니다. 시스템 로그(subsystem `dev.bazzi.ai-limit`)와 진단 기록에는 요청 주소의 경로·상태 코드·응답 항목 이름만 남기고, query와 식별자로 보이는 경로는 제외합니다.
- CLI: 인수 배열과 앱 전용 runtime 디렉터리를 사용합니다. 환경은 HOME/TMPDIR/LANG/PATH와 명시적 CODEX_HOME만 전달합니다. GH_TOKEN/API 키/디버그·프록시 환경변수는 상속하지 않습니다. stdout/stderr 각각 1 MiB; 기본 30초, Kiro 20초, Antigravity usage 90초. 실행 전에 전용 프로세스 그룹을 만들고 취소/timeout/RPC 완료 시 해당 그룹을 TERM으로 정리하며, 최대 1초 뒤 남은 그룹을 KILL합니다. 부모가 먼저 종료돼도 그룹 정리 전에 PID를 회수하지 않습니다. 출력 파이프는 비차단 방식으로 읽어 하위 프로세스가 파이프를 붙잡아도 무기한 기다리지 않으며, 다른 사용자 프로세스 그룹은 종료하지 않습니다.
- 로그인 취소·서비스 전환·창 닫기·정상 종료에서 인증을 취소하고, commit 시작 후에는 저장을 마칩니다. 첫 연결 동의 전에는 Keychain/인증 endpoint를 읽지 않습니다. 이미 연결에 동의한 계정은 시작 시 자동 갱신됩니다.
- 연결 해제는 진행 중 갱신을 먼저 중지·drain한 다음 앱의 설정·Keychain·snapshot에서 제거합니다. 공급자 서버의 승인 권한은 별도 철회가 필요합니다. 기존 CLI 로그인 파일이나 원본 로그는 삭제하지 않습니다. 기존 연결에서 `directAuthentication`이 없으면 자동 인증이나 credential 변환을 하지 않습니다.
- 로컬 설정 변경·연결 해제·종료로 조회를 취소해도 이미 시작된 인증 토큰 교환은 검증·저장까지 마친 뒤 정리합니다. 정상 종료는 새 갱신을 차단하고 진행 중 작업을 기다리므로 네트워크 응답/timeout까지 지연될 수 있습니다.

## 라이선스

[MIT](LICENSE). 이 라이선스는 이 저장소의 코드에만 적용되며, 연결하는 서비스의 약관이나 비공식 API 사용을 허가하지 않습니다.

서비스 이름과 로고는 각 소유자의 상표이며 서비스를 구분하는 용도로만 사용합니다. MIT 라이선스가 적용되지 않고, 제휴나 보증을 뜻하지 않습니다. 출처는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다. 로고 소유자가 요청하면 제거합니다.

Service names and logos are trademarks of their owners, used only to identify each service. They are not covered by the MIT license and do not imply affiliation or endorsement. Logos are removed at the owner's request.

## 소스 구성과 계약 근거

`Sources/AILimitShared`는 Codable 모델·표시 함수·widget reader, `Sources/AILimitCore`는 연결/보안 transport/9개 adapter/coordinator/local scanner, `App`은 SwiftUI 메뉴·설정, `WidgetExtension`은 AppIntent 기반 확장입니다. 코드의 한국어 문구가 번역 키이고 영어는 `App/Localizable.xcstrings`에 있으며 앱과 위젯이 함께 사용합니다. `Tests/AILimitCoreTests/Fixtures`의 응답은 공개 계약을 바탕으로 만든 비밀 없는 합성 자료이며 Release 앱에는 포함하지 않습니다.

주요 공개 근거(비공식 endpoint의 가용성을 보증하지 않음):
[Codex 공식 transport](https://learn.chatgpt.com/docs/app-server), [Codex account 타입](https://github.com/openai/codex/blob/main/codex-rs/app-server-protocol/src/protocol/v2/account.rs), [Claude notes](https://github.com/steipete/CodexBar/blob/main/docs/claude.md), [Antigravity usage parser](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBarCore/Providers/Antigravity/AntigravityQuotaSummaryParser.swift), [Cursor 단위](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBarCore/Providers/Cursor/CursorStatusProbe%2BUsageSummary.swift), [gh api](https://cli.github.com/manual/gh_api), [Copilot 계약](https://github.com/steipete/CodexBar/blob/main/docs/copilot.md), [Windsurf wire 계약](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBarCore/Providers/Windsurf/WindsurfWebFetcher.swift), [Perplexity 필드](https://github.com/steipete/CodexBar/blob/main/Sources/CodexBarCore/Resources/Plugins/perplexity.js), [Grok 제약](https://github.com/steipete/CodexBar/blob/main/docs/grok.md), [Kiro 출력](https://github.com/steipete/CodexBar/blob/main/docs/kiro.md), [WidgetKit 갱신 예산](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date).
