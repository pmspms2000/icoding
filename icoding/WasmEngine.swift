import Foundation
import WasmKit
import WasmKitWASI
import WASI
import WasmTypes
import SystemPackage

/// 기기 내(온디바이스) WebAssembly 실행 엔진.
///
/// 애플은 third-party 앱의 JIT/임의 기계어 실행을 금지하지만, WASM을 한 명령씩
/// 해석(interpret)하는 것은 허용된다. WasmKit은 순수 Swift 인터프리터라 이 경로로
/// iPad 안에서 코드를 실행할 수 있다.
enum WasmEngine {

    /// (module (func (export "answer") (result i32) i32.const 42))
    /// 손으로 만든 최소 wasm 바이너리. 외부 도구 없이 엔진 동작을 증명하기 위한 샘플.
    private static let demoModule: [UInt8] = [
        0x00, 0x61, 0x73, 0x6D, 0x01, 0x00, 0x00, 0x00,
        0x01, 0x05, 0x01, 0x60, 0x00, 0x01, 0x7F,
        0x03, 0x02, 0x01, 0x00,
        0x07, 0x0A, 0x01, 0x06, 0x61, 0x6E, 0x73, 0x77, 0x65, 0x72, 0x00, 0x00,
        0x0A, 0x06, 0x01, 0x04, 0x00, 0x41, 0x2A, 0x0B
    ]

    /// 주어진 wasm 바이너리에서 지정한 함수를 실행하고 결과를 반환한다. (M1)
    static func run(wasm: [UInt8], function: String) throws -> [Value] {
        let module = try parseWasm(bytes: wasm)
        let engine = Engine()
        let store = Store(engine: engine)
        let instance = try module.instantiate(store: store)
        guard let fn = instance.exports[function: function] else {
            throw EngineError.functionNotFound(function)
        }
        return try fn([])
    }

    /// M1 데모: 내장 wasm 모듈을 실행해 결과를 사람이 읽을 문자열로 돌려준다.
    static func runDemo() -> String {
        do {
            let result = try run(wasm: demoModule, function: "answer")
            return "✅ 기기 내 WASM 실행 성공\n반환값: \(describe(result))\n\n(JIT 없이 iPad 안에서 직접 실행됨)"
        } catch {
            return "❌ 실행 오류: \(error)"
        }
    }

    // MARK: - WASI 프로그램 실행 (표준출력 캡처 + preview0 시밍)

    struct WasiRun { let output: String; let exitCode: UInt32; let error: String? }

    private final class ResultBox { var value = WasiRun(output: "", exitCode: 0, error: "실행되지 않음") }

    /// WASI(wasm32-wasi) 모듈을 실행하고 stdout+stderr를 한 문자열로 캡처한다.
    /// preview1(WasmKit 기본) 위에 preview0(`wasi_unstable`) 시밍을 얹어, 구버전 WASI로
    /// 빌드된 clang/wasm-ld 같은 도구도 그대로 실행할 수 있다.
    ///
    /// clang 같은 대형 wasm은 인터프리터 재귀가 깊어 기본 스레드 스택(iOS 0.5~1MB)을
    /// 넘긴다. 큰 스택(256MB)을 가진 전용 스레드에서 실행해 세그폴트를 막는다.
    static func runWasi(wasm: [UInt8], args: [String],
                        preopens: [WASIBridgeToHost.Preopen] = [],
                        environment: [String: String] = [:],
                        stdinData: Data = Data()) -> WasiRun {
        let box = ResultBox()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.value = runWasiCore(wasm: wasm, args: args, preopens: preopens,
                                    environment: environment, stdinData: stdinData)
            done.signal()
        }
        thread.stackSize = 256 << 20   // 256MB 가상 스택
        thread.start()
        done.wait()
        return box.value
    }

    private static func runWasiCore(wasm: [UInt8], args: [String],
                                    preopens: [WASIBridgeToHost.Preopen],
                                    environment: [String: String],
                                    stdinData: Data) -> WasiRun {
        // stdin: 입력 텍스트를 파이프로 흘려보낸다. 쓰기는 별도 스레드에서
        // (64KB 파이프 버퍼보다 큰 입력의 데드락 방지), 다 쓰면 닫아 EOF 전달.
        let inPipe = Pipe()
        let inWrite = inPipe.fileHandleForWriting
        let inRead = inPipe.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async {
            if !stdinData.isEmpty { try? inWrite.write(contentsOf: stdinData) }
            try? inWrite.close()
        }

        let outPipe = Pipe()
        let readHandle = outPipe.fileHandleForReading
        let writeHandle = outPipe.fileHandleForWriting

        let box = OutputBox()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.data = readHandle.readDataToEndOfFile()
            done.signal()
        }

        var runError: String?
        var exitCode: UInt32 = 0
        ExecutionCancellation.isRequested = false   // 이전 실행의 취소 요청이 남지 않게 리셋
        do {
            let stdio = FileDescriptor(rawValue: writeHandle.fileDescriptor)
            let stdinFD = FileDescriptor(rawValue: inRead.fileDescriptor)
            let bridge = try WASIBridgeToHost(args: args, environment: environment,
                                              preopens: preopens,
                                              stdin: stdinFD, stdout: stdio, stderr: stdio)
            defer { try? bridge.close() }
            let module = try parseWasm(bytes: wasm)
            // token-threaded 인터프리터: Xcode 빌드에서 direct-threaded(musttail 의존)가
            // 세그폴트하므로 안전한 모델을 강제한다. stackSize는 clang의 깊은 재귀 대비 확대.
            let config = EngineConfiguration(threadingModel: .token, stackSize: 16 << 20)
            let engine = Engine(configuration: config)
            let store = Store(engine: engine)
            var imports = Imports()
            bridge.link(to: &imports, store: store)                 // wasi_snapshot_preview1
            installPreview0Shim(bridge: bridge, imports: &imports, store: store) // wasi_unstable
            let instance = try module.instantiate(store: store, imports: imports)
            exitCode = try bridge.start(instance)
        } catch {
            runError = "\(error)"
        }

        try? writeHandle.close()
        done.wait()
        try? readHandle.close()
        try? inRead.close()

        let text = String(data: box.data, encoding: .utf8) ?? ""
        return WasiRun(output: text, exitCode: exitCode, error: runError)
    }

    private final class OutputBox { var data = Data() }

    // MARK: - 대화형 실행 세션 (실시간 출력 스트리밍 + 실행 중 stdin 입력)

    /// 실행 중인 WASI 프로그램과의 대화형 세션.
    /// - 출력: 파이프에서 도착하는 대로 `onOutput` 콜백으로 스트리밍
    /// - 입력: `send(_:)`로 실행 중에 stdin에 쓸 수 있음 (cin이 블록된 상태에서 깨어남)
    /// - 종료: 프로그램이 끝나면 `onExit` 호출
    final class WasiSession {
        private let inWrite: FileHandle
        private let outRead: FileHandle   // 참조 유지 필수 — 해제되면 fd가 닫혀 프로그램이 SIGPIPE로 죽는다
        private let writeQueue = DispatchQueue(label: "icoding.wasi.stdin")

        /// 세션 시작. wasm 실행은 큰 스택의 전용 스레드에서 이뤄진다.
        init(wasm: [UInt8], args: [String],
             preopens: [WASIBridgeToHost.Preopen] = [],
             environment: [String: String] = [:],
             initialInput: Data = Data(),
             onOutput: @escaping (String) -> Void,
             onExit: @escaping (UInt32, String?) -> Void) {
            // 프로그램이 파이프에 쓸 때 상대편이 닫혀 있어도 프로세스가 죽지 않게 한다.
            signal(SIGPIPE, SIG_IGN)

            let inPipe = Pipe()
            let outPipe = Pipe()
            inWrite = inPipe.fileHandleForWriting
            outRead = outPipe.fileHandleForReading
            let inRead = inPipe.fileHandleForReading
            let outWrite = outPipe.fileHandleForWriting

            // 출력 스트리밍: 도착하는 대로 콜백. availableData가 비면 EOF.
            outRead.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    try? handle.close()
                } else if let text = String(data: data, encoding: .utf8) {
                    onOutput(text)
                }
            }

            // 미리 채워둔 입력(채점식 입력 칸)을 먼저 흘려보낸다. 파이프는 열어둔다.
            if !initialInput.isEmpty {
                writeQueue.async { [inWrite] in try? inWrite.write(contentsOf: initialInput) }
            }

            let inWriteRef = inWrite
            let thread = Thread {
                var runError: String?
                var exitCode: UInt32 = 0
                ExecutionCancellation.isRequested = false   // 새 실행 전 리셋
                do {
                    let stdio = FileDescriptor(rawValue: outWrite.fileDescriptor)
                    let stdinFD = FileDescriptor(rawValue: inRead.fileDescriptor)
                    let bridge = try WASIBridgeToHost(args: args, environment: environment,
                                                      preopens: preopens,
                                                      stdin: stdinFD, stdout: stdio, stderr: stdio)
                    defer { try? bridge.close() }
                    let module = try parseWasm(bytes: wasm)
                    // 사용자 프로그램용: 인터프리터 스택 128MB — 깊은 재귀(수십만 wasm 콜 프레임) 대비.
                    // (가상 메모리라 실제 사용분만 커밋됨)
                    let config = EngineConfiguration(threadingModel: .token, stackSize: 128 << 20)
                    let engine = Engine(configuration: config)
                    let store = Store(engine: engine)
                    var imports = Imports()
                    bridge.link(to: &imports, store: store)
                    WasmEngine.installPreview0Shim(bridge: bridge, imports: &imports, store: store)
                    let instance = try module.instantiate(store: store, imports: imports)
                    exitCode = try bridge.start(instance)
                } catch is ExecutionCancellation.Cancelled {
                    exitCode = 130   // SIGINT 관례: 사용자에 의한 중단
                } catch {
                    runError = "\(error)"
                }
                try? outWrite.close()   // 리더가 EOF를 받아 스트리밍 종료
                try? inRead.close()
                try? inWriteRef.close()
                onExit(exitCode, runError)
            }
            thread.stackSize = 256 << 20
            thread.name = "icoding.wasi.run"
            thread.start()
        }

        /// 실행 중인 프로그램의 표준입력으로 텍스트를 보낸다.
        func send(_ text: String) {
            guard let data = text.data(using: .utf8) else { return }
            writeQueue.async { [inWrite] in try? inWrite.write(contentsOf: data) }
        }

        /// 입력을 닫아 EOF를 전달한다. (`while (cin >> x)` 류 종료용)
        func closeInput() {
            writeQueue.async { [inWrite] in try? inWrite.close() }
        }

        /// 실행 중단 요청. 인터프리터 루프가 곧 확인하고 멈춘다(무한 루프 포함).
        /// 입력 대기로 블록된 경우를 위해 stdin도 닫아 깨운다.
        func cancel() {
            ExecutionCancellation.isRequested = true
            closeInput()
        }
    }

    // MARK: - preview0 (wasi_unstable) 시밍

    /// fd_seek whence 재매핑: snapshot0 {CUR=0,END=1,SET=2} -> preview1 {SET=0,CUR=1,END=2}
    private static func remapWhence(_ w: UInt32) -> UInt32 {
        switch w { case 0: return 1; case 1: return 2; case 2: return 0; default: return w }
    }

    /// preview1이 쓴 64바이트 filestat를 56바이트 snapshot0 레이아웃으로 재배치한다.
    /// (snapshot0의 nlink는 u32라 size/atim/mtim/ctim 오프셋이 4바이트씩 앞으로 당겨짐.)
    /// 구조체 뒤 8바이트는 저장했다가 복원한다.
    private static func repackFilestat<M: GuestMemory>(base: UInt32, memory: M) {
        func rp(_ off: UInt32) -> UnsafeGuestRawPointer { UnsafeGuestRawPointer(offset: base &+ off) }
        let saved = UInt64.readFromGuest(rp(56), in: memory)
        let dev = UInt64.readFromGuest(rp(0), in: memory)
        let ino = UInt64.readFromGuest(rp(8), in: memory)
        let ftype = UInt8.readFromGuest(rp(16), in: memory)
        let nlink = UInt64.readFromGuest(rp(24), in: memory)
        let size = UInt64.readFromGuest(rp(32), in: memory)
        let atim = UInt64.readFromGuest(rp(40), in: memory)
        let mtim = UInt64.readFromGuest(rp(48), in: memory)
        let ctim = UInt64.readFromGuest(rp(56), in: memory)
        UInt64.writeToGuest(at: rp(0), in: memory, value: dev)
        UInt64.writeToGuest(at: rp(8), in: memory, value: ino)
        UInt8.writeToGuest(at: rp(16), in: memory, value: ftype)
        UInt32.writeToGuest(at: rp(20), in: memory, value: UInt32(truncatingIfNeeded: nlink))
        UInt64.writeToGuest(at: rp(24), in: memory, value: size)
        UInt64.writeToGuest(at: rp(32), in: memory, value: atim)
        UInt64.writeToGuest(at: rp(40), in: memory, value: mtim)
        UInt64.writeToGuest(at: rp(48), in: memory, value: ctim)
        UInt64.writeToGuest(at: rp(56), in: memory, value: saved)
    }

    private static func memoryOf(_ caller: borrowing Caller) throws -> Memory {
        guard case .memory(let m)? = caller.instance?.export("memory") else {
            throw WASIError(description: "missing memory export")
        }
        return m
    }

    /// preview1 호스트 함수를 재사용해 `wasi_unstable` 모듈을 imports에 등록한다.
    private static func installPreview0Shim(bridge: WASIBridgeToHost, imports: inout Imports, store: Store) {
        let p1 = bridge.wasiHostModules["wasi_snapshot_preview1"]!.functions
        for (name, fn) in p1 {
            let body: Function.Implementation = { caller, values in
                let memory = try memoryOf(caller)
                switch name {
                case "fd_seek":
                    var vs = values
                    if case .i32(let w) = vs[2] { vs[2] = .i32(remapWhence(w)) }
                    return try fn.implementation(memory, vs)
                case "fd_filestat_get", "path_filestat_get":
                    guard case .i32(let base)? = values.last else {
                        return try fn.implementation(memory, values)
                    }
                    let result = try fn.implementation(memory, values)
                    if case .i32(let errno)? = result.first, errno == 0 {
                        repackFilestat(base: base, memory: memory)
                    }
                    return result
                default:
                    return try fn.implementation(memory, values)
                }
            }
            imports.define(module: "wasi_unstable", name: name,
                           Function(store: store, type: fn.type, body: body))
        }
    }

    private static func describe(_ values: [Value]) -> String {
        values.map { value in
            switch value {
            case .i32(let v): return String(Int32(bitPattern: v))
            case .i64(let v): return String(Int64(bitPattern: v))
            case .f32(let v): return String(Float(bitPattern: v))
            case .f64(let v): return String(Double(bitPattern: v))
            default: return "\(value)"
            }
        }.joined(separator: ", ")
    }

    enum EngineError: Error, CustomStringConvertible {
        case functionNotFound(String)
        var description: String {
            switch self {
            case .functionNotFound(let name): return "내보낸 함수 '\(name)' 를 찾을 수 없음"
            }
        }
    }
}
