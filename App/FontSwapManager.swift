import Foundation
import UIKit

final class FontSwapManager: ObservableObject {
    @Published var log: [String] = []
    @Published var busy = false
    @Published var downloadedZip: URL?
    @Published var downloadedName: String?
    @Published var webURL: URL?

    private let fm = FileManager.default
    /// Dopamine 绑定挂载的实际路径在 preboot 下，UUID 和随机后缀每台机器不同，动态查找
    /// 例: /private/preboot/<UUID>/dopamine-XXXXXX/procursus/mnt/System/Library/Fonts
    private var fontsRoot: String {
        let preboot = "/private/preboot"
        if let uuids = try? fm.contentsOfDirectory(atPath: preboot) {
            for uuid in uuids {
                let base = "\(preboot)/\(uuid)"
                guard let entries = try? fm.contentsOfDirectory(atPath: base) else { continue }
                for entry in entries where entry.hasPrefix("dopamine-") {
                    let candidate = "\(base)/\(entry)/procursus/mnt/System/Library/Fonts"
                    if fm.fileExists(atPath: candidate) { return candidate }
                }
            }
        }
        return "/System/Library/Fonts" // 没找到挂载时回退（大概率写不进去，日志会提示）
    }
    private let backupRoot = "/var/mobile/Media/FontSwapBackup"
    private let subdirs = ["Core", "CoreAddition", "CoreUI", "LanguageSupport"]

    func appendLog(_ s: String) {
        DispatchQueue.main.async { self.log.append(s) }
    }

    func openLink(_ url: URL, showWeb: @escaping () -> Void) {
        if url.pathExtension.lowercased() == "zip" {
            downloadDirect(url) // zip 直链直接下载
        } else {
            webURL = url      // 蓝奏云等分享页走内嵌网页
            showWeb()
        }
    }

    private func downloadDirect(_ url: URL) {
        appendLog("下载中…")
        URLSession.shared.downloadTask(with: url) { tmp, response, error in
            guard let tmp = tmp, error == nil else {
                self.appendLog("下载失败：\(error?.localizedDescription ?? "未知")")
                return
            }
            let name = response?.suggestedFilename ?? url.lastPathComponent
            let dst = self.fm.temporaryDirectory.appendingPathComponent(name)
            try? self.fm.removeItem(at: dst)
            try? self.fm.moveItem(at: tmp, to: dst)
            self.didDownload(zip: dst)
        }.resume()
    }

    func didDownload(zip: URL) {
        DispatchQueue.main.async {
            self.downloadedZip = zip
            self.downloadedName = zip.lastPathComponent
            self.appendLog("已下载 \(zip.lastPathComponent)，点一键应用")
        }
    }

    /// 一键应用：解压 -> 备份 -> 覆盖 -> 清缓存 -> 重启用户空间
    func apply() {
        guard let zip = downloadedZip else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            defer { DispatchQueue.main.async { self.busy = false } }
            do {
                let work = self.fm.temporaryDirectory.appendingPathComponent("FontSwapWork")
                try? self.fm.removeItem(at: work)
                try self.fm.createDirectory(at: work, withIntermediateDirectories: true)
                self.appendLog("解压字体包…")
                let files = try Unzip.extract(zip: zip, to: work)
                self.appendLog("解压出 \(files.count) 个文件，备份原字体…")
                try self.backupOriginals()
                var applied = 0, skipped: [String] = []
                for file in files {
                    guard let dst = self.destination(for: file, workRoot: work) else {
                        skipped.append(file.lastPathComponent); continue
                    }
                    // 通过 root helper 覆盖（挂载目录需要 root 写）
                    if self.runHelper(["copy", file.path, dst]) { applied += 1 }
                    else { skipped.append(file.lastPathComponent) }
                }
                self.appendLog("已替换 \(applied) 个字体文件" +
                    (skipped.isEmpty ? "" : "，跳过 \(skipped.count) 个：\(skipped.joined(separator: ", "))"))
                self.appendLog("清键盘缓存，重启用户空间…")
                _ = self.runHelper(["finish"])
            } catch {
                self.appendLog("失败：\(error.localizedDescription)")
            }
        }
    }

    func restore() {
        busy = true
        DispatchQueue.global(qos: .userInitiated).async {
            defer { DispatchQueue.main.async { self.busy = false } }
            self.appendLog("恢复原字体…")
            if self.runHelper(["restore", self.backupRoot, self.fontsRoot]) {
                _ = self.runHelper(["finish"])
                self.appendLog("已恢复，重启用户空间后生效")
            } else {
                self.appendLog("恢复失败：没找到备份或 helper 出错")
            }
        }
    }

    /// 字体包内文件 -> 系统目标路径
    private func destination(for file: URL, workRoot: URL) -> String? {
        let rel = file.path.replacingOccurrences(of: workRoot.path + "/", with: "")
        let parts = rel.split(separator: "/").map(String.init)
        // 带目录：Core/xxx.ttf 直接对应
        if parts.count >= 2, subdirs.contains(parts[parts.count - 2]) {
            return "\(fontsRoot)/\(parts[parts.count - 2])/\(parts.last!)"
        }
        // 散文件：按文件名在系统目录里找同名
        for sub in subdirs {
            let candidate = "\(fontsRoot)/\(sub)/\(file.lastPathComponent)"
            if fm.fileExists(atPath: candidate) { return candidate }
        }
        return nil
    }

    private func backupOriginals() throws {
        if fm.fileExists(atPath: backupRoot + "/.done") { return }
        for sub in subdirs {
            let src = "\(fontsRoot)/\(sub)"
            let dst = "\(backupRoot)/\(sub)"
            _ = runHelper(["copydir", src, dst])
        }
        _ = runHelper(["touch", backupRoot + "/.done"])
    }

    /// 以 root 身份运行 bundle 内 helper（巨魔 persona）
    @discardableResult
    private func runHelper(_ args: [String]) -> Bool {
        guard let helper = Bundle.main.url(forResource: "fontswaphelper", withExtension: nil)
        else { appendLog("helper 未打包"); return false }
        return SpawnRoot.run(executable: helper, args: args) == 0
    }
}
