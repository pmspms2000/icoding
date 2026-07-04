import Foundation

/// 소스 파일 하나 (Documents/sources/ 안의 실제 .cpp 파일).
struct SourceFile: Identifiable, Hashable {
    var name: String          // 예: "boj_1000.cpp"
    var modifiedAt: Date
    var id: String { name }
}

/// 파일 목록/생성/저장/이름변경/삭제를 담당한다.
/// 파일은 앱 Documents/sources/ 에 진짜 .cpp 텍스트 파일로 저장된다
/// (파일 앱 공유를 켜면 그대로 보인다).
@MainActor
final class FileStore: ObservableObject {
    @Published private(set) var files: [SourceFile] = []
    private let dir: URL

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("sources", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        reload()
        if files.isEmpty {
            create(name: "예제.cpp", code: FileStore.sampleCode)
        }
    }

    func reload() {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        files = items
            .filter { $0.pathExtension.lowercased() == "cpp" }
            .map { url in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate ?? .distantPast
                return SourceFile(name: url.lastPathComponent, modifiedAt: date)
            }
            .sorted { $0.modifiedAt > $1.modifiedAt }   // 최근 수정 순
    }

    private func url(for name: String) -> URL { dir.appendingPathComponent(name) }

    func read(_ file: SourceFile) -> String {
        (try? String(contentsOf: url(for: file.name), encoding: .utf8)) ?? ""
    }

    /// 코드 저장. (에디터의 자동 저장이 호출)
    func write(name: String, code: String) {
        try? code.write(to: url(for: name), atomically: true, encoding: .utf8)
        reload()
    }

    @discardableResult
    func create(name: String? = nil, code: String = FileStore.newFileTemplate) -> SourceFile {
        let fileName = normalize(name ?? uniqueName())
        try? code.write(to: url(for: fileName), atomically: true, encoding: .utf8)
        reload()
        return files.first { $0.name == fileName } ?? SourceFile(name: fileName, modifiedAt: Date())
    }

    func delete(_ file: SourceFile) {
        try? FileManager.default.removeItem(at: url(for: file.name))
        try? FileManager.default.removeItem(at: inputURL(for: file.name))
        reload()
    }

    func rename(_ file: SourceFile, to newName: String) {
        let n = normalize(newName)
        guard n != file.name, !FileManager.default.fileExists(atPath: url(for: n).path) else { return }
        try? FileManager.default.moveItem(at: url(for: file.name), to: url(for: n))
        try? FileManager.default.moveItem(at: inputURL(for: file.name), to: inputURL(for: n))
        reload()
    }

    // MARK: 파일별 입력(stdin) 저장
    // 소스 옆의 숨김 폴더(.inputs)에 사이드카로 보관한다. (파일 앱에는 안 보임)

    private var inputsDir: URL { dir.appendingPathComponent(".inputs", isDirectory: true) }
    private func inputURL(for name: String) -> URL { inputsDir.appendingPathComponent(name + ".input") }

    func readInput(_ file: SourceFile) -> String {
        (try? String(contentsOf: inputURL(for: file.name), encoding: .utf8)) ?? ""
    }

    func writeInput(name: String, _ input: String) {
        if input.isEmpty {
            try? FileManager.default.removeItem(at: inputURL(for: name))
        } else {
            try? FileManager.default.createDirectory(at: inputsDir, withIntermediateDirectories: true)
            try? input.write(to: inputURL(for: name), atomically: true, encoding: .utf8)
        }
    }

    /// "새 파일.cpp", "새 파일 2.cpp", … 처럼 겹치지 않는 이름을 만든다.
    func uniqueName(base: String = "새 파일") -> String {
        var candidate = "\(base).cpp"
        var i = 2
        while files.contains(where: { $0.name == candidate }) {
            candidate = "\(base) \(i).cpp"
            i += 1
        }
        return candidate
    }

    private func normalize(_ name: String) -> String {
        var n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        if n.isEmpty { n = uniqueName() }
        if !n.lowercased().hasSuffix(".cpp") { n += ".cpp" }
        return n
    }
}

extension FileStore {
    /// 새 파일 기본 틀 (문제풀이용 스켈레톤)
    static let newFileTemplate = """
    #include <bits/stdc++.h>
    using namespace std;

    int main() {

        return 0;
    }
    """

    /// 첫 실행 때 만들어 주는 예제 (대화형 입출력 데모)
    static let sampleCode = """
    #include <bits/stdc++.h>
    using namespace std;

    int main() {
        cout << "이름을 입력하세요: " << endl;
        string name;
        getline(cin, name);
        cout << "안녕하세요, " << name << "님!" << endl;

        cout << "숫자 n을 입력하세요: " << endl;
        int n;
        cin >> n;
        long long sum = 0;
        for (int i = 1; i <= n; i++) sum += i;
        cout << "1.." << n << " 합 = " << sum << endl;
        return 0;
    }
    """
}
