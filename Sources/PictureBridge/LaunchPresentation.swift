import AppKit
import Carbon
import BridgeCore

enum LaunchPresentation {
    static func shouldShowWindow(settings: Settings, event: NSAppleEventDescriptor?, arguments: [String]) -> Bool {
        if arguments.contains("--background") { return false }
        if event?.eventID == kAEOpenApplication {
            // Apple passes the launch reason as an enum in keyAEPropData,
            // not as a Boolean parameter named keyAELaunchedAsLogInItem.
            let reason = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue
            if reason == keyAELaunchedAsLogInItem { return settings.showWindowAtLogin }
            if reason == keyAELaunchedAsServiceItem { return false }
        }
        // An explicit Finder/Spotlight launch must remain a way to open settings
        // even when the user has hidden both the login window and menu icon.
        return true
    }
}
