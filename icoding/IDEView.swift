import SwiftUI

/// 에디터 화면: 코드 + (선택) 미리 넣는 입력 + 실시간 콘솔.
///
/// 파일 목록에서 파일을 탭하면 열린다. 코드는 타이핑을 멈추면 자동 저장되고,
/// 화면을 나가거나 Run을 누를 때도 저장된다.
///
/// Run: 에디터의 C++가 기기 내에서 컴파일·링크되고, 프로그램은 대화형 세션으로
/// 실행된다. 출력은 도착하는 대로 콘솔에 흐르고, 프로그램이 cin에서 멈추면
/// 콘솔 아래 입력줄에 타이핑해 보낼 수 있다. Stop은 무한 루프도 끊는다.
struct IDEView: View {
    let store: FileStore
    let file: SourceFile

    @State private var code: String
    @State private var stdinText: String
    @State private var output = "출력이 여기에 표시됩니다.\n[Run]을 눌러 코드를 컴파일·실행하세요."
    @State private var isRunning = false
    @State private var interactiveLine = ""
    @State private var session: WasmEngine.WasiSession?
    @State private var saveTask: Task<Void, Never>?
    @AppStorage("editorFontSize") private var editorFontSize: Double = 15
    @State private var goToLine: Int?

    init(store: FileStore, file: SourceFile) {
        self.store = store
        self.file = file
        _code = State(initialValue: store.read(file))
        _stdinText = State(initialValue: store.readInput(file))   // 파일별 입력 복원
    }

    var body: some View {
        VStack(spacing: 0) {
            editor
            Divider()
            inputPane
            Divider()
            console
        }
        .navigationTitle(file.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    saveNow()
                } label: {
                    Label("저장", systemImage: "square.and.arrow.down")
                }
                .keyboardShortcut("s", modifiers: .command)      // ⌘S 저장

                Button(role: .destructive) {
                    stop()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .disabled(session == nil)
                .keyboardShortcut(".", modifiers: .command)      // ⌘. 중단 (맥 관례)

                Button {
                    run()
                } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .disabled(isRunning)
                .keyboardShortcut(.return, modifiers: .command)  // ⌘↩ 실행
            }
        }
        .onChange(of: code) {
            scheduleAutoSave()
        }
        .onChange(of: stdinText) {
            scheduleAutoSave()
        }
        .onDisappear {
            saveNow()
            session?.cancel()   // 화면을 떠나면 실행도 중단
        }
    }

    // MARK: - 저장

    /// 타이핑이 0.8초 멈추면 저장 (매 키 입력마다 디스크에 쓰지 않도록)
    private func scheduleAutoSave() {
        saveTask?.cancel()
        let name = file.name
        let codeSnapshot = code
        let inputSnapshot = stdinText
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            store.write(name: name, code: codeSnapshot)
            store.writeInput(name: name, inputSnapshot)
        }
    }

    private func saveNow() {
        saveTask?.cancel()
        store.write(name: file.name, code: code)
        store.writeInput(name: file.name, stdinText)
    }

    // MARK: - 화면 구성

    private var editor: some View {
        CodeTextView(text: $code,
                     adjustableFontSize: $editorFontSize,   // 핀치로 크기 조절
                     showLineNumbers: true,
                     goToLine: $goToLine)                    // 콘솔 에러 탭 → 줄 이동
            .frame(maxHeight: .infinity)
    }

    /// 실행 전에 미리 넣어둘 표준입력(채점 사이트의 "입력" 칸).
    /// 실행 중 추가 입력은 콘솔 아래 입력줄로도 보낼 수 있다.
    private var inputPane: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("입력 (stdin) — 실행 전에 미리 넣기 (선택)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.top, 6)
            CodeTextView(text: $stdinText, fontSize: 13, highlighting: false)
                .frame(height: 72)
                .padding(.horizontal, 6)
        }
        .background(Color(.secondarySystemBackground))
    }

    private func consoleLineColor(_ line: Substring) -> Color {
        if line.contains("error:") || line.contains("❌") || line.contains("[엔진 오류]") { return .red }
        if line.contains("warning:") { return .yellow }
        return .green
    }

    /// "main.cpp:5:10: error:" / "에러 위치: 5행" 류에서 줄 번호 추출 (탭하면 이동)
    private func errorLine(in line: Substring) -> Int? {
        guard line.contains("error") || line.contains("에러 위치") else { return nil }
        if let m = line.range(of: #"main\.(?:cpp|c):(\d+):"#, options: .regularExpression) {
            return Int(line[m].split(separator: ":")[1])
        }
        if let m = line.range(of: #"(\d+)행"#, options: .regularExpression) {
            return Int(line[m].dropLast(1))
        }
        return nil
    }

    private var console: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(output.split(separator: "\n", omittingEmptySubsequences: false).enumerated()),
                                id: \.offset) { _, line in
                            let jump = errorLine(in: line)
                            Text(line.isEmpty ? " " : line)
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(consoleLineColor(line))
                                .underline(jump != nil)   // 탭 가능한 에러 줄 표시
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                                .textSelection(.enabled)
                                .onTapGesture { if let jump { goToLine = jump } }
                        }
                        Color.clear.frame(height: 1).id("console-end")
                    }
                    .padding(10)
                }
                .onChange(of: output) {
                    proxy.scrollTo("console-end", anchor: .bottom)
                }
            }
            .frame(height: 200)

            // 실행 중 대화형 입력줄
            HStack(spacing: 8) {
                TextField("입력 후 Enter (실행 중일 때)", text: $interactiveLine)
                    .font(.system(.callout, design: .monospaced))
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .foregroundStyle(.white)
                    .onSubmit(sendLine)
                    .disabled(!isRunning)
                Button("보내기", action: sendLine)
                    .disabled(!isRunning || interactiveLine.isEmpty)
                Button("EOF") {
                    session?.closeInput()
                    appendOutput("[입력 종료(EOF)]\n")
                }
                .disabled(!isRunning)
                .help("입력 끝을 알림 — while (cin >> x) 같은 루프 종료용")
                Button {
                    output = ""
                } label: {
                    Image(systemName: "trash")
                }
                .help("콘솔 지우기")
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.08))
        }
        .background(Color.black.opacity(0.9))
    }

    // MARK: - 실행

    private func stop() {
        guard let session else { return }
        appendOutput("\n[중단 요청…]\n")
        session.cancel()
    }

    private func sendLine() {
        guard isRunning, let session else { return }
        let line = interactiveLine
        interactiveLine = ""
        session.send(line + "\n")
        appendOutput(line + "\n")   // 터미널처럼 보낸 입력을 콘솔에 에코
    }

    private func appendOutput(_ text: String) {
        output += text
    }

    private func run() {
        saveNow()
        isRunning = true
        output = "빌드 시작…\n"
        let source = code
        let initialInput = stdinText
        DispatchQueue.global(qos: .userInitiated).async {
            // 1) 컴파일 + 링크
            let built = CppToolchain.compileAndLink(source: source, language: .cpp) { status in
                DispatchQueue.main.async { output = "빌드 중… \(status)\n" }
            }
            DispatchQueue.main.async {
                output = built.log
                guard let program = built.program else {
                    isRunning = false
                    return
                }
                output += "\n──── 실행 (입력이 필요하면 아래 입력줄 사용) ────\n"
                // 2) 대화형 실행 세션
                session = WasmEngine.WasiSession(
                    wasm: program,
                    args: ["main"],
                    initialInput: initialInput.data(using: .utf8) ?? Data(),
                    onOutput: { text in
                        DispatchQueue.main.async { appendOutput(text) }
                    },
                    onExit: { exitCode, error in
                        DispatchQueue.main.async {
                            if let error { appendOutput("\n[엔진 오류] \(error)") }
                            if exitCode == 130 {
                                appendOutput("\n[프로그램 중단됨]\n")
                            } else {
                                appendOutput("\n[프로그램 종료 — 코드 \(exitCode)]\n")
                            }
                            session = nil
                            isRunning = false
                        }
                    }
                )
            }
        }
    }
}

#Preview {
    NavigationStack {
        IDEView(store: FileStore(), file: SourceFile(name: "미리보기.cpp", modifiedAt: Date()))
    }
}
