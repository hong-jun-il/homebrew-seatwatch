# Seatwatch

오라클 클라우드 무료 서버 자리가 나면 대신 잡아 주는 macOS 트레이 앱입니다.

<p>
  <img src="docs/images/main.png" width="300" alt="메인 화면: 실행 시간, 시도 횟수, 서버 목록, 최근 시도 기록">
  <img src="docs/images/find-spec.png" width="300" alt="빈 자리의 찾기를 펼쳐 ARM 코어·메모리·운영체제 고르기">
  <img src="docs/images/monitor.png" width="300" alt="서버 지키기: 최근 7일 CPU·네트워크·메모리와 회수 위험 판정">
</p>

## 기능

- Always Free 자리(ARM 1대, AMD Micro 2대)별 상태 표시, 빈 자리를 골라 찾기
- ARM 코어·메모리를 남은 무료 한도 안에서 지정 (1코어씩 두 대로 나눠 잡기 가능)
- 429 응답에 맞춘 요청 간격 조절 (기본 110초)
- 최근 7일 CPU·네트워크·메모리로 유휴 회수 위험 표시
- 원격 러너: 엔진은 다른 서버(GCP e2-micro 등)에서 돌리고, 앱은 SSH로 상태만 확인
- 서버 확보 시 디스코드 훅 알림
- 브라우저 로그인으로 API 키·네트워크 설정
- 리전별로 지금 몇 명이 찾고 있는지 표시 (익명 사용 통계)

## 설치

```bash
brew tap hong-jun-il/seatwatch
brew trust --cask hong-jun-il/seatwatch/seatwatch
brew install --cask hong-jun-il/seatwatch/seatwatch
```

- Homebrew 7부터 공식이 아닌 tap 은 `brew trust` 로 믿을 항목을 지정해야 설치됩니다. 위 명령은 이 cask 하나만 믿도록 합니다.

- macOS 14(Sonoma) 이상
- 서명·공증되지 않은 앱이라 처음 열 때 막히면 시스템 설정 › 개인정보 보호 및 보안에서 "그래도 열기"
- 설치 후 메뉴 막대 구름 아이콘 › "오라클 계정 연결"

## 익명 사용 통계

리전별로 몇 명이 찾고 있는지 보여 주기 위해 앱이 아래 정보를 보냅니다. 기본으로 켜져 있고, 설정 › 기록에서 끌 수 있습니다.

- 보내는 것: 설치마다 무작위로 만든 ID, 오라클 리전, 찾는 종류(ARM/Micro), 상태(찾는 중/확보/대기), 앱 버전
- 보내지 않는 것: 오라클 계정 정보, 서버 IP, 키
- 보관: 7일 동안 신호가 없으면 삭제, 요청 IP는 저장하지 않음
- 받는 곳: [server/region-stats](server/region-stats) (GCP Cloud Run 함수)

## 구조

```
App/      SwiftUI 트레이 앱 (macOS 14+)
engine/   Go 엔진 (OCI Go SDK). 요청·간격 조절·시도 기록·알림, --servers / --metrics / --stats / --mock
server/   원격 러너 배포(systemd, logrotate), GCP 예산 알림 → 디스코드, 리전별 사용 집계
docs/     요청 한도 측정 기록
```

## 개발

```bash
./build.sh                                                     # 앱 + 엔진 빌드 → build/Seatwatch.app
./check.sh                                                     # CI와 같은 검사 (포맷·린트·테스트)
SEATWATCH_MOCK=1 build/Seatwatch.app/Contents/MacOS/Seatwatch  # 가짜 클라우드로 실행
SEATWATCH_SNAPSHOT=/tmp/shots App/.build/debug/Seatwatch       # 화면 상태별 PNG 저장
./release.sh 0.1.0                                             # 릴리스 zip, Cask 체크섬 준비
```

## 라이선스

[MIT](LICENSE)
