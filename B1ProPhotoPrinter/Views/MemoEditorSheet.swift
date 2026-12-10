import SwiftUI
import UIKit

struct MemoEditorSheet: View {
    @Binding var memo: MemoNoteContent
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isBodyFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section("樣式") {
                    Picker("便條樣式", selection: $memo.style) {
                        ForEach(MemoNoteStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("標題與時間") {
                    TextField("標題（選填，例如：今日待辦）", text: $memo.title)
                    Toggle("顯示列印日期與時間", isOn: $memo.showTimestamp)
                }

                Section {
                    TextEditor(text: $memo.body)
                        .focused($isBodyFocused)
                        .frame(minHeight: 190)

                    HStack(spacing: 10) {
                        Button("貼上文字") {
                            if let str = UIPasteboard.general.string, !str.isEmpty {
                                memo.body = str
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button("待辦範例") {
                            memo.style = .checklist
                            memo.title = "今日待辦"
                            memo.body = "- 確認事項與文件\n- 補印備忘貼紙\n- 下班前整理桌面"
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Button("清空", role: .destructive) {
                            memo.title = ""
                            memo.body = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } header: {
                    Text("便條內容")
                } footer: {
                    if memo.style == .checklist {
                        Text("每行會自動加上勾選方塊；若以「[x]」或「☑」開頭會顯示已勾選。")
                    } else {
                        Text("支援多行中文與英文自動換行排版，於 300 dpi 熱感紙張清晰呈現。")
                    }
                }

                Section("字級與對齊") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("字體大小")
                            .font(.subheadline)
                        Picker("字體大小", selection: $memo.fontSize) {
                            ForEach(MemoFontSize.allCases) { size in
                                Text(size.displayName).tag(size)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("文字對齊")
                            .font(.subheadline)
                        Picker("文字對齊", selection: $memo.alignment) {
                            ForEach(MemoTextAlignment.allCases) { align in
                                Text(align.displayName).tag(align)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }
            .navigationTitle("編輯便條紙")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                if memo.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    isBodyFocused = true
                }
            }
        }
    }
}
