# Seatwatch

오라클 클라우드 무료 서버(Always Free) 자리가 나면 바로 잡아 주는 macOS 메뉴 막대 앱.

오라클 무료 등급의 ARM 서버(A1, 최대 2코어 · 12GB)는 인기 지역에서 "Out of host capacity"로 몇 주씩 잡히지 않습니다.
Seatwatch는 오라클이 받아 주는 속도에 맞춰 서버 생성 요청을 계속 보내다가, 자리가 나는 순간 서버를 만들고 알려 줍니다.

<p>
  <img src="docs/images/main.png" width="300" alt="메인 화면: 실행 시간, 시도 횟수, 서버 목록, 최근 시도 기록">
  <img src="docs/images/find-spec.png" width="300" alt="빈 자리의 찾기를 펼쳐 ARM 코어·메모리·운영체제 고르기">
  <img src="docs/images/monitor.png" width="300" alt="서버 지키기: 최근 7일 CPU·네트워크·메모리와 회수 위험 판정">
</p>

## 기능

- **서버 목록**: 무료 자리(ARM, AMD Micro 2대)마다 잡음 / 찾는 중 / 빈 자리를 한눈에. 메뉴 막대 구름 아이콘이 다음 시도까지 차오릅니다.
- **사양 고르기**: 빈 자리의 "찾기"를 펼쳐 남은 무료 한도 안에서 코어·메모리·운영체제를 정합니다. ARM을 1코어씩 나눠 두 대로 잡을 수도 있습니다.
- **요청 한도에 맞춘 간격 조절**: 기본 110초 간격, 429(요청 과다)를 받으면 간격을 2배로 늘리고 정상 응답이면 다시 줄입니다(AIMD). 근거는 [docs/rate-limit.md](docs/rate-limit.md).
- **서버 지키기**: 오라클은 7일 동안 CPU·네트워크·메모리가 모두 20% 미만인 무료 서버를 회수할 수 있습니다. 오라클 모니터링 지표로 회수 위험을 미리 보여 줍니다.
- **원격 러너**: 맥이 꺼져 있어도 찾도록 엔진을 클라우드 서버(GCP e2-micro 등)에 systemd 서비스로 돌리고, 앱은 SSH로 진행 상황만 따라 읽습니다.
- **알림**: 서버를 잡으면 맥 알림과 디스코드 웹후크로 공인 IP와 접속 명령을 보냅니다.
- **오라클 계정 연결 마법사**: 브라우저 로그인 한 번으로 API 키·네트워크(VCN·공인 서브넷)를 만들어 둡니다. oci-cli가 필요 없습니다.

## 설치

```bash
brew install --cask hong-jun-il/seatwatch/seatwatch
```

macOS 14(Sonoma) 이상. 서명·공증되지 않은 앱이라 첫 실행이 막히면 시스템 설정 › 개인정보 보호 및 보안 › "그래도 열기"를 누르세요.

설치한 뒤 메뉴 막대의 구름 아이콘 › "오라클 계정 연결"로 처음 설정을 마치면 바로 찾기 시작합니다.

> 무료 등급 한도를 넘는 사양으로 만들면 요금이 나오거나(종량제 계정) 서버가 중지될 수 있습니다. Seatwatch는 남은 무료 한도 안에서만 사양을 고르게 합니다.

## 구조

```
App/      SwiftUI 메뉴 막대 앱 (macOS 14+). 엔진을 자식 프로세스로 띄우고 JSON 이벤트를 화면 상태로 바꿉니다.
engine/   Go 엔진. OCI Go SDK 단일 실행 파일, 간격 조절·오류 분류·시도 기록(attempts.jsonl)·알림.
          --servers / --metrics 로 서버 목록·회수 지표를 조회하고, --stats 로 시도 기록을 집계합니다.
server/   원격 러너 배포(systemd·logrotate)와 GCP 예산 알림 → 디스코드 함수.
docs/     요청 한도 측정 기록.
```

- 엔진은 `Cloud` 인터페이스 뒤에 실제 OCI와 `--mock` 가짜 클라우드를 두어, 오라클을 부르지 않고도 앱 화면과 엔진 흐름을 시험할 수 있습니다.
- 원격 러너에는 서버 생성만 가능하고 삭제는 못 하는 전용 사용자 키를 올립니다.

## 개발

```bash
./build.sh                      # 앱 + 엔진(arm64·amd64 유니버설) 빌드 → build/Seatwatch.app
(cd engine && go test ./...)    # 엔진 테스트
SEATWATCH_MOCK=1 build/Seatwatch.app/Contents/MacOS/Seatwatch  # 오라클을 부르지 않는 가짜 클라우드로 실행
SEATWATCH_SNAPSHOT=/tmp/shots App/.build/debug/Seatwatch  # 화면 상태별 PNG 스냅샷
./release.sh 0.1.0              # 릴리스 zip 과 Cask 체크섬 준비 (올리지는 않음)
```

## 라이선스

개인 프로젝트입니다. 라이선스는 아직 정하지 않았습니다.
