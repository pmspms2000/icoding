import Foundation
import WasmKitWASI

/// 기기 내 C/C++ → wasm 컴파일·링크·실행 파이프라인 (M3).
///
/// 앱 번들에 clang.wasm / wasm-ld.wasm / sysroot 를 담고, WasmEngine(WasmKit + preview0 시밍)
/// 위에서 세 단계를 실행한다:
///   1) clang  : 소스 → 오브젝트(.o)
///   2) wasm-ld: 오브젝트 → 실행 wasm(.wasm)
///   3) 실행    : 결과 wasm을 돌려 stdout 캡처
enum CppToolchain {

    enum Language { case c, cpp }

    /// 컴파일+링크 산출물. `program`이 nil이 아니면 실행 준비 완료.
    struct BuildOutput {
        var log: String
        var program: [UInt8]?
        var succeeded: Bool { program != nil }
    }

    /// 소스를 컴파일·링크해 실행 가능한 wasm 바이너리를 만든다(실행은 하지 않음).
    /// 진행 상황은 `progress` 콜백으로 전달된다.
    static func compileAndLink(source: String, language: Language = .cpp,
                               progress: @Sendable @escaping (String) -> Void = { _ in }) -> BuildOutput {
        guard let toolchain = Bundle.main.url(forResource: "Toolchain", withExtension: nil) else {
            return BuildOutput(log: "❌ 번들에서 Toolchain 폴더를 찾을 수 없음", program: nil)
        }
        let clangURL = toolchain.appendingPathComponent("clang.wasm")
        let ldURL = toolchain.appendingPathComponent("wasm-ld.wasm")
        let sysrootURL = toolchain.appendingPathComponent("sysroot")

        // 쓰기 가능한 작업 디렉토리 (/work 로 preopen)
        let workURL = FileManager.default.temporaryDirectory.appendingPathComponent("icoding-build", isDirectory: true)
        try? FileManager.default.removeItem(at: workURL)
        do {
            try FileManager.default.createDirectory(at: workURL, withIntermediateDirectories: true)
        } catch {
            return BuildOutput(log: "❌ 작업 폴더 생성 실패: \(error)", program: nil)
        }

        let srcName = language == .cpp ? "main.cpp" : "main.c"
        let srcURL = workURL.appendingPathComponent(srcName)
        do {
            try source.data(using: .utf8)?.write(to: srcURL)
        } catch {
            return BuildOutput(log: "❌ 소스 저장 실패: \(error)", program: nil)
        }

        let preopens: [WASIBridgeToHost.Preopen] = [
            .init(guestPath: "/sys", hostPath: sysrootURL.path),
            .init(guestPath: "/work", hostPath: workURL.path),
        ]
        let env = ["TMPDIR": "/work"]

        func loadBytes(_ url: URL) -> [UInt8]? {
            (try? Data(contentsOf: url)).map { [UInt8]($0) }
        }
        guard let clangBytes = loadBytes(clangURL), let ldBytes = loadBytes(ldURL) else {
            return BuildOutput(log: "❌ 툴체인 wasm 로드 실패", program: nil)
        }

        var log = ""
        func append(_ s: String) { log += s }

        // ---- 1) 컴파일 ----
        progress("컴파일 중… (clang)")
        append("$ clang -cc1 … \(srcName)\n")
        let compileArgs = compileArguments(language: language, srcGuestPath: "/work/\(srcName)", objGuestPath: "/work/main.o")
        let t0 = Date()
        let compile = WasmEngine.runWasi(wasm: clangBytes, args: compileArgs, preopens: preopens, environment: env)
        append(compile.output.replacingOccurrences(of: "/work/", with: ""))   // 경로 소음 제거
        if let e = compile.error { append("\n[엔진 오류] \(e)\n") }
        let objURL = workURL.appendingPathComponent("main.o")
        guard compile.exitCode == 0, FileManager.default.fileExists(atPath: objURL.path) else {
            let lines = errorLineNumbers(in: compile.output)
            let loc = lines.isEmpty ? "" : " — 에러 위치: " + lines.map { "\($0)행" }.joined(separator: ", ")
            append("\n❌ 컴파일 실패\(loc)\n")
            return BuildOutput(log: log, program: nil)
        }
        append("✔︎ 컴파일 완료 (\(elapsed(t0)))\n\n")

        // ---- 2) 링크 ----
        progress("링크 중… (wasm-ld)")
        append("$ wasm-ld … main.o -o main.wasm\n")
        let linkArgs = linkArguments(language: language, objGuestPath: "/work/main.o", outGuestPath: "/work/main.wasm")
        let t1 = Date()
        let link = WasmEngine.runWasi(wasm: ldBytes, args: linkArgs, preopens: preopens, environment: env)
        // 링커 경고는 무해한 것이 많아 요약만 남긴다.
        append(filterLinkerNoise(link.output))
        if let e = link.error { append("\n[엔진 오류] \(e)\n") }
        let outURL = workURL.appendingPathComponent("main.wasm")
        guard link.exitCode == 0, let programBytes = loadBytes(outURL) else {
            append("\n❌ 링크 실패 (exit \(link.exitCode))\n")
            return BuildOutput(log: log, program: nil)
        }
        append("✔︎ 링크 완료 (\(elapsed(t1)))\n")

        return BuildOutput(log: log, program: programBytes)
    }

    // MARK: - 인자 구성

    private static func compileArguments(language: Language, srcGuestPath: String, objGuestPath: String) -> [String] {
        // -w: 채점 사이트처럼 경고는 숨긴다(에러만 표시).
        var a = ["clang", "-cc1", "-triple", "wasm32-unknown-wasi", "-emit-obj", "-w", "-isysroot", "/sys"]
        switch language {
        case .c:
            a += ["-internal-isystem", "/sys/include"]
        case .cpp:
            a += ["-fno-rtti",
                  "-resource-dir", "/sys/lib/clang/8.0.1",
                  "-internal-isystem", "/sys/include/c++/v1",
                  "-internal-isystem", "/sys/lib/clang/8.0.1/include",
                  "-internal-isystem", "/sys/include",
                  "-std=c++17", "-x", "c++"]
        }
        a += ["-o", objGuestPath, srcGuestPath]
        return a
    }

    private static func linkArguments(language: Language, objGuestPath: String, outGuestPath: String) -> [String] {
        // -z stack-size: wasm 섀도 스택 64MB — DFS 등 깊은 재귀(수십만 단계) 대비.
        // (기본값은 수십 KB라 재귀 몇천 단계에서 "out of bounds memory access"로 죽는다)
        var a = ["wasm-ld", "-z", "stack-size=67108864",
                 "-L/sys/lib/wasm32-wasi", "/sys/lib/wasm32-wasi/crt1.o", objGuestPath]
        if language == .cpp { a += ["-lc++", "-lc++abi"] }
        // compiler-rt 내장함수(f128 비교 등). libc++의 sort 계열이 __lttf2 등을 요구한다.
        a += ["-lc", "-lclang_rt.builtins-wasm32", "-o", outGuestPath]
        return a
    }

    // MARK: - 보조

    /// clang 진단에서 에러가 난 소스 줄 번호들을 뽑는다. ("main.cpp:5:10: error: …")
    private static func errorLineNumbers(in log: String) -> [Int] {
        let regex = try! NSRegularExpression(pattern: #"main\.(?:cpp|c):(\d+):\d+:\s+(?:fatal\s+)?error:"#)
        let ns = log as NSString
        var lines = Set<Int>()
        regex.enumerateMatches(in: log, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            if let match, let n = Int(ns.substring(with: match.range(at: 1))) { lines.insert(n) }
        }
        return lines.sorted()
    }

    private static func elapsed(_ from: Date) -> String {
        String(format: "%.1fs", Date().timeIntervalSince(from))
    }

    /// 이 구버전 libc++의 seekoff/seekpos 시그니처 불일치 경고 등 무해한 소음을 걸러낸다.
    private static func filterLinkerNoise(_ s: String) -> String {
        let dropped = s.split(separator: "\n", omittingEmptySubsequences: false).filter { line in
            !(line.contains("signature mismatch")
              || line.hasPrefix(">>>")
              || line.contains("defined as"))
        }
        let out = dropped.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? "" : out + "\n"
    }
}
