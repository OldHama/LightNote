# 검증 범위

현재 확인한 환경: Apple Silicon Mac, Xcode 27.2에 포함된 Swift 6.4.2 및 macOS SDK. 배포 대상은 macOS 15 이상이며 macOS 15 실기기 실행은 별도 확인이 필요합니다.

## 자동 검사

- 모델 XCTest 14개: 파일 왕복 저장, 입력 검증, 이전 문서 호환성, 모눈 설정, 지우개 경계, 원형 궤적 보간, 입력점·시작점·끝점 보존.
- 네이티브 합성 이벤트 검사: 점 100개, 2,002개 샘플 획, 필기 중 저장, 입력 중단, 지우개 클릭·문지르기, 사각형 선택·이동·Undo/Redo, 저장·재열기.
- 확대 상태 좌표 검사: 50% / 200% 필기·지우기·선택 이동, 배율 초기화, 25% 뷰포트 확장, 기존 용지 바깥의 모눈·필기·저장 복원.
- 자동 저장 검사: 새 파일 배정, draft 해제, 경로 유지, 수정 상태 해제, 저장 후 정확한 모델 복원.
- Swift 6 컴파일, 로컬 앱 생성, ad-hoc 서명 검증, 설치 스크립트 실행.

## 실제 앱 UI 확인

마우스 입력, 색상 선택, Undo/Redo, 저장·재열기, 자동 저장, 저장 대화상자 없는 닫기·종료, 재실행 시 마지막 문서 복원을 확인했습니다. 응용 프로그램 폴더 설치와 Alfred 검색 결과, Spotlight 메타데이터 조회도 확인했습니다.

## 미검증 항목과 제한

- 실제 Sidecar / Apple Pencil 입력, 연결 해제·재연결, 물리 트랙패드 핀치.
- Instruments 입력 지연·CPU·메모리 측정, 장시간 누수 검사.
- 강제 종료 순간까지의 완전한 데이터 복구, 디스크 오류 상황의 전체 실사용 흐름.
- 외부 배포용 Developer ID 서명과 공증.

개발 Mac의 `xcodebuild`는 Xcode 내부 플러그인의 시스템 프레임워크 심볼 불일치로 소스 컴파일 전에 중단됐습니다. 같은 소스는 설치된 Swift 컴파일러를 사용하는 `scripts/build.sh`로 빌드하고 실행했습니다. Xcode 프로젝트의 실제 IDE 빌드는 정상적인 Xcode 설치 환경에서 추가 확인이 필요합니다.

자세한 재현 방법은 [TESTING.md](TESTING.md)를 참고하세요. 합성 이벤트 검사 결과는 실제 하드웨어 입력 전달이나 사용자가 체감하는 지연을 입증하지 않습니다.

아이콘 표시 갱신: 앱 버전 0.1.1(2)로 갱신하고 시작 시 번들 ICNS를 NSApplication.applicationIconImage에 직접 지정합니다. 설치 시 기존 설치본의 Launch Services 등록을 해제한 뒤 새 버전을 등록합니다. 실제 노트를 저장하고 앱을 종료·재실행하여 복원을 확인했고, NSWorkspace가 설치된 앱에 반환하는 아이콘을 이미지로 추출해 새 캐릭터 아이콘임을 확인했습니다. 빌드와 서명 검사가 통과했습니다.

문서 제목 정리: 새 파일은 중복을 피한 `새 노트.lightnote`, `새 노트 2.lightnote` 형태로 생성합니다. 창 제목은 확장자를 생략하고 기존 UUID 자동 이름을 짧게 표시합니다. 기존 파일 경로와 필기는 변경하지 않습니다. 제목 변환, 사용자 이름 유지, 파일 이름 충돌 회피 및 기존 네이티브 통합 검사가 통과했습니다.

레이저 도구: L 선택, 누르는 동안 궤적 유지, 손을 뗀 시점부터 1초 유지 + 2초 페이드아웃, 저장·Undo 기록 제외 및 만료 후 제거를 구현했습니다. 모델 테스트 11개와 네이티브 입력 회귀 검사, 빌드·설치가 통과했습니다. 실기기 레이저 조작감은 별도 확인 대상입니다.

자동 업데이트 추가: Sparkle 2.10.1 연결, Ed25519 공개키 고정, 서명된 feed/ZIP 검증, 자동 확인·다운로드·종료 시 적용, 수동 확인 메뉴 및 저장 실패 시 재시작 보류를 구현했습니다. Universal 배포 앱의 arm64/x86_64 아키텍처와 중첩 프레임워크 서명을 확인했고, 모델 테스트 11개 및 네이티브 회귀 검사가 통과했습니다. 개인 서명키는 배포 Mac 키체인에만 저장합니다. 실제 신규 버전으로 교체되는 전체 업데이트 사이클과 Developer ID 공증은 별도 확인 대상입니다.

0.2.1: 상단 저장 버튼 옆에 다운로드 아이콘을 추가하고 메뉴와 동일한 Sparkle 사용자 업데이트 흐름에 연결했습니다. Universal 빌드와 네이티브 회귀 검사, ZIP 및 appcast 서명 검증이 통과했습니다.

0.2.2: 레이저 종료를 공통 입력 종료 처리에서 분리했습니다. 홀드 중 저장/디스플레이 변경/L 재선택 이후에도 유지되는지, 새 홀드 중 이전 궤적도 유지되는지, 실제 해제 이후 만료되는지 합성 이벤트 검사로 확인했습니다. Universal 빌드, 네이티브 회귀 검사와 배포 서명 검증이 통과했습니다. 실제 하드웨어 홀드 동작은 별도 실사용 확인 대상입니다.

0.3.0: C 원·타원, R 사각형, ⌘ 정원·정사각형 제한, V 선택의 네 모서리 크기 변경을 추가했습니다. 도형 벡터 저장과 선 두께·식별자 보존, 확대/축소·Undo/Redo를 모델 테스트 13개 및 네이티브 합성 입력 검사로 확인했습니다. 실제 장치 조작감은 별도 실사용 확인 대상입니다.

0.3.1: A 화살표 도구를 추가했습니다. 수평·수직·역방향·대각선의 끝점·화살촉 방향, 벡터 저장과 지우개 판정을 모델 검사에 추가했습니다. 선택·이동·모서리 크기 변경을 기존 객체 흐름에 연결했습니다.

0.3.2: ⌘Z/⌘⇧Z 메뉴 액션을 명시적으로 문서 Undo/Redo에 연결했습니다. 키 윈도우·메인 윈도우·문서 컨트롤러 순서로 문서를 찾고, 텍스트 편집기는 자체 기록을 사용합니다. 네이티브 메뉴 키 이벤트로 한 획 취소와 정확한 복원이 확인됐습니다.

0.3.3: / 키 및 물음표 버튼으로 여는 단축키 도움말을 추가했습니다. 기본 도구, 도형 제한, 편집/문서 키, 10색 키와 제스처를 안내하고 Esc/닫기 버튼을 제공합니다. 네이티브 검사에서 / 도움말 상태와 문서 데이터 보존을 확인했습니다.

0.4.0: ⌘, 환경설정 창을 추가했습니다. 펜 기본값, 숫자키 팔레트, 새 노트 기본 용지, 모눈 배경·선·간격, 자동 업데이트 옵션을 저장하고 적용합니다. 네이티브 검사에서 격리된 설정 도메인의 저장·복원과 실제 메뉴 키 이벤트의 환경설정 창 생성을 확인했습니다.

0.4.1: 사라지는 중 재클릭하면 아직 남은 레이저를 완전한 밝기로 복원하고 홀드 동안 유지하도록 변경했습니다. 해제 시 대기 없이 2초 페이드를 시작합니다. 모델 테스트 14개와 재클릭 밝기 복원·홀드 유지·만료·노트 비저장 네이티브 검사가 통과했습니다.

0.4.2: Sparkle의 유효한 새 업데이트 발견/없음 이벤트를 앱 공용 상태에 연결하고, 새 버전이 있을 때만 오른쪽에 파란 다운로드 버튼을 표시하도록 변경했습니다. 기존 메뉴·환경설정의 수동 확인은 유지합니다.

0.5.0: 선택한 획·도형의 ⌘C/⌘V/⌘D 재사용을 추가했습니다. 모델 테스트 15개와 네이티브 합성 입력 검사에서 독립 식별자·메타데이터 보존, 반복 배치, 문서 간 붙여넣기, 묶음 Undo/Redo 및 실제 복제 메뉴 경로를 확인했습니다. 시스템 키보드 실사용 확인은 별도입니다.

0.6.0: 클립보드 이미지 붙여넣기와 선택 이동·크기 변경·복제·삭제·저장을 추가했습니다. PNG를 노트 안에 내장하고 기존 벡터 클립보드를 우선 처리합니다. 모델 테스트 15개 및 PNG 붙여넣기·저장·Undo/Redo·크기 변경의 네이티브 검사를 실행합니다. 외부 앱별 클립보드 실사용과 실제 업데이트 설치는 별도 확인 대상입니다.

0.7.0: AppKit 비동기 쓰기와 편집 모델의 잠금 기반 값 스냅샷을 연결했습니다. 인코딩 전에 입력을 재개하고, 모델 변경을 명시적으로 추적하며, 안전한 파일 교체와 저장 순서는 NSDocument에 맡깁니다. 네이티브 검사에서 새 필기·이동과 스냅샷 보존, 오래된 저장의 dirty 토큰, 저장 순서, Undo/Redo dirty 복원, 창 닫기, 다중 문서 종료 flush, 쓰기 실패·원본 보존·재시도, 실제 타이머 자동 저장이 통과했습니다. 별도 실제 NSApplication 종료 프로세스에서 최신 저장 후 종료와 오류 시 종료 취소·메모리 편집 보존도 통과했습니다. Sparkle 실제 설치 및 iCloud 충돌·강제 종료 복구는 별도 확인 대상입니다.

0.8.0: 변경 기록과 기준 데이터를 기반으로 한 강제 종료 복구, 활성 세션 잠금, 손상 꼬리의 정상 부분 재생, 원본·기존 복구 사본 보존을 추가했습니다. 외부 변경 시 로컬 편집의 자동 충돌 사본과 늦게 감지한 외부 버전 보존, 사본 경로·마지막 문서 참조 갱신을 구현했습니다. 기존 저장/종료 검사에 외부 변경·손상 원본 보존 검사를 추가하고, 실제 SIGKILL 자식 프로세스 재시작 검사를 제공합니다. 실제 기기 간 iCloud 동기화와 전원 차단은 검증 범위에 포함하지 않습니다.

0.9.0: Q 자유 화살표를 추가했습니다. 기존 펜의 보간 몸통에 끝 방향을 따라 화살촉을 붙이고, 미리보기의 이전 화살촉 영역도 다시 그립니다. 화살촉을 저장 후 경로·범위·선택·지우개 판정에 포함했습니다. 코어 28개와 네이티브 Q 곡선·화살촉 선택·삭제·단일 Undo/Redo·저장 검사를 통과했으며, 강제 종료 재현 문서에 자유 화살표를 포함합니다. A 직선 화살표는 유지합니다.

0.10.0: 펜(P)의 Shift 임시 직선 제한을 추가했습니다. 원래 입력은 미리보기 동안 유지하고, Shift 상태로 획을 끝내면 첫·마지막 좌표만 일반 펜으로 저장합니다. Shift 해제 시 원래 경로가 복원됩니다. 코어 30개 및 네이티브 수정키 전환·중간 전환·해제·저장·Undo/Redo 검사 통과. 직선은 기존 노트 형식과 호환되며, 강제 종료 검사 문서에도 포함합니다.

0.10.1: 첫 mouseDown에서 앱 활성화, 대상 문서의 키 창·메인 창 선택, 캔버스 first responder 지정을 함께 수행하도록 수정했습니다. acceptsFirstMouse는 유지해 첫 획을 받습니다. 같은 앱의 다른 창과 실제 Finder 활성 상태에서 필기를 시작하는 네이티브 검사에서 첫 획 좌표 보존과 NSApplication 키 이벤트 라우팅을 확인했습니다. 기존 필기·저장·종료·강제 종료 복구 검사도 통과했습니다.

0.10.2: 필기 도구 8개의 버튼 레이블에 고정 44×44pt 프레임과 사각형 contentShape를 적용하고, 도구 사이 간격을 없앴습니다. 실제 NSHostingView/SwiftUI 버튼에 아이콘 밖의 모서리 down/up 이벤트를 전달한 16회 클릭 검사를 통과했습니다.

0.10.3: 캔버스에서 Command 홀드로 임시 객체 선택, 해제 시 이전 도구 복귀를 추가했습니다. 선택 드래그 도중 해제는 mouseUp까지 복귀를 미루고, V 선택과 C/R/A의 기존 Command 도형 제한은 유지합니다. 네이티브 합성 이벤트로 임시 선택·드래그 중 해제·획 추가 없음·펜/지우개 복귀·V 유지·도형 도구 유지를 검사했고 기존 입력 통합 검사도 통과했습니다. Universal 빌드와 배포 서명을 검증했습니다.

0.10.4: 8개 그리기 도구에 호버 시 옅은 둥근 배경, 누르는 동안 더 진한 배경을 추가했습니다. 44pt 전체 클릭 영역을 유지하며 접근성 동작 줄이기 설정에서는 전환 애니메이션을 생략합니다. Universal 빌드·배포 서명 검증과 16개 버튼 모서리 클릭 검사가 통과했습니다. 호버 색감은 자동 픽셀 검사 범위에 포함하지 않았습니다.

0.10.5: Command를 떼어도 객체 선택 도구와 선택 획이 유지되도록 자동 복귀를 제거했습니다. 네이티브 합성 이벤트로 드래그 도중 해제·mouseUp 후 선택 및 선택 영역 유지·지우개에서 전환 후 유지·V 유지·P 전환·도형 Command 제한 보존을 검사했고 통합 검사가 통과했습니다. Universal 배포 빌드와 서명 검증도 통과했습니다.

0.10.6: 요청에 따라 외부 변경 배너·충돌 사본 생성을 제거하고 현재 열린 문서를 같은 경로에 덮어쓰도록 변경했습니다. AppKit이 외부 수정으로 선행 거부하면 같은 경로 Save As로 재시도하며 일반 저장 오류는 그대로 반환합니다. 네이티브 백그라운드 저장·외부 변경/손상 바이트 덮어쓰기 검사, 실제 앱 종료 성공/실패 검사, 7개 강제 종료/정상 닫기 시나리오가 통과했습니다. 강제 종료 복구 기록은 유지합니다.

0.10.7: 레이저 해제 후 페이드 시간을 2초에서 1.3초로 단축했습니다. 코어 30개 테스트와 네이티브 입력 통합 검사(홀드 유지·재클릭 복원·1.4초 후 만료)가 통과했습니다.

0.10.8: Command 객체 선택에서 선택 획이 없으면 이전 도구로 복귀합니다. 키 해제 또는 빈 영역 드래그 완료 시 판정하며 진행 중 드래그는 중단하지 않습니다. 실제 객체가 선택되면 선택 도구를 유지하고 V 직접 선택은 복귀 대상에서 제외합니다. 네이티브 통합 검사에서 객체 선택 유지·빈 선택 펜/지우개 복귀·V 유지·P 전환·도형 제한 회귀 검사를 통과했습니다.

0.10.9: 펜/자유 화살표에서 태블릿 양압 입력을 확인한 획은 압력 0인 후속 좌표와 mouseUp 좌표를 추가하지 않고 마지막 접촉 좌표에서 끝냅니다. 일반 마우스 획은 기존 mouseUp 끝점을 유지합니다. CGEvent 태블릿 subtype/압력 fixture로 압력 0 및 release 꼬리 제외·다음 마우스 획의 정상 끝점 보존을 네이티브 통합 검사에 추가했고 통과했습니다. Apple Pencil/Sidecar 실기기 입력과 양압 상태에서 발생하는 끝부분 흔들림은 별도 확인 대상입니다.

0.10.10: 색상 프리셋 10개를 연속 44×44pt 버튼으로 구성하고 그리기 도구와 같은 호버/누름 배경을 적용했습니다. 선택 테두리를 유지하며 원 바깥 여백도 클릭됩니다. 네이티브 도구 모서리 16개 + 색상 모서리 20개 클릭 검사는 첫 실행에서 기존 선택 도구 검사 1회 실패 후 재실행 2회 모두 통과했습니다. 호버 색감 자동 픽셀 검사는 하지 않았습니다. Universal 빌드·배포 서명 검증을 통과했습니다.

0.10.11: 상단 도구/색상 및 편집 컨트롤의 툴팁을 컨트롤 위쪽 child NSPanel로 표시합니다. 시스템 help와 중복하지 않으며 스크롤 클리핑을 피하고 마우스 이벤트/포커스를 가로채지 않습니다. 마우스 이탈·창 비활성화·닫기·스크롤 레이아웃 변경 시 닫습니다. 네이티브 검사에서 버튼 모서리 36개 클릭, 툴팁 실제 표시·상단 배치·이벤트 통과·포커스 유지·해제를 확인했습니다. 첫 배포 빌드 검사는 창 교체 직후 툴팁 검사에서 실패했습니다. 창 활성화·레이아웃 안정화 대기를 추가하고 mouseEntered/mouseExited 합성 이벤트로 확인해 통과했습니다. 물리 마우스 이동에 의한 OS tracking 전달은 별도 실사용 확인 대상입니다.

0.11.0: 선택 영역 PNG 복사(⌘⇧C)·파일 내보내기(⌘⇧E), 상단 버튼과 편집 메뉴를 추가했습니다. 선택 객체의 경계에 8pt 여백, 2배 해상도, 종이/그리드 배경, 문서 순서 합성을 사용하고 선택 UI·레이저·미선택 획은 제외합니다. 16,384px 변 길이/3,200만 픽셀 한도를 초과하면 안내합니다. PNG 붙여넣기는 원본 PNG 바이트를 유지합니다. 네이티브 검사에서 빨강/파랑 이미지 방향·겹친 녹색 필기·미선택 자홍 획 제외·픽셀 크기·클립보드/파일 일치·문서/Undo/선택 유지와 기존 통합 검사가 통과했습니다. macOS 테스트 fixture의 setColor 실패로 생성된 투명 이미지를 원시 RGBA 픽셀 fixture로 교체한 뒤 확인했습니다. 저장 패널 클릭 및 학생 공유 대상 앱에 실제 붙여넣기는 별도 실사용 확인 대상입니다.

0.11.1: 상단 저장 버튼을 클래식 플로피디스크 벡터 아이콘으로 변경했습니다. SwiftUI ImageRenderer로 실제 아이콘을 PNG로 렌더링해 모양을 확인했습니다. 저장 액션·접근성 이름·⌘S 안내는 유지합니다.

0.12.0: 선택 상자 아래 자물쇠 NSButton으로 객체 잠금/해제를 추가했습니다. 선택은 허용하되 잠긴 객체의 이동·크기 변경·삭제·지우개를 막으며 혼합 선택은 이동/크기 변경 미리보기와 핸들을 막습니다. 선택 전체가 잠겼으면 해제, 혼합/미잠금 선택이면 전체 잠금입니다. optional locked 필드를 사용해 기존 문서를 읽고 저장·복구·Undo/Redo 경로에 포함합니다. 코어 31개 및 네이티브 통합 검사에서 실제 버튼 액션·이동/변형/삭제 차단·저장 복원·Undo/Redo·해제를 확인했습니다.

0.12.1: 어두운 모드의 기본 NSButton/template 아이콘이 밝은 종이에서 흰색으로 묻히는 문제를 해결했습니다. 선택 잠금 버튼을 흰색 불투명 배경·파란 테두리·파란 벡터 자물쇠로 직접 그려 테마에 의존하지 않도록 했습니다. 확대 배율과 무관한 44×32 화면 크기, 호버/누름 강조를 유지합니다. 버튼을 실제 bitmap으로 렌더링해 모양과 방향을 확인했고 불투명 배경·버튼 액션·잠금/해제·저장·Undo/Redo 네이티브 검사를 통과했습니다.

0.12.2: 자물쇠 버튼 위치에 selectionTransform을 적용하고 매 선택 드래그 이벤트에서 위치를 갱신해 이동·크기 조절 중에도 선택 상자를 따라갑니다. 화면 크기를 44×32에서 36×26pt로 줄였습니다. 네이티브 통합 검사에서 이동 도중 40×25pt 오프셋 일치·드롭 후 위치 유지·버튼 크기 및 기존 잠금 동작 검사가 통과했습니다.

0.12.3: PNG 클립보드 복사 단축키를 ⌘⇧C에서 ⌃⌘C(Control+Command+C)로 변경하고 메뉴·툴팁·도움말·README를 맞췄습니다. PNG 내보내기는 ⌘⇧E, 일반 객체 복사는 ⌘C를 유지합니다.

0.13.0: 세로 캔버스를 문서 pageHeight의 정수 배 단위로 확장하고 페이지 경계선/번호와 하단 현재/전체 페이지 표시를 추가했습니다. 경계 넘어 필기는 같은 획으로 이어지고 저장 필기 범위로 재열기 시 페이지를 복원합니다. 기존 좌표·가로 확장·줌아웃 전체 영역 입력은 유지하며 페이지 가이드는 PNG에 포함하지 않습니다. 저장 복원 시 여백 때문에 빈 페이지가 더 생기지 않도록 필기 경계를 사용하고, 획 두께가 하단 경계를 넘는 경우도 확장합니다. 네이티브 검사에서 빈 문서 1페이지·하단 경계 통과 시 2페이지·획 연속성·저장/재열기 복원·경계 직전 필기의 재열기 시 불필요한 페이지 제외 및 기존 입력/선택/줌/이미지/잠금 검사를 통과했습니다. 최초 합성 경계 테스트의 좌표 변환 누락을 수정해 캔버스 좌표로 검사했습니다.

0.14.0: 상단 스티커함에서 파일 다중 등록·클립보드 등록·선택 PNG 등록·그리드 클릭 삽입·우클릭 삭제를 추가했습니다. Library/Application Support/LightNote/Stickers 아래 독립 PNG 파일로 보관하며 이름이 같아도 UUID 파일로 덮어쓰지 않습니다. 50MB/3,200만 픽셀 제한과 이미지 검증·ImageIO 200px 썸네일·사진 방향 보정·PNG 원본 투명도 보존을 적용합니다. 삽입은 220pt 이하 이미지 객체로 복제되어 이동/크기/잠금/PNG/저장/Undo/Redo 기존 경로를 사용합니다. 스티커함 삭제는 이미 노트에 삽입된 PNG를 건드리지 않습니다. 네이티브 검사에서 재열기·중복 이름·불량 입력·반복 삽입 독립 ID·Undo/Redo·노트 저장·삭제 독립성·EXIF 회전·투명도를 통과했습니다. 테스트 라이브러리 3개로 NSHostingView 화면을 렌더링해 제목/버튼/썸네일/안내를 확인했습니다. 레이아웃 영역이 변하지 않은 tracking area 갱신이 툴팁을 닫지 않도록 보완한 뒤 기존 버튼/툴팁 검사도 통과했습니다. 파일 패널의 실사용 클릭과 실제 외부 클립보드 앱 연동은 별도 확인 대상입니다.

0.14.1: 선택 상자 안의 우클릭 메뉴에 복사 → PNG 클립보드 복사/PNG 파일 저장…, 생성 → 스티커 생성을 추가하고 상단 PNG 복사/내보내기 버튼을 제거했습니다. 선택이 없거나 선택 밖에서 우클릭하면 메뉴를 표시하지 않습니다. 생성 후 스티커함을 열어 결과를 보여줍니다. 네이티브 검사에서 메뉴 항목·PNG 액션 연결·선택 밖 미표시·실제 생성 액션·PNG 바이트 일치·문서 유지 및 기존 PNG/스티커/선택 회귀 검사가 통과했습니다. 파일 저장 패널 실클릭은 별도 확인 대상입니다.

0.15.0: 별도 노트 보관함 창과 상단/파일 메뉴 진입을 추가했습니다. 미리보기 카드·검색·정렬·즐겨찾기·폴더 생성/탐색·새 노트·열기·이름 변경·복제·폴더 이동·Finder 보기·휴지통 이동을 지원합니다. 기본 Notes 폴더 하위 문서와 최근/열린 외부 문서를 모으며 첫 페이지 미리보기는 detached task에서 순차 생성하고 열린 노트는 메모리 스냅샷을 사용합니다. 기존 UUID 자동 이름과 복구/충돌 파일 표시는 문서 창과 같은 readableTitle을 사용합니다. 이름/경로 충돌 시 덮어쓰지 않고, 열린 문서는 persistLatest 후 NSDocument.move 또는 close로 처리하며 복구 journal·즐겨찾기·마지막 문서 경로를 갱신합니다. 별도 창에 포커스가 있을 때 배경 문서 편집 메뉴를 차단합니다. --library-self-test에서 임시 Notes/Trash와 분리된 UserDefaults로 스캔·미리보기·손상 파일·검색·정렬·즐겨찾기 유지·폴더·이동·이름 변경·충돌 거부·복제 내용·신규 노트 생성/열기·열린 노트 미저장 편집 보존·휴지통 내용·메타데이터 갱신을 확인했습니다. 폴더 복귀 시 URL 표현 차이로 비던 화면을 경로 비교/표준화로 수정하고 재검사했으며 NSHostingView 화면을 렌더링해 확인했습니다. 테스트 휴지통은 주입한 임시 폴더를 사용하므로 개인 휴지통을 건드리지 않습니다. 실제 Finder 휴지통 통합 및 이름 변경/삭제 대화상자의 실사용 클릭은 별도 확인 대상입니다.

0.15.1: 신규 학생 상담 A4 세로 양식을 보관함 신규 메뉴에 추가했습니다. 210×297mm(72pt/in) 페이지, 3배 PNG 잠금 배경으로 학생/보호자 정보·학습 경험/관심·상담·수업 계획을 구성했습니다. 실제 PNG를 렌더링해 한글/칸/여백을 확인했습니다. 이미지 bounds에서 필기용 padding을 제외해 A4 배경만으로 빈 2페이지가 생기지 않도록 했고, 잠긴 배경과 필기가 겹치면 편집 가능 획을 우선 선택합니다. 새 노트는 지정 폴더에 먼저 저장한 후 창을 만들어 production의 무제 자동 저장이 루트 경로를 선점하지 않게 했습니다. 코어 32개, 네이티브 입력/이미지/선택/PNG/잠금 회귀 검사, 보관함 검사에서 A4 치수·1페이지·배경 잠금·필기/선택·Undo/Redo·저장/독립 복수 생성·현재 폴더 경로를 확인했습니다. 실제 종이 인쇄는 별도 확인 대상입니다.

## v0.15.2 — editor shortcut focus

- Editor windows route unmodified physical tool/color/selection keys to their own canvas when a toolbar control or hosting root owns the responder. Command menu shortcuts retain AppKit routing; text editors, attached sheets, and modal windows are excluded.
- Native focus regression sends events through NSApp after another-window and Finder activation, then with toolbar/root responders; text editing still receives `e` without changing tools.
- Debug and signed universal release on arm64: DRAWING_FOCUS_TEST_PASSED and APP_SELF_TEST_PASSED. Intel compiled but not run. No real Apple Pencil/Sidecar reconnection test was performed.

## v0.15.3 — return to pen after selection deletion

- Backspace/Delete switches to pen after removing an editable selection. Empty or entirely locked selections do not switch tools.
- Signed universal release on arm64: APP_SELF_TEST_PASSED, including return-to-pen/selection cleared assertion, exact deletion Undo/Redo, and locked-object protection.

## v0.15.4 — activate the app from background drawing

- Drawing now requests running-app activation as well as app activation, then reapplies the owning window/responder after 0/80/250 ms. Active drag and pressure-positive tablet events also recover focus. Retries are bounded and scoped to the initiating app/document, skip text editors, sheets, modal dialogs and switches to a third app/another LightNote window.
- Signed universal release on arm64: CHROME_DRAWING_ACTIVATION_PASSED, DRAWING_FOCUS_TEST_PASSED and APP_SELF_TEST_PASSED. The focus test activates real running Chrome/Finder, delivers synthetic canvas input, checks frontmost process/key window/responder, simulates a responder reset during activation and verifies text retains focus beyond the retry period.
- No physical Apple Pencil/Sidecar test; OS event delivery from that hardware remains a manual check. No user app was terminated or restarted.

## v0.15.5 — Command selection modifier routing

- Editor windows explicitly dispatch flagsChanged once to the canvas, including when it already owns first responder. Text fields, sheets and modal dialogs retain their own modifiers. Existing shape constraints and successful-selection persistence are preserved.
- Cancel pending background-focus retries on app/window resignation.
- Added NSApp.sendEvent Command down/up assertions with canvas and window responders; wait for initial activation and include timeout call-site diagnostics.
- Signed universal release on arm64 launched through Launch Services (`open -n -W`): CHROME_DRAWING_ACTIVATION_PASSED, DRAWING_FOCUS_TEST_PASSED. Direct executable launches intermittently failed initial app activation before the modifier assertions; normal application launch passed. APP_SELF_TEST_PASSED covers successful/empty Command selections, constrained shapes, deletion/Undo/Redo. No physical Sidecar test.

## v0.15.6 — F pen shortcut

- F and P select pen. Physical F works with Korean input; editor window routing and tooltip/help include the alias.
- Signed universal release on arm64: APP_SELF_TEST_PASSED (P and Korean physical F), CHROME_DRAWING_ACTIVATION_PASSED and DRAWING_FOCUS_TEST_PASSED (F through toolbar/window responders).

## v0.15.7 — simplify editor file controls

- Removed the editor toolbar New/Open buttons; Library, Save and Help remain. File menu and Command-N/O are unchanged.
- Universal release build, installation and Sparkle signature verification passed. This UI-only removal did not add tests or change document logic.

## v0.15.8 — new-note card in library

- Added a final full-cell clickable plus card to the library grid, including empty/search/favorite views. It uses the existing busy-guarded createNote operation for the current folder. Hover tint, tooltip and accessibility label are provided.
- Signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED (including current-folder note creation). Inspected /tmp/lightnote-library-preview.png: plus card matches note thumbnail dimensions and aligns with labels. No automated physical card-click test added.

## v0.15.9 — glass library scope control

- Replaced the separate scope title/favorite toggle with a single capsule containing All Notes and Favorites buttons. Uses native SwiftUI glassEffect on macOS 26+, regularMaterial on macOS 15, and opaque control background when Reduce Transparency is enabled. A matched-geometry selected capsule slides with spring animation unless Reduce Motion is enabled. Explicit light/dark text colors preserve contrast; hover and full segment hit areas are provided.
- Subfolder breadcrumb/back navigation and favorites filtering remain connected to the existing library state.
- Signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED. Rendered and visually inspected dark/all, dark/favorites and light/all views; light/favorites also rendered. Legacy OS/material fallback and accessibility system settings were compiled but not run on a separate system. Screenshot rendering is static, not proof of live animation timing.
- Apple API reference: https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views

## v0.15.10 — relocate New menu into library card

- Removed the top-right New menu. The grid's plus card now opens its three existing actions: new blank note, portrait A4 student consultation, and new folder. Uses button menu style so the full custom card label remains visible; native borderless menu style collapsed it to text during visual QA and was corrected.
- Debug and signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED; inspected rendered library with upper control absent and full-size card retained. Document/template/folder creation operations are unchanged. Menu pop-up interaction was not independently automated.

## v0.15.11 — native tab interaction and liquid lens

- Replaced the simulated SwiftUI glass/gradient/matched-geometry scope picker with an AppKit NSSegmentedControl bridge. macOS 27 uses the public tabs role; macOS 26 uses capsule/extra-large sizing and native older-system controls remain available. Disabled state, selected segment, binding updates and accessibility are delegated to AppKit. Compact hosting metrics are explicitly disabled on supported systems.
- Signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED. A separately identified isolated preview bundle was inspected with live computer-use capture. Click changed the selection and filtered the list from 2 notes to 1 favorite; dragging from the selected All Notes segment onto Favorites also changed the selected accessibility value and list to the favorite. Personal notes were not used.
- NSView.cacheDisplay renders the native composited selection layer black; this is an offscreen capture limitation. Live window capture showed the selected label and native material correctly. Native animation/optics vary by macOS; no pixel-identical GIF claim. Intel/older macOS compiled but not run.
- Optional --glass-preview with --self-test --library-self-test retains the isolated fixture for 90 seconds for live UI inspection.
- References: https://developer.apple.com/documentation/appkit/nssegmentedcontrol and the macOS 27.2 SDK role/compact-metrics declarations.

## v0.15.12 — dismiss library after opening a document

- NoteLibrary emits a successful-open callback after creating/saving/showing a blank/template document or after NSDocumentController completes an open without error. The owning library controller closes its window; folder creation/navigation do not dismiss it. Failures keep the library open.
- Library controller accepts its model explicitly so regression tests use an isolated temporary library/window instead of personal notes.
- Signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED. Added actual library-window visibility assertions after blank creation, re-opening an existing document, loading a closed note from disk, and consultation-template creation; the fixture reopens the library between actions. Existing library save/move/rename/favorites tests also passed. Error-dialog interaction was not automated.

## v0.15.13 — Liquid Glass drawing and palette buttons

- Drawing tools, ten palette buttons and the sticker action use native interactive SwiftUI glassEffect on macOS 26+. Neighboring controls are grouped with GlassEffectContainer. Selected tool/color keeps an accent border/tint and the existing color ring; palette colors remain solid. Visual inset is 3pt while label/contentShape retain full 44pt targets. Upward tooltip and keyboard logic are unchanged.
- Earlier macOS and Reduce Transparency use opaque control backgrounds with selected/hover feedback; Reduce Motion disables custom animations. Native optical details remain controlled by the OS.
- Live isolated toolbar preview inspected with computer-use capture: native glass is applied to the whole button label so the material does not blur/occlude foreground icons or swatches. An initial background-only implementation visibly blurred them and was corrected before delivery.
- Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED (16 tool-corner and 20 color-corner clicks, tooltip placement/dismissal and sticker UI regressions). Real display contrast checked in dark mode; fallback OS and accessibility settings compiled but not separately run. No physical Pencil test needed for this toolbar-only change.
- --self-test --toolbar-self-test --glass-preview retains a temporary tools/palette fixture for live inspection.

## v0.15.14 — library note hover illumination

- Hovering a note card highlights its thumbnail border and adds an accent-colored glow plus subtle background across the thumbnail/title/date area. The effect fades over 160ms unless Reduce Motion is enabled. Ink previews are not washed out by an overlay.
- Transparent native tracking views use activeAlways/inVisibleRect mouse-entry/exit/move tracking for the complete card and return nil from hitTest, preserving open/favorite/context-menu behavior. This also supports libraries that are not the keyboard-active window.
- Signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED, including full-card native tracker geometry assertions and direct fixture mouseEntered/mouseExited delivery. Inspected /tmp/lightnote-library-hover.png: blue border/glow/background appeared on one card, neighboring card remained neutral. Computer-use click probes did not reliably deliver hover entry, so physical pointer movement is not claimed as verified by those probes. Existing creation/open auto-dismiss and folder/rename/save regressions passed.

## v0.15.15 — favorite star hover motion

- Favorite buttons scale to 1.12 on hover with a short spring and 0.96 while pressed, returning to 1 on exit. Reduce Motion keeps scale at 1 without animation. Favorite toggle/action and surrounding card layout are unchanged.
- Signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED. Native hover animation timing was not separately captured; no new tests were added for this visual-only style.

## v0.15.16 — automatic library file checks

- Removed the refresh button. The library controller starts one five-second common-run-loop timer when presented, scans while visible/non-minimized and not busy, and invalidates the timer on window close. Reopening performs the usual immediate scan and restarts monitoring.
- Periodic refresh compares note paths/modification dates and folder paths before canceling preview work or publishing view changes. Unchanged scans leave cards/previews untouched; changed files/folders trigger the existing refresh path. Scans can run while preview rendering is underway; mutations defer that tick.
- Signed universal release on arm64: NOTE_LIBRARY_TEST_PASSED. A file written directly to the isolated current folder was discovered by the actual five-second timer (no explicit refresh), an unchanged scan emitted zero objectWillChange notifications, and a file added after closing remained undiscovered after 5.3 seconds. Existing document auto-dismiss/reopen, template and hover-render regressions passed. No real multi-device iCloud synchronization test was performed.

## v0.15.17 — hover feedback for file/help/history actions

- Library, Save, Help, Undo and Redo now use a shared rounded hover background and darker pressed background, with at least 40x44pt targets. Disabled history actions are dimmed and do not highlight; Reduce Motion removes custom transitions. Actions and shortcuts are unchanged.
- Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED on retry. Initial synthetic toolbar run missed an existing eraser corner click; unchanged retry passed. The existing test covers drawing/color corner clicks and tooltips, not a dedicated animation capture for these five newly styled actions. No new tests were added for this visual-only style.

## v0.15.18 — moving palette glass droplet

- A single non-hit-testing droplet lens follows the hovered color, settles on the selected preset on exit, and springs to a newly selected color. Hover only changes presentation; it never assigns the pen color. Native clear glass on macOS 26+ refracts the swatch with a thin highlight; fallback uses an outline without covering pigments. Custom colors outside the presets have no resting lens.
- Lens position uses the existing 44pt preset geometry, with mild hover stretch. Reduce Motion disables the springs/stretch and Reduce Transparency uses the outline fallback. Existing selected-color ring is retained.
- Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED (tool/color corner clicks and tooltip regressions). Live isolated preview captured with blue resting lens; clicking Red visibly moved the lens to Red and retained readable swatches. Hover-only movement/animation timing and older OS/accessibility fallback were not separately captured.

## v0.15.19 — draggable palette lens matching the reference interaction

- Added a simultaneous drag gesture in palette coordinates. The lens follows a continuous, edge-clamped pointer position while held, expands horizontally/vertically, and springs onto the release color when let go. Hover and ordinary button/number selection remain supported. The actual pen color commits at release, not while previewing intermediate colors.
- GestureState resets transient lens position on completion/cancellation; delayed click-suppression reset prevents the starting button from overwriting the release color. Decoration remains non-hit-testing; Reduce Motion skips spring/expansion.
- Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED, including a queued native blue-to-green mouse drag that asserts the release color rather than the original button. Existing 16 tool-corner/20 palette-corner actions and tooltips passed. Live isolated computer-use drag from blue toward orange showed the lens anchored at orange afterward. Exact GIF optical/animation timing is not pixel-matched or separately recorded.

## v0.15.20 — moving tool lens and sticker press motion

- Eight drawing tools share the palette's clear-glass droplet: hover follows a tool, drag follows a continuous clamped position and expands the lens, release selects the destination and springs into place. The starting button cannot overwrite a drag destination. Keyboard-driven changes and upward tooltips are preserved; hover does not change the actual tool.
- Shared ToolbarDroplet replaces PaletteDroplet. Laser lens glow uses red; other tools use the accent. Sticker retains its sheet action and gains mild hover/pressed scale feedback. Reduce Motion disables custom expansion/springs.
- Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED, including new queued native pen-to-ellipse release selection, existing palette blue-to-green drag, 16 tool-corner and 20 palette-corner clicks and tooltips. A live isolated computer-use drag from selection to ellipse showed the lens settled on ellipse. Sticker press animation was implemented but not separately filmed.

## v0.15.21 — app appearance preference

- Preferences now starts with an Appearance (모양) tab offering 시스템 설정 따르기 / 라이트 모드 / 나이트 모드. Stores a separate version-independent appearance key; invalid/missing values default to system without changing drawing settings. Application startup applies the saved preference, and shared preference notifications apply changes immediately via NSApp.appearance. System clears the app override so AppKit can track OS appearance. Paper/ink settings remain independent.
- Signed universal release on arm64: APP_SELF_TEST_PASSED, including default/invalid mode fallback, saving/reloading Light and Dark, named Aqua/Dark Aqua application overrides, and nil override for System. Existing drawing/save/selection regressions passed.
- Live isolated --self-test --toolbar-self-test --appearance-preview fixture: clicked Light and Dark and inspected the corresponding bright/dark settings surface and selected radio value; clicked System and verified its selected value. Physical OS theme toggling and a whole-process restart with production user defaults were not performed; startup reapplication is covered via preference reload/application helper checks. Test fixtures use separate defaults and do not alter OS appearance or personal preferences.

## v0.15.22 — fitted, elastic toolbar glass surface

- Replaced circular lenses with continuous rounded rectangles matching the button artwork (38x38pt). Removed 1.32x/1.22x enlargement; drag now subtly stretches to 42x36 within the 44pt slot footprint and settles back to 38x38. Motion uses a short interactive spring while tracking and more damped release/selection springs. Reduced rim brightness and glow.
- Tool icons and palette swatches are drawn in a non-hit-testing, accessibility-hidden foreground pass above the glass so refraction does not inflate/blur them into giant colored blobs. Actual button actions and accessible labels remain on the original full-size targets.
- Live isolated preview inspected: rounded glass aligns with button shape, original-sized color circles/icons remain visible, and hover lens no longer becomes a large orb. Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED, including tool and palette destination-drag assertions, corner clicks and tooltip regressions. Visual/optical feel remains OS-dependent and animation was not exported as a movie.

## v0.15.23 — connected native glass toolbar bars

- Replaced the separate SwiftUI tool/palette tiles, custom lens overlays and drag/spring implementation with one NSSegmentedControl for each row. macOS 27 uses the public tabs role, the same native family used for preferences tabs; AppKit owns the connected track, lens, press/drag tracking and selection effects. Older OS versions use their native segmented control.
- Tool symbols and color swatches are native segment images with accessibility descriptions. Custom colors clear preset selection rather than selecting a false preset. Content keys avoid rebuilding native segments on every selection, preserving system animation. Existing upward tooltips use non-hit-testing anchor views per segment.
- Native segments initially rejected extreme corner clicks; a public NSSegmentedCell hitTest override extends tracking to full bounds, preserving 44pt targets without drawing separate boxes. Alignment insets are zero and segment distribution fills equally. No private APIs are used.
- Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED, including native component/segment-count/tab-role assertions, custom-color no-selection, existing tool/palette release-drag selection, 16 tool-corner and 20 color-corner actions, and tooltip tests. Live isolated screenshot showed continuous tool and palette rails; computer-use drag changed selection from rectangle selection to free-arrow, confirmed in accessibility state. Native visual details depend on OS; exact GIF frames were not reproduced or exported.

## v0.15.24 — distinct background for toolbar glass bars

- Tool and palette rails now sit on a separate 36pt capsule backplate with a subtle top-to-bottom fill, accent/white rim and shallow shadow. The native segmented control and system lens interaction remain unchanged. Backplate drawing is non-hit-testing and does not alter the 44pt targets or layout widths.
- Appearance-dependent light/dark fills and an opaque Reduce Transparency fallback preserve contrast.
- Live isolated dark-mode preview inspected: both rails are visibly separated from the toolbar and symbols/swatches remain readable. Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED, including native component/role, custom color, tool/palette drags, corner clicks and tooltip regressions. No new tests were added for this decorative background; light/fallback rendering was compiled but not separately captured.

## v0.15.25 — keyboard-driven selection glide

- Programmatic tool/preset changes animate a native glass selection view between segments over 260ms, then hand back to the native segmented selection. The actual NoteState changes immediately; no intermediate tools/colors are committed. AppKit's selectedSegment property has no default animator on this SDK, so animating the real NSView frame is used instead of relying on an ineffective property animator.
- Transition views are non-hit-testing siblings of the control, with generation-checked completion and presentation-frame retargeting. A new click cancels the transition and synchronizes current model selection before native tracking. Native mouse tracking is not overwritten by incoming model updates; genuine release events are mapped to equal 44pt segment targets to preserve edge clicks. The wrapper occupies the 58pt toolbar row with a centered 44pt control.
- Reduce Motion applies programmatic selections without animation. Initial/no-preset selections remain immediate. Native mouse drag/press effects, tooltip positioning and full targets remain in place.
- Signed universal release on arm64: TOOLBAR_HIT_TEST_PASSED. New assertions check intermediate CALayer presentation positions at 70ms for tool and color transitions, rapid retargeting to the final tool/color, plus existing native tool/palette drags and 36 corner clicks. Live isolated preview received actual R and 4 keyboard input through the canvas/window path and showed rectangle/green selected afterward. The preview canvas is hidden to avoid covering the toolbar; no personal document or defaults were used. Motion timing was verified by intermediate positions, not exported as a movie.

## 0.15.42 대용량 필기 렌더링

동일한 Mac에서 Swift 최적화 빌드로 [렌더링 벤치마크](TESTING.md)를 실행했다. 합성 노트에는 5만 획이 있으며 첫 화면에는 500획이 보인다. 첫 화면은 캔버스 생성과 최초 그리기를 합쳐 한 번 측정했다. 나머지는 41회 측정한 중앙값이다.

| 측정 구간 | 변경 전 | 0.15.42 설치본 |
| --- | ---: | ---: |
| 캔버스 생성과 첫 그리기 | 270.07 ms | 61.45 ms |
| 화면 전체 760×640 pt | 53.79 ms | 37.80 ms |
| 부분 영역 96×96 pt | 16.52 ms | 0.57 ms |

첫 화면의 RGBA 해시는 1천 획 및 5만 획 노트에서 변경 전후 모두 일치했다. 측정에는 파일 디코딩, 디스플레이 출력과 물리 펜 입력 시간이 포함되지 않는다. 한 화면에 획이 밀집할수록 그리기 비용은 커진다.

코어 테스트 35개, 설치본의 부분 영역 픽셀 검사와 앱 자체 검사, 백그라운드 저장 및 외부 변경 검사가 통과했다.

## 0.15.44 모눈 자석 정렬

코어 테스트 43개가 통과했다. 앱의 합성 마우스 이벤트로 Shift 직선, A 직선 화살표, 굵은 선의 선택 이동, ⌥를 누르고 뗄 때의 좌표 복원, 일반 필기와 무지의 동작을 검사했다. 캔버스 렌더링 결과에서 두 끝점의 십자 표시와 이동 중의 정렬선을 확인했다.

별도 진단 빌드에서 모눈 간격을 30pt로 바꾼 뒤 스크롤한 위치에서 50%, 100%, 200%, 400% 배율을 검사했다. 화면에서 2pt 떨어진 입력은 모눈 교차점에 붙고 6pt 떨어진 입력은 자유롭게 유지됐다. 실제 Apple Pencil이나 Sidecar 입력은 이 검사에 포함되지 않는다.

## 0.15.45 선택 객체의 크기와 획 굵기

디버그와 릴리스 구성에서 각각 코어 테스트 47개가 통과했다. 앱의 합성 드래그 검사에서 사각형, 선, 점, 자유 화살표를 함께 2배로 확대했다. 드래그 중과 마우스를 놓은 뒤 모두 4pt 선이 8pt로, 지름 6pt인 점이 12pt로 표시됐다. 두 화면의 선택 테두리와 자물쇠 위치가 일치했고 저장·재열기, 실행 취소·다시 실행 후에도 각 객체의 굵기와 모양이 보존됐다. 네 변의 손잡이, 반대쪽 모서리로 축소, 이미지 데이터와 펜 설정 유지도 확인했다.

## 0.16.0 PDF 문제집

디버그와 릴리스 구성에서 코어 테스트 52개가 모두 통과했다. 120페이지 문제집 마지막 장에 추가한 필기의 복구, 원본 없이 다시 열기, 페이지 경계에 걸친 획, 이미지 방향과 추가 페이지, 내보내기 오류 시 기존 파일 보존을 확인했다. 설치본에서 캔버스, 보관함, 백그라운드 저장과 외부 변경 검사가 통과했다.

한국어 코딩 문제 3장으로 만든 예시에서 회전된 두 번째 장과 잘라낸 세 번째 장을 포함해 원본과 출력 페이지의 방향과 크기를 대조했다. Poppler로 출력 세 장을 렌더링해 필기 위치를 확인하고 pypdf로 추출한 한국어와 코드가 공백을 제외하고 일치하는지 확인했다. 별도 암호가 필요한 PDF는 가져오기를 거절했다. 네이티브 검사는 합성 이벤트와 임시 파일을 사용했고 실제 파일 선택 대화상자 클릭과 Apple Pencil 입력은 포함하지 않았다.

## 0.16.1 첫 획 직후 단축키

수정 전에는 Chrome에서 돌아와 짧게 그린 직후 입력 대상이 캔버스에서 창으로 바뀌면 한글 자판 E를 눌러도 펜으로 남았다. 이때 이벤트가 편집 창에 도착했지만 앱과 창의 활성화가 끝나지 않았다. 필기를 시작해 활성화를 기다리는 창은 다른 키 창이 없을 때 이 첫 단축키를 처리하도록 변경했다.

설치본에서 포커스 검사 3회가 모두 통과했다. Finder와 Chrome을 실제로 전환하고 첫 획 직후 E·F와 ⌘ 선택 및 해제, 도움말 닫기 직후 V, 툴바 이후 두께와 색상, 텍스트 입력과 노트 두 개의 독립적인 도구 상태를 확인했다. 마우스와 키보드 이벤트는 앱에 직접 보냈다. 실물 키보드, Sidecar 및 Apple Pencil은 검사에 포함하지 않았다.

일반 앱 검사와 툴바 검사도 통과했다. 코어 테스트는 디버그와 릴리스 구성에서 각각 52개가 통과했다.

## 0.16.2 채팅에서 Sidecar 필기로 복귀

이전 검사는 단축키를 노트에 직접 전달해 다른 앱으로 키가 전달되는 문제를 검출할 수 없었다. 별도 프로세스의 입력란을 만들고 대상 앱을 지정하지 않은 키 이벤트를 macOS로 보냈다. 수정 전에는 다른 앱의 패널이 키보드 입력을 유지해 E가 입력란에 들어가는 경우를 재현했다. 첫 수정 후에는 두 번째 전환에서 문제가 남아 있어 다음 필기 시작 시에도 입력 대상을 갱신했다.

설치본에서 기본 화면의 일반 창·비활성화 패널과 Sidecar 화면의 테스트 노트를 사용했다. 두 종류의 창에서 시스템 드래그와 편집 창에 직접 전달하는 획을 각각 두 번씩 검사했다. 최종 검사 8회에서 E와 F가 모두 지우개와 펜으로 전환됐고 채팅창의 내용이 유지됐다. 중간에 채팅창을 다시 클릭하면 글자를 입력할 수 있었다. 실제 Apple Pencil 접촉과 개인 채팅 앱의 대화 입력은 검사하지 않았다.

일반 활성화 호출을 생략한 별도 진단 빌드에서도 기존 프로세스가 다시 활성화되는 것을 확인했다. 이 추가 활성화 요청은 같은 번들 ID로 실행 중인 앱이 하나일 때만 사용한다. 설치본에서 Finder 검사 도중 Chrome이 전면으로 바뀌어 한 번 시간 초과가 발생했고, 재검사에서 Finder·Chrome 전환과 도움말·텍스트 편집·문서 두 개 검사가 통과했다. 일반 앱 검사, 툴바 검사와 코어 테스트 52개도 통과했다.

## 0.16.3 사각형 모눈 정렬

디버그와 릴리스 구성에서 코어 테스트가 각각 54개 통과했다. 모눈 간격 20pt와 30pt에서 두 축을 독립적으로 맞추는 동작, 얇은 사각형의 폭과 높이 보존, 확대 상태의 정렬 범위와 역방향 정사각형을 검사했다.

진단 빌드에서 같은 드래그를 일반 사각형, ⌥로 정렬 해제, ⌘로 정사각형 제한, 그리기 완료 순으로 렌더링해 비교했다. 표시가 실제 시작·끝 모서리를 따라갔고, 완료 후 표시가 사라졌다. 문서를 인코딩한 뒤 다시 읽어 정사각형의 위치와 한 변 길이 140pt가 유지되는 것을 확인했다. 앱 검사는 합성 입력을 사용했으며 실물 Apple Pencil은 포함하지 않았다.

## 0.16.4 사각형 시작점 고정

디버그와 릴리스에서 코어 테스트가 각각 55개 통과했다. 얇은 사각형, 작은 정사각형, 드래그 방향 전환에서도 처음 붙은 모서리가 고정됐다. 설치본의 앱 자체 검사에서 시작점 미리보기, ⌥ 정렬 해제와 복귀, 모눈 정렬 및 저장을 확인했다.

진단 빌드의 편집 창에 macOS 포인터 이동 이벤트를 보내 (123, 98)에서 (120, 100) 교차점이 표시되는 것을 확인했다. 같은 위치에서 합성 입력으로 왼쪽 아래까지 그린 폭 4pt 사각형의 오른쪽 위 모서리는 (120, 100)에 남았다. 별도 렌더링 검사에서 누르기 전과 직후 이미지가 일치했고, 폭을 넓힌 뒤 저장하고 다시 읽은 좌표도 일치했다. 실물 Apple Pencil 입력은 검사하지 않았다.

## 0.16.5 클릭 신호가 누락된 펜 입력

수정 전 편집 창에 합성한 AppKit 이벤트를 전달했다. 클릭 없이 필압과 이동만 전달하면 한 획도 남지 않았다. 클릭으로 시작한 뒤 필압이 0인 독립 태블릿 이벤트만 보내고 클릭 해제를 생략하면 획이 끝나지 않았다. 두 입력 순서가 실패하는 것을 확인한 뒤 일반 앱 검사에 포함했다.

진단 빌드에서 클릭 없는 필압, 첫 드래그부터 시작, 늦게 온 클릭, 클릭 해제 누락, 정상 클릭을 번갈아 1,000회 입력했다. 매번 시작점과 마지막 접촉점이 맞고 한 획씩 추가됐으며 문서를 인코딩하고 다시 읽어 개수를 확인했다. 50%, 100%, 200% 배율에서 서로 다른 위치에 그린 파란 획의 픽셀은 각각 44개, 264개, 1,072개였다. 각 획을 실행 취소하면 해당 영역의 파란 픽셀이 0개가 됐고 다시 실행하면 같은 수로 돌아왔다.

Sidecar 화면의 합성 필압 검사에서 비활성화 패널을 사용하는 테스트 채팅창으로 두 번 돌아간 뒤 E가 채팅창에 들어가는 현상도 재현했다. 두 번째 접촉 시 앱 내부에서는 기존 키보드 입력용 패널이 여전히 키 창으로 표시됐다. 이 경우에만 접촉 시 편집 창을 다시 키 창으로 만들어 입력 대상을 갱신했다.

0.16.5 빌드 90 설치본에서 일반 앱 검사, 툴바 클릭 검사와 Finder·Chrome·다중 편집 창 전환 검사가 통과했다. 진단 빌드에서 Finder 전환을 시도할 때 Chrome이 전면에 남은 경우가 있어 재검사했다. Sidecar 화면의 임시 노트와 별도 프로세스의 입력란을 사용해 일반 창과 비활성화 패널에서 각각 합성 필압, 직접 전달한 마우스 이벤트, 시스템 마우스 드래그를 두 번씩 검사했다. 12번 모두 획이 저장 대상에 추가되고 E와 F는 도구만 변경했으며 입력란의 글자는 유지됐다. 실제 Apple Pencil 접촉은 검사하지 않았다. 코어 테스트 55개와 설치본의 arm64·x86_64 구성 및 코드 서명 검증도 통과했다.

## 0.16.6 Apple Pencil 측면 두 번 탭

지우개로 바꾸기 전에 사용한 도구를 노트별로 기억한다. 일반 앱 검사에서 각 도구와 지우개 사이를 전환했다. 지우개를 여러 번 고르거나 ⌘로 잠시 선택을 사용해도 직전 도구가 유지됐다. 입력 중이던 획을 마친 뒤 지우고, 펜으로 돌아왔을 때 색과 굵기가 유지되는 것도 확인했다.

진단 빌드에서 AppKit의 응답 체인을 통해 `changeMode(with:)`를 호출하고, 편집 창 이벤트와 응답 체인으로 레이저와 지우개 사이를 20회 왕복했다. 두 노트를 열어 활성 노트만 변경되는지, 도움말이나 텍스트 편집 중에는 바뀌지 않는지 검사했다. 합성 이벤트를 앱 전체의 `NSApplication.sendEvent`에 직접 전달한 별도 실험에서는 진단 프로세스가 종료됐다. 이 방식은 앱 코드와 내장 검사에 사용하지 않는다. 실물 Apple Pencil의 측면 두 번 탭은 확인하지 않았다.

0.16.6 빌드 91 설치본에서 일반 앱 검사가 통과했다. 코어 테스트 55개와 코드 서명, arm64 및 x86_64 구성도 확인했다. 진단 빌드에서 창 전환 검사가 통과했다. 기존 앱이 실행 중인 상태에서 설치본과 별도 식별자를 사용한 복사본으로 재검사했을 때 Finder 전환 중 테스트 창이 포커스를 잃었고 툴바 검사도 툴팁 표시 단계에서 실패했다. 실행 중인 편집 창은 종료하지 않았다.

## 0.16.7 Apple Pencil Pro 스퀴즈와 빠른 도구

SwiftUI의 `onPencilSqueeze`에서 완료된 동작만 처리한다. macOS의 기본 스퀴즈 동작인 빠른 팔레트를 선택했고 S로 같은 동작을 실행할 수 있다. 일반 앱 검사에서 기존 S 단축키 보존과 새 단축키 저장을 확인했다.

진단 빌드의 편집 창에서 한글 입력 상태의 S, 다시 누르기, Esc, 첫 번째와 마지막 색, 빨간색, 3.0pt와 사각형을 합성 입력으로 확인했다. 버튼 아래에 획이 생기지 않았으며, 바로 P로 펜으로 전환할 수 있었다. 라이트와 다크 모드에서 팔레트 렌더링을 확인했다.

Finder 전환 검사는 테스트 창의 가시성 조건에서 시간 초과가 났다. 이후 화면이 잠겨 별도 빠른 도구 검사는 창 활성화 단계에서 중단됐다. 임시 복사본에서만 창 포커스를 모의해 두 창 전환, 텍스트 입력과 도움말 차단, 필기 중 동작 무시, 첫 획 색상과 굵기 보존, 740×475 창의 250% 확대 상태에서 네 모서리에 번갈아 띄운 버튼 23개의 선택을 확인했다. 실물 Apple Pencil Pro의 스퀴즈와 Sidecar를 통한 이벤트 및 호버 위치 전달은 미검증이다.

0.16.7 빌드 92의 설치본에서 일반 앱 자체 검사와 코드 서명 확인이 통과했다. 설치본과 빌드 결과의 실행 파일이 같고 arm64 및 x86_64가 포함되어 있다. 코어 테스트 55개도 통과했다.

## 0.16.8 도구 입력과 필기 포커스

macOS 27.3에서 수정 전 도구 버튼의 누름 처리가 놓기 이벤트를 기다리며 반환되지 않는 동작을 재현했다. 테스트 타이머가 놓기 이벤트를 보내 안전하게 검사를 종료했다. [Apple TN3212](https://developer.apple.com/documentation/technotes/tn3212-adopting-gesture-recognizers-for-sidecar-touch-support)에 따라 도구·색상 선택기에서 컨트롤의 마우스 메서드 재정의와 현재 이벤트 추정을 제거했다. 마우스와 태블릿의 누름·이동·놓기는 일반 뷰에서 각각 처리하고, macOS 27부터는 직접 터치용 탭·드래그 인식기가 같은 버튼 영역을 사용한다.

또한 클릭 없이 필압으로 시작한 획의 마지막 신호가 없으면 다음 컨트롤의 드래그가 획에 섞이는 문제를 재현했다. 수정 후에는 기존 획이 마지막 필기 좌표에서 끝나고 컨트롤이 놓기 이벤트를 받았다. 취소된 입력 다음의 새 획도 확인했다.

Finder 전환 중 LightNote가 다시 활성화됐을 때 다른 테스트 창이 키 창이 되면서 필기 창으로 단축키가 전달되지 않는 상황을 확인했다. 진행 중인 필기 포커스 요청을 앱 활성화 시점에 마치도록 변경했다. 진단 빌드에서 Finder·Chrome 전환, 여러 노트, 텍스트 입력, 도움말, 도구·색상 양쪽 모서리 및 드래그, 빠른 도구와 펜슬 두 번 탭 전달 검사가 통과했다. 코어 테스트 55개도 통과했다.

연결된 Sidecar 화면에서 별도 테스트 채팅창과 비활성 패널을 사용했다. 각 창에서 합성 필압만 보내는 검사와 시스템 포인터 드래그 검사를 두 차례씩 진행했다. 모든 전환에서 E와 F로 도구가 바뀌었고 테스트 입력란에는 단축키 문자가 남지 않았다. 직접 터치 인식기의 등록을 검사했으며, 실제 손가락·Apple Pencil 입력과 이전 macOS의 동작은 확인하지 못했다.

임시 진단 빌드로 툴바 누름 중 단축키 전환, 누름 취소, 필압 해제 신호 누락 후 지우개 선택을 한 세트로 50회 반복했다. 매회 단축키와 버튼이 작동하고 획에는 필기 좌표만 남았다.

0.16.8 빌드 93 설치본에서 일반 검사, 툴바, 빠른 도구, Finder·Chrome 창 전환과 단축키 검사가 모두 통과했다. arm64와 x86_64 모두 포함됐고 서명 및 빌드 결과와 설치본의 실행 파일 일치 여부를 확인했다.

## 0.16.9 가로 스크롤 시 페이지 번호 중복

수정 전 모눈종이의 4페이지 경계를 100% 배율에서 가로로 스크롤하며 80픽셀씩 다시 그렸을 때 640픽셀 안에 ‘4 페이지’가 8번 찍혔다. 번호의 기준점을 용지 왼쪽으로 고정한 뒤 같은 조건에서 1번만 표시됐다.

앱 자체 검사에서 25%, 100%, 250%, 400% 배율 모두 빈 용지의 전체 렌더링과 구간별 렌더링이 픽셀 단위로 일치했다. 별도 모눈종이 검사에서는 글자 중간에서 구간을 나눠도 번호의 어두운 픽셀이 일치했다. 구간 경계의 모눈선에는 미세한 밝기 차이가 있었다.

0.16.9 빌드 94 설치본에서 일반 앱 자체 검사와 서명 검사가 통과했다. 설치본에 arm64와 x86_64가 포함되고 빌드 결과와 실행 파일이 일치함을 확인했다. 코어 테스트 55개도 통과했다.
