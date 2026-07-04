import SwiftUI

/// 앱 첫 화면: 소스 파일 목록.
/// 탭 → 에디터로 이동, + → 새 파일, 스와이프/길게 누르기 → 삭제·이름 변경.
struct FileListView: View {
    @StateObject private var store = FileStore()
    @State private var renameTarget: SourceFile?
    @State private var renameText = ""

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.files) { file in
                    NavigationLink(value: file) {
                        HStack(spacing: 12) {
                            Image(systemName: "doc.plaintext")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(file.name)
                                    .font(.headline)
                                Text(file.modifiedAt, format: .relative(presentation: .named))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            // 이름 변경/삭제 메뉴 (스와이프·길게 누르기로도 가능)
                            Menu {
                                Button {
                                    beginRename(file)
                                } label: {
                                    Label("이름 바꾸기", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    store.delete(file)
                                } label: {
                                    Label("삭제", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .font(.title3)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                            }
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 2)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.delete(file)
                        } label: {
                            Label("삭제", systemImage: "trash")
                        }
                        Button {
                            beginRename(file)
                        } label: {
                            Label("이름", systemImage: "pencil")
                        }
                    }
                    .contextMenu {
                        Button {
                            beginRename(file)
                        } label: {
                            Label("이름 바꾸기", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            store.delete(file)
                        } label: {
                            Label("삭제", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle("icoding")
            .navigationDestination(for: SourceFile.self) { file in
                IDEView(store: store, file: file)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        _ = store.create()
                    } label: {
                        Label("새 파일", systemImage: "plus")
                    }
                }
            }
            .overlay {
                if store.files.isEmpty {
                    ContentUnavailableView("파일이 없습니다",
                                           systemImage: "doc.badge.plus",
                                           description: Text("오른쪽 위 +로 새 파일을 만드세요."))
                }
            }
            .alert("이름 바꾸기", isPresented: Binding(
                get: { renameTarget != nil },
                set: { if !$0 { renameTarget = nil } }
            )) {
                TextField("파일 이름", text: $renameText)
                    .autocorrectionDisabled()
                Button("바꾸기") {
                    if let target = renameTarget {
                        store.rename(target, to: renameText)
                    }
                    renameTarget = nil
                }
                Button("취소", role: .cancel) { renameTarget = nil }
            }
        }
    }

    private func beginRename(_ file: SourceFile) {
        renameText = file.name
        renameTarget = file
    }
}

#Preview {
    FileListView()
}
