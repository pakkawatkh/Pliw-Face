import AppKit
import Foundation

public struct PliwFaceUpdateInfo: Codable, Equatable {
    public let latestVersion: String
    public let releaseDate: String?
    public let downloadUrl: String
    public let zipUrl: String?
    public let pageUrl: String?
    public let releaseNotes: String?

    public var preferredDownloadURL: URL? {
        if let zip = zipUrl, let url = URL(string: zip) {
            return url
        }
        return URL(string: downloadUrl)
    }

    public static func isVersion(_ remote: String, newerThan local: String) -> Bool {
        let cleanRemote = remote.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        let cleanLocal = local.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        let vRemote = cleanRemote.split(separator: ".").compactMap { Int($0) }
        let vLocal = cleanLocal.split(separator: ".").compactMap { Int($0) }
        let maxCount = max(vRemote.count, vLocal.count)
        guard maxCount > 0 else { return false }

        for i in 0..<maxCount {
            let r = i < vRemote.count ? vRemote[i] : 0
            let l = i < vLocal.count ? vLocal[i] : 0
            if r > l { return true }
            if r < l { return false }
        }
        return false
    }
}

@MainActor
public final class UpdateChecker: ObservableObject {
    public static let shared = UpdateChecker()

    public static let primaryManifestURL = URL(string: "https://pakkawatkh.github.io/public/pliw-face/version.json")!
    public static let fallbackManifestURL = URL(string: "https://raw.githubusercontent.com/pakkawatkh/public/main/public/pliw-face/version.json")!

    @Published public private(set) var isChecking = false
    @Published public private(set) var isInstalling = false
    @Published public private(set) var updateAvailable = false
    @Published public private(set) var latestInfo: PliwFaceUpdateInfo?
    @Published public private(set) var statusMessage: String?
    @Published public private(set) var isError = false

    public var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.1"
    }

    private init() {}

    public func checkForUpdates() {
        guard !isChecking, !isInstalling else { return }
        isChecking = true
        isError = false
        statusMessage = L10n.t("กำลังตรวจหาอัปเดต…", "Checking for updates…")

        Task {
            defer { isChecking = false }
            do {
                let info = try await fetchManifestWithFallback()
                latestInfo = info
                if PliwFaceUpdateInfo.isVersion(info.latestVersion, newerThan: currentVersion) {
                    updateAvailable = true
                    statusMessage = L10n.t("พบเวอร์ชันใหม่ v\(info.latestVersion)", "Update available: v\(info.latestVersion)")
                } else {
                    updateAvailable = false
                    statusMessage = L10n.t("เป็นเวอร์ชันล่าสุดแล้ว (v\(currentVersion))", "Up to date (v\(currentVersion))")
                }
            } catch {
                isError = true
                statusMessage = L10n.t("ตรวจหาอัปเดตไม่สำเร็จ", "Update check failed")
            }
        }
    }

    public func installLatestUpdate() {
        guard !isInstalling, let url = latestInfo?.preferredDownloadURL else { return }
        isInstalling = true
        isError = false
        statusMessage = L10n.t("กำลังดาวน์โหลดอัปเดต…", "Downloading update…")

        Task {
            defer { isInstalling = false }
            do {
                let (downloadedFile, response) = try await URLSession.shared.download(from: url)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    isError = true
                    statusMessage = L10n.t("ดาวน์โหลดไม่สำเร็จ", "Download failed")
                    return
                }

                let workDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PliwFace-Update-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                var handoff = false
                defer {
                    if !handoff {
                        try? FileManager.default.removeItem(at: workDir)
                    }
                }

                let unzip = Process()
                unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                unzip.arguments = ["-xk", downloadedFile.path, workDir.path]
                try unzip.run()
                unzip.waitUntilExit()
                guard unzip.terminationStatus == 0 else {
                    isError = true
                    statusMessage = L10n.t("แตกไฟล์ไม่สำเร็จ", "Extraction failed")
                    return
                }

                let extractedApp = workDir.appendingPathComponent("Pliw Face.app")
                guard FileManager.default.fileExists(atPath: extractedApp.path) else {
                    isError = true
                    statusMessage = L10n.t("ไม่พบ Pliw Face.app ในแพ็กเกจ", "Pliw Face.app not found in archive")
                    return
                }

                let targetPath = "/Applications/Pliw Face.app"
                let pid = ProcessInfo.processInfo.processIdentifier
                let scriptURL = workDir.appendingPathComponent("install_update.sh")
                let script = """
                #!/bin/bash
                set -e
                while kill -0 \(pid) 2>/dev/null; do
                  sleep 0.2
                done
                SRC="\(extractedApp.path)"
                DST="\(targetPath)"
                BAK="\(workDir.path)/Pliw Face.app.bak"
                if [ -d "$DST" ]; then
                  mv "$DST" "$BAK"
                fi
                if ! /usr/bin/ditto "$SRC" "$DST"; then
                  if [ -d "$BAK" ]; then
                    rm -rf "$DST"
                    mv "$BAK" "$DST"
                  fi
                  rm -rf "\(workDir.path)"
                  exit 1
                fi
                /usr/bin/xattr -d -r com.apple.quarantine "$DST" 2>/dev/null || true
                /usr/bin/open "$DST"
                rm -rf "\(workDir.path)"
                """
                try script.write(to: scriptURL, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

                let launcher = Process()
                launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
                launcher.arguments = [scriptURL.path]
                try launcher.run()
                handoff = true
                NSApp.terminate(nil)
            } catch {
                isError = true
                statusMessage = error.localizedDescription
            }
        }
    }

    private func fetchManifestWithFallback() async throws -> PliwFaceUpdateInfo {
        do {
            return try await fetchManifest(from: Self.primaryManifestURL)
        } catch {
            return try await fetchManifest(from: Self.fallbackManifestURL)
        }
    }

    private func fetchManifest(from url: URL) async throws -> PliwFaceUpdateInfo {
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(PliwFaceUpdateInfo.self, from: data)
    }
}
