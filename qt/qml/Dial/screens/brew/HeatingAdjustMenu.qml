// The heating screen's list with MyChanges' heating_adjust on (HeatingScreen.qml drives it): AUTO BREW and
// PUSH TO BREW in HeatingOptions' style, then the loaded profile's temperature, output and variables, then
// SAVE. Four 38 px rows show at a time, the list sliding to keep the focused one in view. A variable row shows
// its name small and its value on the right: yellow when it differs from the saved profile, between arrows
// while the knob is changing it. Only a view: the screen owns the rows, the focus and the editing.
import QtQuick
import Dial

Item {
    id: menu
    // [{ key, kind: "option" | "value" | "save", label, value, changed }]
    property var rows: []
    property int activeIndex: 0
    property bool editing: false
    property int visibleRows: 4

    readonly property int optionHeight: 38
    readonly property string dialFocusedLabel: rows[activeIndex] ? rows[activeIndex].label : ""
    readonly property int firstShown: Math.max(0, Math.min(activeIndex - 1, rows.length - visibleRows))

    width: 220
    height: visibleRows * optionHeight
    clip: true

    Item {
        id: strip
        width: menu.width
        y: -menu.firstShown * menu.optionHeight
        Behavior on y { NumberAnimation { duration: 150; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE } }

        Repeater {
            model: menu.rows.length
            delegate: Rectangle {
                id: entry
                required property int index
                readonly property var row: menu.rows[index]
                readonly property bool active: index === menu.activeIndex
                y: index * menu.optionHeight
                width: menu.width
                height: menu.optionHeight
                radius: 4
                color: entry.active ? Theme.brandYellow : "transparent"

                // AUTO BREW, PUSH TO BREW and SAVE: HeatingOptions' rows.
                Text {
                    visible: entry.row.kind !== "value"
                    x: 20
                    height: 40
                    verticalAlignment: Text.AlignVCenter
                    text: entry.row.label
                    color: entry.active ? "black" : (entry.row.kind === "save" && !entry.row.changed ? "#808080" : "white")
                    font.family: Theme.fontRegular
                    font.weight: Font.Light
                    font.pixelSize: 20
                    font.letterSpacing: 4
                    font.capitalization: Font.AllUppercase
                }

                // A variable: its name on the left, its value on the right.
                Text {
                    visible: entry.row.kind === "value"
                    x: 12
                    width: 220 - 12 - valueText.implicitWidth - 30
                    height: menu.optionHeight
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    text: entry.row.label
                    color: entry.active ? "black" : "#a0a0a0"
                    font.family: Theme.fontRegular
                    font.pixelSize: 14
                    font.letterSpacing: 1
                }
                Text {
                    id: valueText
                    visible: entry.row.kind === "value"
                    // 22 px in: the top row meets the round edge of the screen.
                    x: 220 - 22 - implicitWidth
                    height: menu.optionHeight
                    verticalAlignment: Text.AlignVCenter
                    text: entry.active && menu.editing ? "‹ " + entry.row.value + " ›" : entry.row.value
                    color: entry.active ? "black" : (entry.row.changed ? Theme.brandYellow : "white")
                    font.family: Theme.fontMono
                    font.pixelSize: 18
                }
            }
        }
    }
}
