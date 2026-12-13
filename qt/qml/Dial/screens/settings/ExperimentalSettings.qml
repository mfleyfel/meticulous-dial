// Experimental of the quick settings (src/components/Settings/Experimental.tsx), in the bubble: features
// not yet part of the product, one menu away. Manual mode closes the bubble (still intercepting, so the
// release of this press cannot click through on the setup screen) and opens the manual setup. The scale
// to 0.01 g (scale_two_decimals) is toggled here, only on a backend that has the setting.
import QtQuick
import Dial

Item {
    id: screen
    anchors.fill: parent
    property bool inBubble: false

    readonly property var settings: BackendSettings.data

    readonly property var initialOptions: [
        { key: "manual_mode", label: "Manual mode" },
        { key: "scale_two_decimals", label: "scale 0.01 g" },
        { key: "back", label: "Back" }
    ]

    readonly property var options: {
        // The scale entry needs a backend that knows the setting (an update or rollback can briefly pair
        // the Dial with the previous one).
        const twoDecimalsKnown = !!settings && typeof settings.scale_two_decimals === "boolean"
        return initialOptions.filter(item => item.key !== "scale_two_decimals" || twoDecimalsKnown).map(item => {
            if (item.key === "scale_two_decimals")
                return { key: item.key, label: item.label + ": " + (settings.scale_two_decimals ? "ENABLED" : "DISABLED") }
            return item
        })
    }

    GestureHandler {
        enabled: Nav.bubbleInterceptsGesture
        onTurnLeft: menu.previous()
        onTurnRight: menu.next()
        onPressDown: {
            const item = screen.options[menu.activeIndex]
            if (!item) return
            switch (item.key) {
            case "manual_mode":
                Nav.setBubbleDisplay({ visible: false, component: "", interceptsGesture: true })
                Nav.setScreen("manualSetup")
                break
            case "scale_two_decimals":
                if (screen.settings) BackendSettings.update({ scale_two_decimals: !screen.settings.scale_two_decimals }).catch(() => {})
                break
            case "back":
                Nav.openBubble("quick-settings")
                break
            }
        }
    }

    OptionsMenu {
        id: menu
        options: screen.options
    }
}
