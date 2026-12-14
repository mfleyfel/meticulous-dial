// The heating screen's list with MyChanges' profile_adjust on (HeatingScreen.qml drives it): AUTO BREW and
// PUSH TO BREW in HeatingOptions' style, then the loaded profile's temperature, output and variables, then
// SAVE. Four rows show at a time, the list sliding to keep the focused one in view. A variable row shows its
// name on the left and its value on the right: yellow when it differs from the saved profile, between arrows
// while the knob is changing it. Only a view: the screen owns the rows, the focus and the editing.
//
// `wide` (0..1) takes it from the 220 px column beside the bubbles to the 400 px list across the screen. The
// texts are set at their wide size and scaled down in the column, so the change is one smooth movement
// instead of the font stepping a pixel at a time.
import QtQuick
import Dial

Item {
    id: menu
    // [{ key, kind: "option" | "value" | "save", label, value, changed }]
    property var rows: []
    property int activeIndex: 0
    property bool editing: false
    property int visibleRows: 4
    property real wide: 0
    // The hold on PUSH TO BREW (0..1).
    property real holdProgress: 0

    readonly property real rowHeight: 38 + 12 * wide
    readonly property string dialFocusedLabel: rows[activeIndex] ? rows[activeIndex].label : ""
    readonly property int firstShown: Math.max(0, Math.min(activeIndex - 1, rows.length - visibleRows))
    // Scales of the variable rows' name (14 px -> 20 px) and value (18 px -> 28 px).
    readonly property real nameScale: 0.7 + 0.3 * wide
    readonly property real valueScale: 18 / 28 + (1 - 18 / 28) * wide
    // In the column the top row meets the round edge of the screen; across the middle it has room.
    readonly property real valueInset: 22 - 6 * wide

    width: 220 + 180 * wide
    height: visibleRows * rowHeight
    clip: true

    // The first row shown, animated: the strip's position follows it at whatever height the rows have.
    property real shownRow: firstShown
    Behavior on shownRow { NumberAnimation { duration: 150; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE } }

    Item {
        id: strip
        width: menu.width
        y: -menu.shownRow * menu.rowHeight

        Repeater {
            model: menu.rows.length
            delegate: Rectangle {
                id: entry
                required property int index
                readonly property var row: menu.rows[index]
                readonly property bool active: index === menu.activeIndex
                y: index * menu.rowHeight
                width: menu.width
                height: menu.rowHeight
                radius: 4
                color: entry.active ? Theme.brandYellow : "transparent"

                // The hold on PUSH TO BREW: BREW NOW's fill from the left, darker than the yellow it covers.
                Rectangle {
                    visible: entry.active && entry.row.key === "push_to_brew" && width > 0
                    width: menu.holdProgress * entry.width
                    height: entry.height
                    radius: 4
                    color: Qt.darker(Theme.brandYellow, 1.45)
                }

                // AUTO BREW, PUSH TO BREW and SAVE: HeatingOptions' rows.
                Text {
                    visible: entry.row.kind !== "value"
                    x: 20
                    height: menu.rowHeight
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
                    x: 12 + 4 * menu.wide
                    width: (menu.width - x - valueText.implicitWidth * menu.valueScale - menu.valueInset - 14) / menu.nameScale
                    height: menu.rowHeight
                    scale: menu.nameScale
                    transformOrigin: Item.Left
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    text: entry.row.label
                    color: entry.active ? "black" : "#a0a0a0"
                    font.family: Theme.fontRegular
                    font.pixelSize: 20
                    font.letterSpacing: 1
                }
                Text {
                    id: valueText
                    visible: entry.row.kind === "value"
                    x: menu.width - menu.valueInset - implicitWidth
                    height: menu.rowHeight
                    scale: menu.valueScale
                    transformOrigin: Item.Right
                    verticalAlignment: Text.AlignVCenter
                    text: entry.active && menu.editing ? "‹ " + entry.row.value + " ›" : entry.row.value
                    color: entry.active ? "black" : (entry.row.changed ? Theme.brandYellow : "white")
                    font.family: Theme.fontMono
                    font.pixelSize: 28
                }
            }
        }
    }
}
