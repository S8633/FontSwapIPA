import SwiftUI
import WebKit

/// 内嵌网页打开蓝奏云，拦截下载（zip）交给 manager
struct WebView: UIViewRepresentable {
    let url: URL
    @ObservedObject var manager: FontSwapManager
    var onDownloaded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(manager: manager, onDownloaded: onDownloaded) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView()
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: url))
        return web
    }
    func updateUIView(_ web: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKDownloadDelegate {
        let manager: FontSwapManager
        let onDownloaded: () -> Void
        init(manager: FontSwapManager, onDownloaded: @escaping () -> Void) {
            self.manager = manager; self.onDownloaded = onDownloaded
        }

        func webView(_ web: WKWebView,
                     decidePolicyFor response: WKNavigationResponse,
                     decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
            let name = response.response.suggestedFilename ?? ""
            if name.lowercased().hasSuffix(".zip") || !response.canShowMIMEType {
                decisionHandler(.download)
            } else {
                decisionHandler(.allow)
            }
        }

        func webView(_ web: WKWebView, navigationResponse: WKNavigationResponse,
                     didBecome download: WKDownload) {
            download.delegate = self
        }

        func download(_ download: WKDownload,
                      decideDestinationUsing response: URLResponse,
                      suggestedFilename: String,
                      completionHandler: @escaping (URL?) -> Void) {
            let dst = FileManager.default.temporaryDirectory
                .appendingPathComponent(suggestedFilename)
            try? FileManager.default.removeItem(at: dst)
            completionHandler(dst)
        }

        func downloadDidFinish(_ download: WKDownload) {
            if let dst = download.progress.fileURL {
                manager.didDownload(zip: dst)
            }
            onDownloaded()
        }

        func download(_ download: WKDownload, didFailWithError error: Error,
                      resumeData: Data?) {
            manager.appendLog("下载失败：\(error.localizedDescription)")
        }
    }
}
