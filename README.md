# Seatwatch

오라클 클라우드 무료 서버의 빈 자리를 대신 확보해주는 macOS 트레이 앱입니다.

<p>
  <img src="docs/images/runner.gif" width="49%" alt="원격 러너 추가: 서버에 설치하고 홈서버를 러너로 골라 원격에서 찾기">
  <img src="docs/images/found.gif" width="49%" alt="찾는 중 시도가 쌓이다가 서버를 확보한 화면">
</p>

<p>
  <img src="docs/images/main.png" width="32%" alt="메인 화면: 실행 시간, 시도 횟수, 서버 목록, 최근 시도 기록">
  <img src="docs/images/find-spec.png" width="32%" alt="빈 자리의 찾기를 펼쳐 ARM 코어·메모리·운영체제 고르기">
  <img src="docs/images/monitor.png" width="32%" alt="서버 지키기: 최근 7일 CPU·네트워크·메모리와 회수 위험 판정">
</p>

## 기능

- Always Free 자리(ARM 2코어·12GB, AMD Micro 2대)별 상태 표시, 빈 자리를 골라 찾기
- ARM 코어·메모리를 남은 무료 한도 안에서 지정 (1코어씩 두 대로 나눠 잡기 가능)
- 429 응답에 맞춘 요청 간격 조절 (기본 110초)
- 최근 7일 CPU·네트워크·메모리로 유휴 회수 위험 표시
- 원격 러너: 엔진은 다른 서버(GCP e2-micro 등)에서 돌리고, 앱은 SSH로 상태만 확인. 앱을 업데이트하면 러너 엔진도 같이 바뀜
- 서버 확보 시 디스코드 훅 알림
- 브라우저 로그인으로 API 키·네트워크 설정

## 설치

```bash
brew install --cask hong-jun-il/seatwatch/seatwatch
```

- macOS 14(Sonoma) 이상
- 서명·공증되지 않은 앱이라 처음 열 때 막히면 시스템 설정 › 개인정보 보호 및 보안에서 "그래도 열기"
- 처음 열면 오라클 계정 연결 화면부터 나옴

지우기:

```bash
brew uninstall --cask --zap seatwatch
```

- `--zap` 을 붙이면 앱 설정·기록과 함께, 러너가 등록된 원격 서버에서도 Seatwatch 엔진(실행 파일·키·자동 실행 설정)을 지운다. 러너 전용 오라클 키도 지운다. 서버(가상머신) 자체는 그대로 둔다
- `--zap` 없이 지우면 원격 러너는 서버에서 계속 돈다

## 익명 사용 통계

리전별 사용자 수를 집계합니다. 앱이 보내는 정보는 아래와 같습니다.

- 무작위 ID
- 오라클 리전
- 찾는 종류 (ARM, AMD Micro)
- 상태 (찾는 중, 확보, 대기)
- 앱 버전

7일 동안 신호가 없으면 삭제합니다.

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
SEATWATCH_SNAPSHOT=/tmp/shots App/.build/debug/seatwatch-dev   # 화면 상태별 PNG 저장
SEATWATCH_DEMO=docs/images App/.build/debug/seatwatch-dev      # README 데모 GIF 다시 만들기
./release.sh 1.0.1                                             # 릴리스 zip, Cask 체크섬 준비
```

## 라이선스

[MIT](LICENSE)
