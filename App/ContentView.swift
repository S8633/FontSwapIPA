import SwiftUI

struct ContentView: View {
    @StateObject private var manager = FontSwapManager()
    @State private var link = ""
    @State private var showWeb = false

    var body: some View {
        NavigationView {
            Form {
                Section("字体链接") {
                    TextField("粘贴蓝奏云链接或 zip 直链", text: $link)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                    Button("打开链接选字体") {
                        if let url = URL(string: link.trimmingCharacters(in: .whitespaces)) {
                            manager.openLink(url) { showWeb = true }
                        }
                    }
                    .disabled(link.isEmpty)
                    Text("蓝奏云链接会在内嵌网页打开，输网盘密码、点字体包下载，下载完自动回到这里。")
                        .font(.footnote).foregroundColor(.secondary)
                }
                Section("应用") {
                    if let name = manager.downloadedName {
                        Text("已下载：\(name)")
                    }
                    Button(manager.busy ? "处理中…" : "一键应用全局字体") {
                        manager.apply()
                    }
                    .disabled(manager.downloadedZip == nil || manager.busy)
                    Button("恢复原字体", role: .destructive) { manager.restore() }
                        .disabled(manager.busy)
                    Text("需先在 Dopamine 中挂载 /System/Library/Fonts，应用后自动重启用户空间生效。")
                        .font(.footnote).foregroundColor(.secondary)
                }
                if !manager.log.isEmpty {
                    Section("日志") {
                        ForEach(Array(manager.log.enumerated()), id: \.offset) {
                            Text($0.element).font(.footnote)
                        }
                    }
                }
            }
            .navigationTitle("Font一键替换")
            .sheet(isPresented: $showWeb) {
                if let url = manager.webURL {
                    WebView(url: url, manager: manager) { showWeb = false }
                }
            }
        }
    }
}
