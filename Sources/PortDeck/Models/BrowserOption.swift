import Foundation

struct BrowserOption: Identifiable, Hashable {
    static let systemDefaultID = "system-default"
    static let chromeBundleIdentifier = "com.google.Chrome"

    let id: String
    let name: String
    let applicationURL: URL?

    static let systemDefault = BrowserOption(
        id: systemDefaultID,
        name: "系统默认浏览器",
        applicationURL: nil
    )
}

enum PortDeckDefaults {
    static let browserBundleIdentifier = "browserBundleIdentifier"
    static let showOllama = "sidebar.showOllama"
    static let showLMStudio = "sidebar.showLMStudio"
    static let showDocker = "sidebar.showDocker"
}
