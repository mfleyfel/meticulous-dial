// MyChanges of the Experimental menu, in the bubble: this build's own changes, each listed only on a backend
// that has its setting, with what it does scrolling under the bar. The scale to 0.01 g (scale_two_decimals),
// a double tare opening the full-screen scale (scale_double_tap_full), the vessels (scale_vessels, their own
// menu with its own switch: VesselsSettings.qml), and the profile features (profile_adjust): the profile's
// variables on the heating screen and after a shot, and the last shot's ghost on the gauge and the graph.
// Back reopens Experimental.
import QtQuick
import Dial

Item {
    id: screen
    anchors.fill: parent
    property bool inBubble: false

    readonly property var settings: BackendSettings.data

    readonly property var initialOptions: [
        { key: "scale_two_decimals", label: "scale 0.01 g",
          description: "Weight to two decimals" },
        { key: "scale_double_tap_full", label: "double tare",
          description: "Double tare to open the full scale" },
        { key: "scale_vessels", label: "vessels",
          description: "Auto-tare known vessels, automatically display scale when placing saved vessel on scale while heating" },
        { key: "profile_adjust", label: "Profile Features",
          description: "Change and save profile variables when heating and after pulling a shot, also adds a ghost arm to show previous shot's pressure while pulling" },
        { key: "back", label: "Back" }
    ]

    function known(item) {
        if (item.key === "back") return true
        if (!settings) return false
        if (item.key === "scale_vessels") return Array.isArray(settings.scale_vessels)
        return typeof settings[item.key] === "boolean"
    }
    function label(item) {
        if (item.key === "back") return item.label
        const value = settings[item.key]
        if (item.key === "scale_vessels") return item.label + ": " + value.length
        return item.label + ": " + (value ? "ENABLED" : "DISABLED")
    }

    // A setting needs a backend that knows it (an update or rollback can briefly pair the Dial with the
    // previous one).
    readonly property var options: initialOptions.filter(known).map(item => ({ key: item.key, label: label(item),
                                                                               description: item.description || "" }))

    GestureHandler {
        enabled: Nav.bubbleInterceptsGesture
        onTurnLeft: menu.previous()
        onTurnRight: menu.next()
        onPressDown: {
            const item = screen.options[menu.activeIndex]
            if (!item) return
            const s = screen.settings
            // Each setting written by name, so scripts/check-backend-contract.mjs checks it.
            switch (item.key) {
            case "scale_two_decimals":
                if (s) BackendSettings.update({ scale_two_decimals: !s.scale_two_decimals }).catch(() => {})
                break
            case "scale_double_tap_full":
                if (s) BackendSettings.update({ scale_double_tap_full: !s.scale_double_tap_full }).catch(() => {})
                break
            case "profile_adjust":
                if (s) BackendSettings.update({ profile_adjust: !s.profile_adjust }).catch(() => {})
                break
            case "scale_vessels":
                Nav.openBubble("vesselsSettings")
                break
            case "back":
                Nav.openBubble("experimentalSettings")
                break
            }
        }
    }

    OptionsMenu {
        id: menu
        options: screen.options
    }
}
