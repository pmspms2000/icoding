import SwiftUI
import UIKit

/// 에디터 왼쪽의 줄 번호 표시대.
/// 텍스트 뷰의 레이아웃을 읽어 화면에 보이는 줄의 번호만 그린다 (스크롤/편집 시 다시 그림).
final class LineNumberGutter: UIView {
    private weak var textView: UITextView?

    init(textView: UITextView) {
        self.textView = textView
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let tv = textView else { return }
        let lm = tv.layoutManager
        let ns = (tv.text ?? "") as NSString

        // 줄 시작 위치 목록 (줄 번호 계산용)
        var lineStarts: [Int] = [0]
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length),
                               options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            let next = enclosing.location + enclosing.length
            if next <= ns.length { lineStarts.append(next) }
        }

        let font = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.tertiaryLabel]
        let inset = tv.textContainerInset
        let offsetY = tv.contentOffset.y

        func drawNumber(_ n: Int, atY y: CGFloat, lineHeight: CGFloat) {
            let str = "\(n)" as NSString
            let size = str.size(withAttributes: attrs)
            str.draw(at: CGPoint(x: bounds.width - 8 - size.width,
                                 y: y + (lineHeight - size.height) / 2),
                     withAttributes: attrs)
        }

        let visible = CGRect(x: 0, y: offsetY, width: tv.bounds.width, height: tv.bounds.height)
        let glyphRange = lm.glyphRange(forBoundingRect: visible, in: tv.textContainer)
        lm.enumerateLineFragments(forGlyphRange: glyphRange) { fragRect, _, _, gRange, _ in
            let charIdx = lm.characterIndexForGlyph(at: gRange.location)
            // 랩된(자동 줄바꿈) 줄에는 번호를 붙이지 않는다 — 실제 줄 시작만
            let isLineStart = charIdx == 0 || (charIdx > 0 && ns.character(at: charIdx - 1) == 0x0A)
            guard isLineStart else { return }
            // 이진 탐색으로 줄 번호 찾기
            var lo = 0, hi = lineStarts.count - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if lineStarts[mid] <= charIdx { lo = mid } else { hi = mid - 1 }
            }
            drawNumber(lo + 1, atY: fragRect.minY + inset.top - offsetY, lineHeight: fragRect.height)
        }

        // 마지막이 빈 줄(개행으로 끝남)인 경우의 번호
        if lm.extraLineFragmentTextContainer != nil {
            let r = lm.extraLineFragmentRect
            drawNumber(lineStarts.count, atY: r.minY + inset.top - offsetY, lineHeight: r.height)
        }
    }
}

/// 코드 편집용 텍스트 뷰 (UITextView 래퍼).
///
/// SwiftUI TextEditor 대신 쓰는 이유:
/// - 스마트 따옴표/대시가 코드 문자를 바꿔치기함( " → “ )  → 전부 끔
/// - 드래그 선택, ⌘C/⌘V/⌘X/⌘Z/⌘A, ⌘F 찾기 등 네이티브 편집 기능 그대로
/// - 커서 위치를 유지하면서 바인딩과 동기화
struct CodeTextView: UIViewRepresentable {
    @Binding var text: String
    var fontSize: Double = 15
    var highlighting = true   // 문법 강조 (stdin 칸 등에선 끔)
    var adjustableFontSize: Binding<Double>? = nil   // 핀치 줌으로 크기 조절 (@AppStorage 연결용)
    var showLineNumbers = false
    var goToLine: Binding<Int?>? = nil   // 값이 설정되면 해당 줄로 커서 이동 (에러 탭 점프)

    private var currentFontSize: Double { adjustableFontSize?.wrappedValue ?? fontSize }
    private static let gutterWidth: CGFloat = 42

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let tv = UITextView()
        context.coordinator.boundTextView = tv
        tv.delegate = context.coordinator
        context.coordinator.configureAttributes(size: currentFontSize)
        tv.font = .monospacedSystemFont(ofSize: currentFontSize, weight: .regular)
        tv.typingAttributes = context.coordinator.typingAttributes

        // 두 손가락 핀치로 글꼴 크기 조절 (시뮬레이터: ⌥ 누르고 드래그)
        if adjustableFontSize != nil {
            let pinch = UIPinchGestureRecognizer(target: context.coordinator,
                                                 action: #selector(Coordinator.handlePinch(_:)))
            tv.addGestureRecognizer(pinch)
        }
        tv.autocorrectionType = .no
        tv.autocapitalizationType = .none
        tv.smartQuotesType = .no          // " 가 “ 로 바뀌는 것 방지 (컴파일 에러 원인)
        tv.smartDashesType = .no          // -- 가 — 로 바뀌는 것 방지
        tv.smartInsertDeleteType = .no
        tv.spellCheckingType = .no
        tv.keyboardType = .asciiCapable
        tv.alwaysBounceVertical = true
        tv.isFindInteractionEnabled = true   // ⌘F 찾기/바꾸기
        tv.backgroundColor = .clear
        let leftInset: CGFloat = showLineNumbers ? Self.gutterWidth + 4 : 6
        tv.textContainerInset = UIEdgeInsets(top: 8, left: leftInset, bottom: 8, right: 6)
        tv.text = text
        context.coordinator.applyAttributes(tv)
        if highlighting {   // 코드 에디터에서만 자동완성 바 표시
            context.coordinator.setupCompletionBar(tv)
        }

        container.addSubview(tv)
        tv.frame = container.bounds
        tv.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        if showLineNumbers {
            let gutter = LineNumberGutter(textView: tv)
            gutter.frame = CGRect(x: 0, y: 0, width: Self.gutterWidth, height: container.bounds.height)
            gutter.autoresizingMask = [.flexibleHeight]
            container.addSubview(gutter)
            context.coordinator.gutter = gutter
        }
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.parent = self
        guard let tv = context.coordinator.boundTextView else { return }
        // 외부에서 텍스트가 바뀐 경우만 반영 (타이핑 중 커서 리셋 방지)
        if tv.text != text {
            tv.text = text
            context.coordinator.applyAttributes(tv)
            context.coordinator.gutter?.setNeedsDisplay()
        }
        // 글꼴 크기 변경 반영 (핀치 줌)
        if context.coordinator.appliedFontSize != currentFontSize {
            context.coordinator.configureAttributes(size: currentFontSize)
            context.coordinator.applyAttributes(tv)
            context.coordinator.gutter?.setNeedsDisplay()
        }
        // 줄 이동 요청 (콘솔의 에러 줄 탭)
        if let binding = goToLine, let line = binding.wrappedValue {
            context.coordinator.moveCursor(toLine: line, in: tv)
            DispatchQueue.main.async { binding.wrappedValue = nil }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CodeTextView
        var typingAttributes: [NSAttributedString.Key: Any] = [:]
        var appliedFontSize: Double = 0
        weak var gutter: LineNumberGutter?
        private var pinchBaseSize: Double = 15
        init(_ parent: CodeTextView) { self.parent = parent }

        /// 지정한 줄(1부터)의 시작으로 커서를 옮기고 화면에 보이게 스크롤한다.
        func moveCursor(toLine line: Int, in tv: UITextView) {
            let ns = tv.text as NSString
            var current = 1
            var location = 0
            while current < line, location < ns.length {
                let r = ns.range(of: "\n", range: NSRange(location: location, length: ns.length - location))
                guard r.location != NSNotFound else { break }
                location = r.location + 1
                current += 1
            }
            // 해당 줄 전체를 선택해 시각적으로 표시
            let lineRange = ns.lineRange(for: NSRange(location: min(location, max(0, ns.length)), length: 0))
            tv.selectedRange = lineRange
            tv.scrollRangeToVisible(lineRange)
            tv.becomeFirstResponder()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            gutter?.setNeedsDisplay()
        }

        /// 폰트/탭폭(4글자) 속성 구성. 탭 문자(\t)도 정확히 4글자 폭으로 렌더링된다.
        /// (직접 타이핑하는 Tab 키는 delegate에서 스페이스 4칸으로 변환)
        func configureAttributes(size: Double) {
            let font = UIFont.monospacedSystemFont(ofSize: size, weight: .regular)
            let paragraph = NSMutableParagraphStyle()
            let charWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
            paragraph.defaultTabInterval = charWidth * 4
            paragraph.tabStops = []
            typingAttributes = [
                .font: font,
                .foregroundColor: UIColor.label,
                .paragraphStyle: paragraph,
            ]
            appliedFontSize = size
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            guard let binding = parent.adjustableFontSize else { return }
            switch gesture.state {
            case .began:
                pinchBaseSize = binding.wrappedValue
            case .changed:
                let raw = min(28, max(10, pinchBaseSize * gesture.scale))
                binding.wrappedValue = (raw * 2).rounded() / 2   // 0.5pt 단위
            default:
                break
            }
        }

        /// 전체 텍스트에 폰트/탭폭 속성 적용 + 문법 강조 (프로그램적으로 text를 넣은 뒤 호출)
        func applyAttributes(_ textView: UITextView) {
            guard !typingAttributes.isEmpty else { return }
            highlight(textView)
            textView.typingAttributes = typingAttributes
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            highlight(textView)
            updateCompletions(textView)
            gutter?.setNeedsDisplay()
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            updateCompletions(textView)
        }

        // MARK: 자동완성 바 (키보드 위 제안 목록)

        private weak var completionStack: UIStackView?
        private weak var completionScroll: UIScrollView?
        private var currentSuggestions: [CppCompletion.Suggestion] = []
        private var currentReplaceRange = NSRange(location: 0, length: 0)
        weak var boundTextView: UITextView?

        func setupCompletionBar(_ textView: UITextView) {
            boundTextView = textView
            let bar = UIScrollView(frame: CGRect(x: 0, y: 0, width: 0, height: 40))
            bar.showsHorizontalScrollIndicator = false
            bar.backgroundColor = .secondarySystemBackground
            let stack = UIStackView()
            stack.axis = .horizontal
            stack.spacing = 6
            stack.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: bar.contentLayoutGuide.leadingAnchor, constant: 8),
                stack.trailingAnchor.constraint(equalTo: bar.contentLayoutGuide.trailingAnchor, constant: -8),
                stack.topAnchor.constraint(equalTo: bar.contentLayoutGuide.topAnchor),
                stack.bottomAnchor.constraint(equalTo: bar.contentLayoutGuide.bottomAnchor),
                stack.heightAnchor.constraint(equalTo: bar.frameLayoutGuide.heightAnchor),
            ])
            textView.inputAccessoryView = bar
            completionScroll = bar
            completionStack = stack
        }

        func updateCompletions(_ textView: UITextView) {
            guard let stack = completionStack else { return }
            stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
            currentSuggestions = []
            guard textView.markedTextRange == nil,          // IME 조합 중 제외
                  textView.selectedRange.length == 0 else { return }
            guard let result = CppCompletion.suggestions(fullText: textView.text ?? "",
                                                         cursor: textView.selectedRange.location) else { return }
            currentSuggestions = result.items
            currentReplaceRange = result.replaceRange
            for (i, s) in result.items.enumerated() {
                var config = UIButton.Configuration.gray()
                config.title = s.isFunction ? s.text + "()" : s.text
                config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
                config.cornerStyle = .medium
                let button = UIButton(configuration: config)
                button.titleLabel?.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
                button.tag = i
                button.addTarget(self, action: #selector(tapSuggestion(_:)), for: .touchUpInside)
                stack.addArrangedSubview(button)
            }
            completionScroll?.setContentOffset(.zero, animated: false)
        }

        @objc private func tapSuggestion(_ sender: UIButton) {
            guard let tv = boundTextView,
                  sender.tag < currentSuggestions.count else { return }
            let s = currentSuggestions[sender.tag]
            var insert = s.text
            var cursorOffset = (insert as NSString).length
            if s.isFunction {
                insert += "()"
                cursorOffset = (insert as NSString).length - 1   // 커서를 괄호 안으로
            }
            let range = currentReplaceRange
            replace(tv, range: range, with: insert)
            tv.selectedRange = NSRange(location: range.location + cursorOffset, length: 0)
            highlight(tv)
            updateCompletions(tv)
        }

        // MARK: 문법 강조 (C++)

        private struct Rule {
            let regex: NSRegularExpression
            let color: UIColor
        }

        /// 적용 순서 중요: 뒤 규칙이 앞 규칙을 덮는다 (문자열/주석이 최종 우선)
        private static let rules: [Rule] = {
            func rule(_ pattern: String, _ color: UIColor,
                      options: NSRegularExpression.Options = []) -> Rule {
                Rule(regex: try! NSRegularExpression(pattern: pattern, options: options), color: color)
            }
            return [
                // 숫자 (10/16진, 소수, 접미사)
                rule(#"\b(0[xX][0-9a-fA-F]+|\d+\.?\d*)[fFlLuU]*\b"#, .systemBlue),
                // 타입/컨테이너
                rule(#"\b(int|long|short|char|bool|void|float|double|auto|unsigned|signed|size_t|string|vector|map|set|pair|queue|stack|deque|priority_queue|unordered_map|unordered_set|multiset|multimap|tuple|array|bitset)\b"#, .systemTeal),
                // 키워드
                rule(#"\b(if|else|for|while|do|return|break|continue|switch|case|default|struct|class|public|private|protected|template|typename|new|delete|const|constexpr|static|using|namespace|sizeof|operator|true|false|nullptr|NULL|this|typedef|enum|union|goto|inline|virtual|override|final|friend|try|catch|throw|explicit|mutable|extern)\b"#, .systemPink),
                // 전처리기 (#include 등)
                rule(#"^\s*#\s*\w+.*$"#, .systemBrown, options: [.anchorsMatchLines]),
                // 문자열/문자 리터럴
                rule(#""(\\.|[^"\\\n])*""#, .systemRed),
                rule(#"'(\\.|[^'\\\n])*'"#, .systemRed),
                // 주석 (한 줄, 블록) — 최우선
                rule(#"//[^\n]*"#, .systemGreen),
                rule(#"/\*[\s\S]*?\*/"#, .systemGreen),
            ]
        }()

        /// 전체 텍스트를 다시 색칠한다. 속성만 바꾸므로 커서/undo에 영향 없음.
        /// (문제풀이 규모의 파일에선 전체 재계산도 수 ms 수준)
        func highlight(_ textView: UITextView) {
            guard !typingAttributes.isEmpty else { return }
            let text = textView.text ?? ""
            let full = NSRange(location: 0, length: (text as NSString).length)
            let storage = textView.textStorage
            storage.beginEditing()
            storage.addAttributes(typingAttributes, range: full)   // 기본색/폰트/탭폭으로 리셋
            defer { storage.endEditing() }
            guard parent.highlighting else { return }
            for rule in Self.rules {
                rule.regex.enumerateMatches(in: text, options: [], range: full) { match, _, _ in
                    if let r = match?.range {
                        storage.addAttribute(.foregroundColor, value: rule.color, range: r)
                    }
                }
            }
        }

        // MARK: 코드 에디터 편의 기능 (자동 괄호 완성 / 들여쓰기)

        private static let pairs: [String: String] = [
            "{": "}", "(": ")", "[": "]", "\"": "\"", "'": "'",
        ]
        private static let closers: Set<String> = ["}", ")", "]", "\"", "'"]

        func textView(_ textView: UITextView,
                      shouldChangeTextIn range: NSRange,
                      replacementText text: String) -> Bool {
            // 한글 등 IME 조합 중에는 개입하지 않는다
            if textView.markedTextRange != nil { return true }

            let ns = textView.text as NSString

            // 0) Tab 키 → 스페이스 4칸 (소프트 탭; 예제/자동 들여쓰기와 폭 일치)
            if text == "\t" {
                replace(textView, range: range, with: "    ")
                textView.selectedRange = NSRange(location: range.location + 4, length: 0)
                return false
            }

            // 1) 닫는 문자 건너뛰기: 커서 바로 뒤가 같은 닫는 문자면 이동만
            if range.length == 0, Self.closers.contains(text),
               range.location < ns.length,
               ns.substring(with: NSRange(location: range.location, length: 1)) == text {
                textView.selectedRange = NSRange(location: range.location + 1, length: 0)
                return false
            }

            // 2) 여는 문자 → 짝 자동 완성 (선택이 있으면 감싸기)
            if let close = Self.pairs[text] {
                // 어퍼스트로피 예외: don't 처럼 단어 뒤의 ' 는 그냥 입력
                if text == "'", range.location > 0 {
                    let prev = ns.substring(with: NSRange(location: range.location - 1, length: 1))
                    if prev.rangeOfCharacter(from: .alphanumerics) != nil { return true }
                }
                if range.length > 0 {
                    let selected = ns.substring(with: range)
                    replace(textView, range: range, with: text + selected + close)
                    textView.selectedRange = NSRange(location: range.location + 1, length: range.length)
                } else {
                    replace(textView, range: range, with: text + close)
                    textView.selectedRange = NSRange(location: range.location + 1, length: 0)
                }
                return false
            }

            // 3) 빈 짝에서 백스페이스 → 둘 다 삭제  ( {|} 에서 ⌫ )
            if text.isEmpty, range.length == 1, range.location + 1 < ns.length {
                let deleted = ns.substring(with: range)
                let next = ns.substring(with: NSRange(location: range.location + 1, length: 1))
                if Self.pairs[deleted] == next {
                    replace(textView, range: NSRange(location: range.location, length: 2), with: "")
                    textView.selectedRange = NSRange(location: range.location, length: 0)
                    return false
                }
            }

            // 4) Enter → 자동 들여쓰기 (+ { } 사이면 닫는 괄호 정렬)
            if text == "\n" {
                let lineRange = ns.lineRange(for: NSRange(location: range.location, length: 0))
                let line = ns.substring(with: lineRange)
                let indent = String(line.prefix { $0 == " " || $0 == "\t" })
                let before = range.location > 0
                    ? ns.substring(with: NSRange(location: range.location - 1, length: 1)) : ""
                let afterPos = range.location + range.length
                let after = afterPos < ns.length
                    ? ns.substring(with: NSRange(location: afterPos, length: 1)) : ""

                if before == "{", after == "}" {
                    // {|} 에서 Enter: 사이를 벌리고 커서는 들여쓴 줄에
                    let inner = "\n" + indent + "    "
                    replace(textView, range: range, with: inner + "\n" + indent)
                    textView.selectedRange = NSRange(location: range.location + (inner as NSString).length, length: 0)
                    return false
                }
                let extra = (before == "{") ? "    " : ""
                if !indent.isEmpty || !extra.isEmpty {
                    let inserted = "\n" + indent + extra
                    replace(textView, range: range, with: inserted)
                    textView.selectedRange = NSRange(location: range.location + (inserted as NSString).length, length: 0)
                    return false
                }
            }

            return true
        }

        /// UITextInput.replace 를 써서 undo(⌘Z)가 자연스럽게 동작하게 한다.
        private func replace(_ textView: UITextView, range: NSRange, with str: String) {
            guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length),
                  let textRange = textView.textRange(from: start, to: end) else { return }
            textView.replace(textRange, withText: str)
            parent.text = textView.text
        }
    }
}
