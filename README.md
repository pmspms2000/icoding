# icoding

iPad 우선 네이티브 코딩 앱. 코드를 **iPad 안에서 직접(온디바이스)** 실행하는 모바일 IDE를 목표로 한다.

목표 언어는 **C++**. iOS는 임의 기계어 실행/JIT을 금지하므로, **WebAssembly 인터프리터(WasmKit)** 로
코드를 해석 실행해 정책 제약을 우회한다. 최종적으로 clang을 WASM으로 컴파일해 내장하고,
사용자 C++ → wasm 컴파일 → 실행까지 기기 안에서 처리한다(a-Shell 방식).

> 무료 · 앱 이름 icoding 확정.

---

## 단계(Milestone)

| 단계 | 목표 | 상태 |
|---|---|---|
| **M1** | 앱에 WASM 인터프리터 내장 → wasm 모듈 기기 내 실행 | ✅ 동작 (데모 모듈이 42 반환) |
| **M2** | 미리 컴파일한 C 프로그램을 wasm으로 실행 (printf 출력 연결) | ✅ 동작 (hello.wasm 실행 → `sum 1..100 = 5050`) |
| **M3** | `clang.wasm` 내장 → 앱 안에서 C++ → wasm **컴파일** | ✅ 동작 (에디터 C++ → 실행까지 ~7초) |
| **M4** | 컴파일 → 실행을 Run 버튼 하나로 연결 | ✅ M3에 포함되어 완료 |

### M2 구현 메모
- WASI(`wasm32-wasi`) 프로그램을 **WasmKitWASI**로 실행. printf 등 시스템 호출은 WasmKit이 Swift로 구현한 WASI 호스트 함수로 처리.
- stdout/stderr는 POSIX 파이프(iOS 허용)로 캡처해 콘솔에 표시. `WASIBridgeToHost`는 dealloc 전 `close()` 호출 필수.
- 번들 리소스 `icoding/Resources/hello.wasm`은 **wasi-sdk 33**(`clang --target=wasm32-wasi`)로 `hello.c`를 컴파일한 산출물.

### M3 구현 메모 (기기 내 C++ 컴파일)
- **Toolchain/**: wapm `clang/clang` 패키지의 `clang.wasm`(45MB, clang 8.0.1) + `wasm-ld.wasm`(28MB) + 패치된 `sysroot/`(17MB). 폴더 참조로 앱에 번들(+89MB).
- 파이프라인(`CppToolchain.swift`): 소스 → `/work`(임시폴더) 저장 → clang -cc1 컴파일 → wasm-ld 링크 → 결과 wasm 실행. WASI엔 posix_spawn이 없어 컴파일/링크를 별도 실행.
- **preview0 시밍**(`WasmEngine.swift`): 이 clang은 구버전 `wasi_unstable` ABI를 임포트 → preview1 호스트 함수를 재사용하되 `fd_seek` whence 재매핑, `fd/path_filestat_get` 구조체 재배치만 변환.
- sysroot 패치 2건: `bits/alltypes.h`의 wint_t를 직접 typedef, clang 내장 헤더(wasi-sdk 33)를 `sysroot/lib/clang/8.0.1/include`로 복사(+`-resource-dir`).
- C++는 `-fno-exceptions -fno-rtti` (구버전 libc++abi 한계로 예외 미지원). 경고는 `-w`로 숨김(채점 사이트 방식).
- **표준입력 지원 (대화형)**: 실행은 `WasiSession`으로 — 출력은 파이프에서 도착하는 대로 콘솔에 스트리밍, 프로그램이 `cin`에서 블록되면 콘솔 아래 입력줄로 실행 중에 입력을 보낼 수 있다(EOF 버튼 포함). "입력 (stdin)" 칸의 내용은 시작 시 먼저 흘려보낸다. 주의: 세션의 파이프 FileHandle은 참조를 유지해야 하며(해제 시 fd가 닫혀 SIGPIPE로 앱 사망), `signal(SIGPIPE, SIG_IGN)` 방어도 넣었다.
- **`<bits/stdc++.h>` shim** 제공(`sysroot/include/bits/stdc++.h`) — 코드트리/백준 스타일 코드 지원. thread/mutex 계열은 WASI에 없어 제외.
- **compiler-rt builtins**: libc++ sort가 `__lttf2`(f128 비교) 등을 요구 → LLVM 8 시절 `libclang_rt.builtins-wasm32.a`(jedisct1 저장소 2019-04 커밋)를 sysroot lib에 추가, 항상 `-lclang_rt.builtins-wasm32`로 링크. (최신 wasi-sdk의 builtins는 오브젝트 포맷이 새로워 wasm-ld 8이 못 읽음 — "Invalid symbol type")
- **크래시 픽스**: Xcode 빌드에서 WasmKit direct-threaded 인터프리터가 세그폴트 → `EngineConfiguration(threadingModel: .token, stackSize: 16MB)` 강제. 실행은 256MB 스택 전용 스레드에서.
- **Stop 버튼**: WasmKit에 취소 API가 없어 vendor 복사본을 직접 패치 — `ExecutionCancellation` 플래그 + token 루프에서 65536 명령마다 확인(`Execution.swift`). `WasiSession.cancel()`은 플래그 설정 + stdin 닫기(블록 해제). 무한 루프/입력 대기 모두 즉시 중단 확인. WasmKit 업데이트 시 이 패치 재적용 필요.
- **속도**: Release 기준 컴파일+링크+실행 ~7초. Debug(-Onone)는 3분+라 **공유 스킴이 Run(⌘R)을 Release로 실행**하도록 설정됨. 앱 디버깅이 필요할 때만 스킴에서 Debug로 변경.

---

## 빌드 / 실행

- 필요 환경: macOS + **Xcode 16+**, **iOS 18+** 시뮬레이터 또는 기기
- `icoding.xcodeproj`를 Xcode로 열고 → iPad 시뮬레이터 선택 → `⌘R`
- 현재 화면: 코드 에디터 + 콘솔 + **Run** 버튼. Run을 누르면 내장 WASM 데모가 기기 내에서 실행됨(M1 증명).

명령행 빌드 검증:
```
xcodebuild -project icoding.xcodeproj -scheme icoding \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' build
```

---

## 구조

```
icoding/
├─ icodingApp.swift    # 앱 진입점 (첫 화면 = 파일 목록)
├─ FileListView.swift  # 파일 목록: 생성(+)/이름변경/삭제, 탭 → 에디터
├─ FileStore.swift     # Documents/sources/*.cpp 실제 파일로 저장 (파일 앱에서 보임)
├─ IDEView.swift       # 에디터(자동 저장) + stdin 칸 + 실시간 콘솔(대화형 입력줄) + Run/Stop
├─ CppToolchain.swift  # 컴파일(clang.wasm) → 링크(wasm-ld.wasm) 파이프라인
└─ WasmEngine.swift    # WasmKit 래퍼: WASI 실행, preview0 시밍, 대화형 세션, 취소
Toolchain/             # clang.wasm + wasm-ld.wasm + 패치된 sysroot (앱에 번들, ~89MB)
Info.plist             # 부분 plist (파일 앱 공유 키만; 나머지는 자동 생성 병합)
vendor/
└─ WasmKit/            # 로컬 패키지(WasmKit 0.3.0) + icoding 패치:
                       #  - .treatAllWarnings(as:.error) 제거 (빌드 충돌)
                       #  - Debug에도 -O (인터프리터 속도)
                       #  - ExecutionCancellation (Stop 버튼용 협조적 취소)
```

### 에디터 (2026-07-04)
- `CodeTextView` = UITextView 래퍼. TextEditor를 버린 이유: 스마트 따옴표가 `"` → `“` 로 바꿔 컴파일 에러를 유발. 스마트 따옴표/대시/맞춤법 전부 끔.
- 네이티브 편집: 드래그 선택, ⌘C/⌘V/⌘X/⌘Z/⌘A, ⌘F 찾기/바꾸기.
- 단축키: **⌘S 저장, ⌘↩ 실행, ⌘. 중단** (SwiftUI keyboardShortcut, 하드웨어 키보드).
- **자동완성**(`CppCompletion.swift`, 정규식 기반 즉시응답 — clang 완성은 요청당 수 초라 비실용): 키보드 위 제안 바(inputAccessoryView). ① `obj.`/`obj->` → 선언 스캔으로 타입 추정, STL 멤버 사전(vector/string/map 등) 또는 사용자 struct 본문 파싱 멤버 제안 ② `std::` → 자주 쓰는 심볼 ③ 2글자+ 단어 → 버퍼 식별자+키워드 프리픽스 완성. 함수는 `()` 붙이고 커서 안으로. 시뮬레이터에선 소프트웨어 키보드(⌘K) 켜야 바가 보임.
- **문법 강조**: 정규식 기반 전체 재색칠(키워드=분홍, 타입=청록, 문자열=빨강, 주석=초록, 숫자=파랑, 전처리기=갈색). 속성만 변경이라 커서/undo 무영향.
- **핀치 줌**으로 글꼴 크기 조절(10~28pt, @AppStorage 저장). 시뮬레이터: ⌥+드래그.
- **파일별 입력(stdin) 저장**: `Documents/sources/.inputs/<이름>.input` 사이드카 (이름변경/삭제 시 함께 이동/삭제).
- **콘솔**: 에러 줄 빨강/경고 노랑 색칠, 🗑 지우기 버튼, 컴파일 실패 시 "에러 위치: n행" 요약 + `/work/` 경로 제거.
- 자동 괄호 완성(`shouldChangeTextIn`): `{([" '` 짝 완성 + 커서 가운데, 닫는 문자 건너뛰기, 빈 짝 백스페이스 시 동시 삭제, Enter 자동 들여쓰기(`{` 뒤 +4칸, `{|}`에선 닫는 괄호 정렬), 선택 감싸기. 단어 뒤 `'`(don't)는 예외 처리, IME 조합 중엔 개입 안 함. `textView.replace()` 사용으로 ⌘Z 언두 유지.
- 시뮬레이터 주의: ⌘S 등 일부 키는 Simulator 앱 메뉴가 가로챔(⌘S=스크린샷). 실기기에선 정상. 마우스 드래그 선택은 Simulator에서 **I/O ▸ Input ▸ Send Pointer to Device**(포인터 캡처) 켜면 실제 iPad처럼 동작.

### 앱 구조 (2026-07-04)
- **첫 화면 = 파일 목록**: 최근 수정 순. `+` 새 파일(문제풀이 스켈레톤), 스와이프/길게 눌러 이름변경·삭제.
- **에디터**: 타이핑 멈추면 0.8초 뒤 자동 저장, 화면 이탈/Run 시에도 저장. 화면을 나가면 실행도 중단.
- 파일은 `Documents/sources/*.cpp` 진짜 텍스트 파일 — `UIFileSharingEnabled`로 **파일 앱에서도 접근 가능**.

> **WasmKit를 vendoring한 이유:** WasmKit 매니페스트가 모든 경고를 에러로 처리하는데,
> Xcode가 패키지 경고를 자동 억제하면서 옵션이 충돌해 빌드가 깨진다. 이 설정은 프로젝트
> 빌드설정으로는 패키지 타깃에 전파되지 않아, 로컬 복사본에서 해당 한 줄을 제거했다.
> WasmKit 업데이트 시 이 패치를 다시 적용할 것.
