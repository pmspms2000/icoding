/// icoding 패치: 인터프리터 실행의 협조적 취소.
///
/// WasmKit에는 실행 중단 API가 없어, token-threaded 루프가 주기적으로
/// 이 플래그를 확인하고 `Cancelled`를 던지도록 패치했다. (무한 루프 정지용)
public enum ExecutionCancellation {
    /// true로 설정하면 실행 중인 인터프리터 루프가 곧 `Cancelled`를 던진다.
    /// 새 실행을 시작하기 전에 반드시 false로 리셋할 것.
    nonisolated(unsafe) public static var isRequested = false

    /// 취소로 인해 실행이 중단됐음을 나타내는 오류.
    public struct Cancelled: Error, CustomStringConvertible {
        public init() {}
        public var description: String { "execution cancelled" }
    }
}
