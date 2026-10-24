import SwiftUI

struct BrowserOpenMenu: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PortDeckDefaults.browserBundleIdentifier)
    private var defaultBrowserID = BrowserOption.chromeBundleIdentifier
    let action: (String) -> Void

    var body: some View {
        Menu {
            Section("选择浏览器（仅本次）") {
                ForEach(store.availableBrowsers) { browser in
                    Button {
                        action(browser.id)
                    } label: {
                        if browser.id == defaultBrowserID {
                            Label("\(browser.name)（默认）", systemImage: "checkmark")
                        } else {
                            Text(browser.name)
                        }
                    }
                }
            }

            Divider()
            SettingsLink {
                Label("更改默认浏览器…", systemImage: "gearshape")
            }
        } label: {
            Label("用 \(store.browserName(for: defaultBrowserID)) 打开", systemImage: "globe")
        } primaryAction: {
            action(defaultBrowserID)
        }
        .help("点击使用默认浏览器；展开菜单可为本次选择其他浏览器")
    }
}
