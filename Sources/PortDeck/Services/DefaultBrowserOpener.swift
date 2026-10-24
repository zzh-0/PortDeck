import AppKit
import Foundation

struct DefaultBrowserOpener: BrowserOpening {
    func availableBrowsers() -> [BrowserOption] {
        let probeURL = URL(string: "https://localhost")!
        let applications = NSWorkspace.shared.urlsForApplications(toOpen: probeURL)
        let browsers = applications.compactMap { applicationURL -> BrowserOption? in
            guard let bundle = Bundle(url: applicationURL),
                  let identifier = bundle.bundleIdentifier else { return nil }
            let name = FileManager.default.displayName(atPath: applicationURL.path)
                .replacingOccurrences(of: ".app", with: "")
            return BrowserOption(id: identifier, name: name, applicationURL: applicationURL)
        }

        let unique = Dictionary(grouping: browsers, by: \.id).compactMap { $0.value.first }
        return [BrowserOption.systemDefault] + unique.sorted {
            if $0.id == BrowserOption.chromeBundleIdentifier { return true }
            if $1.id == BrowserOption.chromeBundleIdentifier { return false }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    func open(_ url: URL, preferredBrowserID: String) async throws {
        guard preferredBrowserID != BrowserOption.systemDefaultID,
              let browser = availableBrowsers().first(where: { $0.id == preferredBrowserID }),
              let applicationURL = browser.applicationURL else {
            guard NSWorkspace.shared.open(url) else {
                throw BrowserOpenError.failed("系统没有接受该网址")
            }
            return
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: applicationURL,
                configuration: configuration
            ) { _, error in
                if let error {
                    continuation.resume(throwing: BrowserOpenError.failed(error.localizedDescription))
                } else {
                    continuation.resume(returning: ())
                }
            }
        }
    }
}

enum BrowserOpenError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): "无法打开浏览器：\(message)"
        }
    }
}
