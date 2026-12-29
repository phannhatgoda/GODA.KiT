import AppKit
import Foundation

@MainActor
final class UpdateManager {
    static let shared = UpdateManager()

    private let repo = "phannhatgoda/GODA.KiT"
    private let lastCheckKey = "LastUpdateCheckTimestamp"
    private var isChecking = false

    private struct GitHubRelease: Decodable {
        let tag_name: String
        let html_url: String
        let body: String?
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browser_download_url: String
        }
    }

    var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.8.13"
    }

    /// Silent background check once every 24 hours (0% CPU when not due)
    func checkSilentlyIfDue() {
        let last = UserDefaults.standard.double(forKey: lastCheckKey)
        let now = Date().timeIntervalSince1970
        if now - last < 86_400 { return }
        checkForUpdates(userInitiated: false)
    }

    func checkForUpdates(userInitiated: Bool) {
        guard !isChecking else { return }
        isChecking = true
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: lastCheckKey)

        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            isChecking = false
            return
        }

        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("GODA.KiT/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        URLSession.shared.dataTask(with: req) { [weak self] data, response, error in
            Task { @MainActor in
                guard let self = self else { return }
                self.isChecking = false

                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      let data = data,
                      let release = try? JSONDecoder().decode(GitHubRelease.self, from: data) else {
                    if userInitiated {
                        self.showInfo(
                            title: "Không thể kiểm tra cập nhật",
                            message: "Vui lòng kiểm tra kết nối mạng hoặc thử lại sau."
                        )
                    }
                    return
                }

                let remoteVer = release.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                if self.isVersion(remoteVer, newerThan: self.currentVersion) {
                    self.promptUpdate(release: release, remoteVersion: remoteVer)
                } else if userInitiated {
                    self.showInfo(
                        title: "GODA.KiT đang ở phiên bản mới nhất",
                        message: "Bạn đang dùng bản v\(self.currentVersion) (mới nhất trên GitHub)."
                    )
                }
            }
        }.resume()
    }

    private func isVersion(_ a: String, newerThan b: String) -> Bool {
        let pa = a.split(separator: ".").compactMap { Int($0) }
        let pb = b.split(separator: ".").compactMap { Int($0) }
        let count = max(pa.count, pb.count)
        for i in 0..<count {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va > vb }
        }
        return false
    }

    private func promptUpdate(release: GitHubRelease, remoteVersion: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Đã có phiên bản mới: GODA.KiT v\(remoteVersion)"
        let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let shortNotes = notes.isEmpty ? "Bản cập nhật mới đã sẵn sàng trên GitHub." : String(notes.prefix(400))
        alert.informativeText = "Phiên bản hiện tại: v\(currentVersion)\n\n\(shortNotes)"

        let zipAsset = release.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
        if zipAsset != nil {
            alert.addButton(withTitle: "Cập nhật ngay")
            alert.addButton(withTitle: "Xem trên GitHub")
            alert.addButton(withTitle: "Để sau")
        } else {
            alert.addButton(withTitle: "Mở trang tải về")
            alert.addButton(withTitle: "Để sau")
        }

        let resp = alert.runModal()
        if let asset = zipAsset {
            if resp == .alertFirstButtonReturn {
                downloadAndInstall(downloadURLString: asset.browser_download_url)
            } else if resp == .alertSecondButtonReturn, let u = URL(string: release.html_url) {
                NSWorkspace.shared.open(u)
            }
        } else if resp == .alertFirstButtonReturn, let u = URL(string: release.html_url) {
            NSWorkspace.shared.open(u)
        }
    }

    private func downloadAndInstall(downloadURLString: String) {
        guard let url = URL(string: downloadURLString) else { return }

        let tempZip = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("GODA.KiT-update.zip")
        let tempDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("GODA.KiT-update-extract")

        URLSession.shared.downloadTask(with: url) { [weak self] localURL, _, error in
            Task { @MainActor in
                guard let self = self else { return }
                guard error == nil, let localURL = localURL else {
                    self.showInfo(title: "Tải bản cập nhật thất bại", message: "Vui lòng thử lại hoặc tải trực tiếp từ GitHub.")
                    return
                }

                let fm = FileManager.default
                try? fm.removeItem(at: tempZip)
                try? fm.removeItem(at: tempDir)

                do {
                    try fm.moveItem(at: localURL, to: tempZip)
                    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

                    let unzip = Process()
                    unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    unzip.arguments = ["-xk", tempZip.path, tempDir.path]
                    try unzip.run()
                    unzip.waitUntilExit()

                    guard unzip.terminationStatus == 0 else {
                        self.showInfo(title: "Giải nén thất bại", message: "Không thể giải nén file cập nhật.")
                        return
                    }

                    // Locate GODA.mac.app inside extracted folder
                    let extractedApp = tempDir.appendingPathComponent("GODA.KiT.app")
                    guard fm.fileExists(atPath: extractedApp.path) else {
                        self.showInfo(title: "File cập nhật không hợp lệ", message: "Không tìm thấy GODA.KiT.app trong gói tải về.")
                        return
                    }

                    let targetApp = Bundle.main.bundleURL.path.hasSuffix(".app")
                        ? Bundle.main.bundleURL.path
                        : "/Applications/GODA.KiT.app"

                    // Spawn detached updater script to swap app cleanly after current process exits
                    let pid = ProcessInfo.processInfo.processIdentifier
                    let script = """
                    while kill -0 \(pid) 2>/dev/null; do sleep 0.2; done
                    rm -rf "\(targetApp)"
                    cp -R "\(extractedApp.path)" "\(targetApp)"
                    xattr -dr com.apple.quarantine "\(targetApp)" 2>/dev/null || true
                    rm -rf "\(tempZip.path)" "\(tempDir.path)"
                    open "\(targetApp)"
                    """

                    let updater = Process()
                    updater.executableURL = URL(fileURLWithPath: "/bin/sh")
                    updater.arguments = ["-c", script]
                    try updater.run()

                    NSApplication.shared.terminate(nil)
                } catch {
                    self.showInfo(title: "Lỗi cập nhật", message: error.localizedDescription)
                }
            }
        }.resume()
    }

    private func showInfo(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Đóng")
        alert.runModal()
    }
}
