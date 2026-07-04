import SwiftUI

/// icoding — iPad에서 코드를 직접(온디바이스) 실행하는 모바일 IDE.
/// WebAssembly 인터프리터(WasmKit)를 내장해 JIT 없이 iPad 안에서 코드를 실행한다.
@main
struct icodingApp: App {
    var body: some Scene {
        WindowGroup {
            FileListView()
        }
    }
}
