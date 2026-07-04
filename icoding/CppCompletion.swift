import Foundation

/// 가벼운 C++ 자동완성 엔진 (정규식 기반, 즉시 응답).
///
/// clang 기반 시맨틱 완성은 요청마다 수 초가 걸려 타이핑을 못 따라가므로,
/// 사전 + 버퍼 분석으로 동작한다:
/// - `v.` / `p->`  : 선언을 훑어 변수의 타입을 알아내고 그 멤버를 제안
///   (STL 컨테이너는 내장 사전, 사용자 struct/class 는 본문을 파싱)
/// - `std::`       : 자주 쓰는 std 심볼 제안
/// - 일반 단어      : 버퍼에 등장한 식별자 + 키워드/타입 프리픽스 완성
enum CppCompletion {

    struct Suggestion: Hashable {
        let text: String        // 삽입 텍스트
        let isFunction: Bool    // true면 () 를 붙이고 커서를 괄호 안으로
    }

    // MARK: - 사전

    private static func fn(_ names: String...) -> [Suggestion] {
        names.map { Suggestion(text: $0, isFunction: true) }
    }
    private static func va(_ names: String...) -> [Suggestion] {
        names.map { Suggestion(text: $0, isFunction: false) }
    }

    /// STL 컨테이너 멤버 사전
    private static let memberTable: [String: [Suggestion]] = [
        "vector": fn("push_back", "pop_back", "size", "empty", "begin", "end", "front", "back",
                     "clear", "resize", "insert", "erase", "at", "rbegin", "rend", "emplace_back", "assign"),
        "string": fn("size", "length", "empty", "substr", "find", "push_back", "pop_back", "begin", "end",
                     "c_str", "append", "insert", "erase", "front", "back", "clear", "at", "rfind", "compare", "replace"),
        "map": fn("insert", "erase", "find", "count", "size", "empty", "begin", "end", "clear",
                  "at", "lower_bound", "upper_bound", "emplace"),
        "unordered_map": fn("insert", "erase", "find", "count", "size", "empty", "begin", "end", "clear", "at", "emplace"),
        "set": fn("insert", "erase", "find", "count", "size", "empty", "begin", "end", "clear",
                  "lower_bound", "upper_bound"),
        "unordered_set": fn("insert", "erase", "find", "count", "size", "empty", "begin", "end", "clear"),
        "multiset": fn("insert", "erase", "find", "count", "size", "empty", "begin", "end", "clear",
                       "lower_bound", "upper_bound"),
        "queue": fn("push", "pop", "front", "back", "size", "empty"),
        "priority_queue": fn("push", "pop", "top", "size", "empty"),
        "stack": fn("push", "pop", "top", "size", "empty"),
        "deque": fn("push_back", "push_front", "pop_back", "pop_front", "front", "back",
                    "size", "empty", "begin", "end", "clear", "at"),
        "pair": va("first", "second"),
        "bitset": fn("set", "reset", "flip", "count", "test", "any", "none", "size"),
        "array": fn("size", "begin", "end", "front", "back", "fill", "at"),
    ]

    /// std:: 뒤에 제안할 심볼
    private static let stdSymbols: [Suggestion] =
        fn("sort", "max", "min", "swap", "abs", "reverse", "unique", "lower_bound", "upper_bound",
           "accumulate", "gcd", "lcm", "to_string", "stoi", "stoll", "getline", "make_pair", "max_element",
           "min_element", "fill", "count", "find", "next_permutation", "iota", "pow", "sqrt")
        + va("cout", "cin", "endl", "vector", "string", "map", "set", "pair", "queue", "stack")

    /// 단어 완성용 키워드/타입 (2글자 이상 입력 시)
    private static let wordDictionary: [String] = [
        "include", "int", "long", "short", "char", "bool", "void", "float", "double", "auto", "unsigned",
        "signed", "size_t", "string", "vector", "map", "set", "pair", "queue", "stack", "deque",
        "priority_queue", "unordered_map", "unordered_set", "multiset", "tuple", "array", "bitset",
        "if", "else", "for", "while", "do", "return", "break", "continue", "switch", "case", "default",
        "struct", "class", "public", "private", "protected", "template", "typename", "const", "constexpr",
        "static", "using", "namespace", "sizeof", "operator", "true", "false", "nullptr", "this",
        "typedef", "enum", "printf", "scanf", "main", "first", "second", "begin", "end", "push_back",
        "size", "empty", "sort", "cout", "cin", "endl",
    ]

    // MARK: - 진입점

    /// 커서 위치 기준 제안 목록과, 삽입 시 교체할 범위(UTF-16)를 돌려준다.
    static func suggestions(fullText: String, cursor: Int) -> (items: [Suggestion], replaceRange: NSRange)? {
        let ns = fullText as NSString
        guard cursor >= 0, cursor <= ns.length else { return nil }
        let windowStart = max(0, cursor - 200)
        let prefix = ns.substring(with: NSRange(location: windowStart, length: cursor - windowStart))

        // 1) 멤버 접근: obj. / obj->
        if let m = lastMatch(#"([A-Za-z_]\w*)\s*(?:\.|->)\s*([A-Za-z_]\w*)?$"#, in: prefix),
           let varName = m.group(1, in: prefix) {
            let partial = m.group(2, in: prefix) ?? ""
            let partialLen = (partial as NSString).length
            let range = NSRange(location: cursor - partialLen, length: partialLen)
            if let members = memberList(of: varName, in: fullText) {
                let filtered = filterAndCap(members, prefix: partial)
                return filtered.isEmpty ? nil : (filtered, range)
            }
            return nil
        }

        // 2) std::
        if let m = lastMatch(#"std\s*::\s*([A-Za-z_]\w*)?$"#, in: prefix) {
            let partial = m.group(1, in: prefix) ?? ""
            let partialLen = (partial as NSString).length
            let range = NSRange(location: cursor - partialLen, length: partialLen)
            let filtered = filterAndCap(stdSymbols, prefix: partial)
            return filtered.isEmpty ? nil : (filtered, range)
        }

        // 3) 일반 단어 (2글자 이상 입력했을 때)
        if let m = lastMatch(#"([A-Za-z_]\w{1,})$"#, in: prefix) {
            let partial = m.group(1, in: prefix) ?? ""
            let partialLen = (partial as NSString).length
            let range = NSRange(location: cursor - partialLen, length: partialLen)
            var pool = identifiers(in: fullText)
            pool.append(contentsOf: wordDictionary)
            var seen = Set<String>()
            let words = pool.filter { $0.hasPrefix(partial) && $0 != partial && seen.insert($0).inserted }
            let items = words.prefix(12).map { Suggestion(text: $0, isFunction: false) }
            return items.isEmpty ? nil : (Array(items), range)
        }

        return nil
    }

    // MARK: - 타입/멤버 분석

    /// 변수 이름 → 멤버 제안 목록 (선언을 못 찾으면 nil)
    private static func memberList(of varName: String, in text: String) -> [Suggestion]? {
        // STL 컨테이너 선언: vector<int> v;  map<int,int> m;  string s;
        let containers = memberTable.keys.joined(separator: "|")
        if let m = lastMatch(#"\b(\#(containers))\s*(?:<[^;(){}]*>)?\s+\#(varName)\b"#, in: text),
           let type = m.group(1, in: text) {
            return memberTable[type]
        }
        // 사용자 struct/class: struct Foo { ... };  Foo f;
        for (name, members) in userStructs(in: text) {
            if lastMatch(#"\b\#(name)\s+\#(varName)\b"#, in: text) != nil {
                return members
            }
        }
        return nil
    }

    /// struct/class 정의에서 멤버 이름을 추출 (경량 파서; 문제풀이 규모의 단순 구조체 대상)
    private static func userStructs(in text: String) -> [(name: String, members: [Suggestion])] {
        var result: [(String, [Suggestion])] = []
        let regex = try! NSRegularExpression(pattern: #"(?:struct|class)\s+([A-Za-z_]\w*)\s*\{(.*?)\};"#,
                                             options: [.dotMatchesLineSeparators])
        let ns = text as NSString
        regex.enumerateMatches(in: text, range: NSRange(location: 0, length: ns.length)) { match, _, _ in
            guard let match else { return }
            let name = ns.substring(with: match.range(at: 1))
            let body = ns.substring(with: match.range(at: 2))
            var members: [Suggestion] = []
            var seen = Set<String>()
            // 메서드: 이름( ... ) — 키워드 제외
            for m in matches(#"\b([A-Za-z_]\w*)\s*\("#, in: body) {
                if let n = m.group(1, in: body), !controlKeywords.contains(n), n != name, seen.insert(n).inserted {
                    members.append(Suggestion(text: n, isFunction: true))
                }
            }
            // 필드: 세미콜론 단위로 잘라 마지막 식별자들 (int x, y; 지원)
            for segment in body.split(separator: ";") {
                let s = String(segment)
                guard !s.contains("(") else { continue }   // 메서드/생성자 줄 제외
                for m in matches(#"\b([A-Za-z_]\w*)\s*(?:=[^,]*)?(?:,|$)"#, in: s.trimmingCharacters(in: .whitespacesAndNewlines)) {
                    if let n = m.group(1, in: s), !typeLikeWords.contains(n), seen.insert(n).inserted {
                        members.append(Suggestion(text: n, isFunction: false))
                    }
                }
            }
            result.append((name, members))
        }
        return result
    }

    private static let controlKeywords: Set<String> =
        ["if", "for", "while", "switch", "return", "sizeof", "operator"]
    private static let typeLikeWords: Set<String> =
        ["int", "long", "short", "char", "bool", "void", "float", "double", "auto", "unsigned", "signed",
         "const", "static", "size_t", "string", "vector", "public", "private", "struct", "class"]

    /// 버퍼에 등장한 식별자 (3글자 이상, 등장 순)
    private static func identifiers(in text: String) -> [String] {
        matches(#"\b[A-Za-z_]\w{2,}\b"#, in: text).compactMap { $0.group(0, in: text) }
    }

    // MARK: - 정규식 헬퍼

    private struct Match {
        let result: NSTextCheckingResult
        func group(_ i: Int, in s: String) -> String? {
            let r = result.range(at: i)
            guard r.location != NSNotFound else { return nil }
            return (s as NSString).substring(with: r)
        }
    }

    private static func lastMatch(_ pattern: String, in s: String) -> Match? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = s as NSString
        let all = regex.matches(in: s, range: NSRange(location: 0, length: ns.length))
        return all.last.map(Match.init)
    }

    private static func matches(_ pattern: String, in s: String) -> [Match] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).map(Match.init)
    }

    private static func filterAndCap(_ pool: [Suggestion], prefix: String) -> [Suggestion] {
        let filtered = prefix.isEmpty ? pool : pool.filter { $0.text.hasPrefix(prefix) && $0.text != prefix }
        return Array(filtered.prefix(12))
    }
}
