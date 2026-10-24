import SwiftUI

/// Shared by the main window and Settings so changes propagate through AppStorage.
struct SidebarDisplayPreferences: DynamicProperty {
    @AppStorage var showOllama: Bool
    @AppStorage var showLMStudio: Bool
    @AppStorage var showDocker: Bool

    init(defaults: UserDefaults = .standard) {
        _showOllama = AppStorage(wrappedValue: false, PortDeckDefaults.showOllama, store: defaults)
        _showLMStudio = AppStorage(wrappedValue: false, PortDeckDefaults.showLMStudio, store: defaults)
        _showDocker = AppStorage(wrappedValue: true, PortDeckDefaults.showDocker, store: defaults)
    }

    var visibility: SidebarToolVisibility {
        SidebarToolVisibility(showOllama: showOllama, showLMStudio: showLMStudio, showDocker: showDocker)
    }
}
