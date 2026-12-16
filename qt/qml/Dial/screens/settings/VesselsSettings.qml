// The vessels of MyChanges, in the bubble: the weighing vessels the scale overlay recognises and can
// subtract (scale_vessels, each { name, weight }), the heaviest first, under "use vessels"
// (scale_vessel_subtract: the overlay takes off a vessel's weight, and opens for it on the heating screen,
// only while it is on). A vessel opens its own entries:
// its weight saved again from the scale's reading, renamed on the circle keyboard (over the whole screen),
// or deleted. "add vessel" saves the scale's reading, shown live, then asks for a name; a reading under
// 1 g is an empty scale and saves nothing. Back reopens MyChanges.
import QtQuick
import Dial

Item {
    id: screen
    anchors.fill: parent
    property bool inBubble: false

    // list | vessel (one vessel's entries) | name (the keyboard)
    property string mode: "list"
    property int selected: -1
    // What the keyboard is for: a new vessel's name (add) or the selected one's (rename).
    property string naming: ""
    property real pendingWeight: 0

    readonly property real smallestVessel: 1
    readonly property var vessels: {
        const saved = BackendSettings.value("scale_vessels", [])
        return Array.isArray(saved) ? saved : []
    }
    readonly property real reading: Number(Stats.sensors.w)
    readonly property bool readingUsable: isFinite(reading) && reading >= smallestVessel
    readonly property string readingLabel: readingUsable ? grams(reading) : "scale empty"

    function grams(weight) { return Number(weight).toFixed(2) + " g" }
    function rounded(weight) { return Math.round(weight * 100) / 100 }

    readonly property var options: {
        if (mode === "vessel") {
            return [
                { key: "update", label: "update weight: " + readingLabel },
                { key: "rename", label: "rename" },
                { key: "delete", label: "delete" },
                { key: "back", label: "Back" }
            ]
        }
        const subtract = BackendSettings.value("scale_vessel_subtract", null)
        const toggle = typeof subtract === "boolean"
                       ? [{ key: "use", label: "use vessels: " + (subtract ? "ENABLED" : "DISABLED") }] : []
        const list = vessels.map((v, i) => ({ key: "vessel", index: i, label: v.name + ": " + grams(v.weight) }))
        return toggle.concat(list, [
            { key: "add", label: "add vessel: " + readingLabel },
            { key: "back", label: "Back" }
        ])
    }

    // The whole list is saved each time, heaviest first, so the menu reads in the order the overlay checks.
    function save(list) {
        const sorted = list.slice().sort((a, b) => b.weight - a.weight)
        BackendSettings.update({ scale_vessels: sorted }).catch(() => {})
    }
    function show(newMode) {
        mode = newMode
        menu.activeIndex = 0
    }
    function named(text) {
        const name = text.trim()
        if (name.length) {
            if (naming === "add") {
                save(vessels.concat([{ name: name, weight: pendingWeight }]))
            } else if (selected >= 0 && selected < vessels.length) {
                save(vessels.map((v, i) => i === selected ? { name: name, weight: v.weight } : v))
            }
        }
        show("list")
    }

    GestureHandler {
        enabled: Nav.bubbleInterceptsGesture && screen.mode !== "name"
        onTurnLeft: menu.previous()
        onTurnRight: menu.next()
        onPressDown: {
            const item = screen.options[menu.activeIndex]
            if (!item) return
            if (screen.mode === "vessel") {
                const vessel = screen.vessels[screen.selected]
                switch (item.key) {
                case "update":
                    if (!vessel || !screen.readingUsable) return
                    screen.save(screen.vessels.map((v, i) => i === screen.selected ? { name: v.name, weight: screen.rounded(screen.reading) } : v))
                    screen.show("list")
                    break
                case "rename":
                    if (!vessel) return
                    screen.naming = "rename"
                    screen.mode = "name"
                    break
                case "delete":
                    if (vessel) screen.save(screen.vessels.filter((v, i) => i !== screen.selected))
                    screen.show("list")
                    break
                case "back":
                    screen.show("list")
                    break
                }
                return
            }
            switch (item.key) {
            case "use":
                // Written by name, so scripts/check-backend-contract.mjs checks it.
                BackendSettings.update({ scale_vessel_subtract: !BackendSettings.value("scale_vessel_subtract", false) })
                    .catch(() => {})
                break
            case "vessel":
                screen.selected = item.index
                screen.show("vessel")
                break
            case "add":
                if (!screen.readingUsable) return
                screen.pendingWeight = screen.rounded(screen.reading)
                screen.naming = "add"
                screen.mode = "name"
                break
            case "back":
                Nav.openBubble("myChangesSettings")
                break
            }
        }
    }

    OptionsMenu {
        id: menu
        visible: screen.mode !== "name"
        options: screen.options
        headerText: screen.mode === "vessel" && screen.vessels[screen.selected] ? screen.vessels[screen.selected].name : ""
    }

    // The keyboard covers the whole 480 px screen, as the factory reset's serial prompt does.
    Rectangle {
        visible: screen.mode === "name"
        x: screen.inBubble ? -60 : 0
        width: 480
        height: 480
        color: Theme.bubble
        Loader {
            anchors.fill: parent
            active: screen.mode === "name"
            sourceComponent: CircleKeyboard {
                name: screen.naming === "add" ? "name for " + screen.grams(screen.pendingWeight) : "new name"
                defaultValue: screen.naming === "rename" && screen.vessels[screen.selected] ? screen.vessels[screen.selected].name : ""
                capitalizeFirstLetter: false
                ignoreGestures: !Nav.bubbleInterceptsGesture
                onSubmitted: (text) => screen.named(text)
                onCancelled: screen.show(screen.naming === "rename" ? "vessel" : "list")
            }
        }
    }
}
