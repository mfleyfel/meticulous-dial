// The heating screen (src/components/Heating/HeatingScreen.tsx) in its ModularScreen: left, the water
// bubbles coloured by the temperature; right, AUTO BREW / PUSH TO BREW / BREW NOW, the temperature rolling
// and the target; below, the estimated time. "click to start" (heating finished): the options leave
// (unless AUTO BREW, which then starts the shot), both halves slide 95 px right in 0.6 s, the target fades
// and the footer reads "Push to brew"; a click or a long press starts the shot (push to brew, brew now).
// Without water: "No water", the bubbles drain and go grey, "Waiting... / Tap to retry".
//
// ModularScreen (modular.less): the area under the 115 px header; the left and right halves are 250 px
// tall with a 10 px padding, their content centered; the footer starts 250 px down.
import QtQuick
import Dial
import "BrewLogic.js" as Logic
import "AdjustLogic.js" as Adjust

Item {
    id: screen
    anchors.fill: parent
    property bool transitioning: false

    // The socket "action" events this screen sent (a test probe).
    property var sentActions: []
    readonly property var dialProbe_sent: sentActions
    function send(name) {
        sentActions = sentActions.concat([name])
        Backend.action(name)
    }

    readonly property int headerTop: 115

    // ---- state (HeatingScreen's selectors and useState)
    readonly property bool waterStatus: Stats.waterStatus
    readonly property int temperature: Math.round(Stats.sensors.t) || 0
    readonly property var temperatureTargetStatus: Stats.setpoints.temperature
    property real temperatureTarget: temperatureTargetStatus || 0
    property string optionSelected: "push_to_brew"
    readonly property bool heatingFinished: Stats.name === "click to start"

    // ---- MyChanges: profile_adjust, while heating (BrewCompleteScreen has it after the shot). The loaded
    // profile's temperature, output and variables sit in the list under AUTO BREW and PUSH TO BREW
    // (HeatingAdjustMenu), changed in place; BREW NOW gives way to holding the knob on PUSH TO BREW (its
    // fill, as BREW NOW had), so turning down the list can never start the shot. Nothing reaches the machine
    // while the values change: the shot starts with them by aborting and loading the changed profile first
    // (the piston stays down and the heater on, so it is back in seconds), and a new temperature does that
    // as soon as the knob rests, so the heating aims at it. SAVE writes them to the stored profile.
    readonly property bool adjustOn: BackendSettings.value("profile_adjust", false) === true
    readonly property bool adjusting: adjustOn && !(running && running.manual === true)
    // The profile the machine runs, and the stored one the rows are marked against.
    property var running: null
    property var saved: null
    property bool savedHere: false
    // Row key ("temperature", "final_weight", "var:<variable key>") -> the value chosen; a key that is
    // missing keeps the running profile's.
    property var values: ({})
    property int adjustIndex: 1
    property bool editing: false
    property bool restarting: false
    property bool loadSent: false
    property var pendingProfile: null
    // After a restart: "now" starts the shot as soon as the profile runs, "ready" once it is hot again.
    property string startAfterRestart: ""
    // The hold on PUSH TO BREW: its fill (0..1), and the click its let-go can still send.
    property real holdProgress: 0
    property bool swallowClick: false

    readonly property var adjustValueRows: Adjust.valueRows(running)
    readonly property bool pendingChange: adjustValueRows.some(r => Adjust.valueOf(values, r) !== r.value)
    readonly property bool unsaved: Adjust.unsaved(running, values, saved)
    readonly property var adjustRows: Adjust.menuRows([
        { key: "auto_start", kind: "option", label: "Auto brew" },
        { key: "push_to_brew", kind: "option", label: "Push to brew" }
    ], running, values, saved)
    // Past PUSH TO BREW the list takes the screen's width and the bubbles glow behind it (0.5 s each way).
    readonly property bool expanded: adjusting && !!adjustRows[adjustIndex] && adjustRows[adjustIndex].kind !== "option"
    property real expandProgress: expanded ? 1 : 0
    Behavior on expandProgress {
        NumberAnimation { duration: 500; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
    }

    // Test probes
    readonly property bool dialProbe_heatingFinished: heatingFinished
    readonly property int dialProbe_temperature: temperature
    readonly property string dialProbe_option: optionSelected
    readonly property real dialProbe_temperatureTarget: temperatureTarget
    readonly property string dialProbe_estimate: estimate.text
    readonly property bool dialProbe_adjusting: adjusting
    readonly property var dialProbe_adjustRows: adjustRows.map(r => r.kind === "value" ? r.label + " " + r.value : r.label)
    readonly property bool dialProbe_editing: editing
    readonly property bool dialProbe_restarting: restarting
    readonly property var dialProbe_pendingProfile: pendingProfile
    readonly property bool dialProbe_expanded: expanded
    readonly property real dialProbe_holdProgress: holdProgress
    // Tests: ends a restart before it loads anything into the emulated backend.
    function dialProbe_dropRestart() {
        restartFailed()
        return true
    }

    // "The stages dont necessarily correctly report the temperature target": cache it, and fall back on the
    // last profile's temperature.
    Connections {
        target: Profiles
        function onLastProfileChanged() { screen.lastProfileEffect(); screen.captureProfile() }
        function onProfileStartingChanged() { screen.idleEffect() }
    }
    function lastProfileEffect() {
        const last = Profiles.lastProfile
        if (last && last.profile && temperatureTarget == 0) temperatureTarget = last.profile.temperature || 0
    }
    onTemperatureTargetStatusChanged: {
        if (temperatureTargetStatus && temperatureTargetStatus > 0) temperatureTarget = temperatureTargetStatus
    }

    // Back home once the machine is idle again (no notification waiting, not just starting).
    Connections {
        target: Stats
        function onNameChanged() { screen.restartEffect(); screen.idleEffect() }
    }
    function idleEffect() {
        if (Stats.name === "idle" && !Notifications.hasNotifications && !Profiles.profileStarting && !restarting)
            Nav.setScreen("profileHome")
    }

    // Auto brew starts the shot as soon as heating is done; with changed values, it starts the changed
    // profile instead, once that is hot (this runs again when it is).
    function autoStartEffect() {
        if (!heatingFinished || restarting) return
        if (optionSelected === "auto_start") {
            if (adjusting && pendingChange) {
                restart("")
                return
            }
            send("continue")
            console.log("action,continue")
        }
    }
    onHeatingFinishedChanged: {
        autoStartEffect()
        if (heatingFinished && startAfterRestart === "ready" && !restarting) {
            startAfterRestart = ""
            startBrew()
        }
    }
    onOptionSelectedChanged: autoStartEffect()

    Component.onCompleted: {
        lastProfileEffect()
        captureProfile()
        if (adjusting) {
            const auto = !!(BackendSettings.data && BackendSettings.data.auto_start_shot)
            adjustIndex = auto ? 0 : 1
            optionSelected = auto ? "auto_start" : "push_to_brew"
        }
        idleEffect()
        autoStartEffect()
    }

    // ---- profile_adjust
    // Takes the profile the machine was given: a new one resets the values, the same one again (the
    // last-profile query catching up) only while nothing is changed or being applied.
    function captureProfile() {
        const last = Profiles.lastProfile && Profiles.lastProfile.profile
        if (!last || restarting) return
        if (!running || running.id !== last.id) {
            running = last
            saved = last
            savedHere = false
            values = ({})
        } else if (!pendingChange) {
            running = last
            if (!savedHere) saved = last
        }
    }

    function adjustTurn(direction) {
        cancelHold()
        if (restarting) return
        if (editing) {
            stepValue(direction)
            return
        }
        adjustIndex = Math.max(0, Math.min(adjustIndex + direction, adjustRows.length - 1))
        const row = adjustRows[adjustIndex]
        if (row.kind === "option") optionSelected = row.key
    }
    // Steps the focused value by its type's interval, stopping at the ends of its range.
    function stepValue(direction) {
        const key = adjustRows[adjustIndex].key
        const changed = Adjust.step(running, values, key, direction)
        if (!changed) return
        values = changed
        if (key === "temperature") temperatureRest.restart()
    }
    function adjustClick() {
        if (restarting) return
        const row = adjustRows[adjustIndex]
        if (!row) return
        if (editing) {
            editing = false
        } else if (row.kind === "value") {
            editing = true
        } else if (row.kind === "save") {
            saveValues()
        } else if (row.key === "push_to_brew" && heatingFinished) {
            startWithValues()
        }
    }
    // Holding the knob on PUSH TO BREW while heating: BREW NOW's fill across the row (darker here, the row
    // being yellow already), 1 s linear, then the shot without waiting for the target. Let go or turn before
    // the end and it winds back. The timing is the Dial's own, from the press and the release.
    function adjustPressDown() {
        swallowClick = false
        if (restarting || editing || heatingFinished) return
        const row = adjustRows[adjustIndex]
        if (!row || row.key !== "push_to_brew") return
        windBack.stop()
        holdFill.from = holdProgress
        holdFill.duration = 1000 * (1 - holdProgress)
        holdFill.start()
    }
    function cancelHold() {
        if (!holdFill.running) return
        holdFill.stop()
        windBack.start()
    }
    NumberAnimation {
        id: holdFill
        target: screen
        property: "holdProgress"
        to: 1
        onFinished: {
            screen.holdProgress = 0
            // The let-go after the fill can still send a click: it belongs to the hold.
            screen.swallowClick = true
            screen.startWithValues()
        }
    }
    NumberAnimation {
        id: windBack
        target: screen
        property: "holdProgress"
        to: 0
        duration: 200
        easing.type: Easing.Bezier
        easing.bezierCurve: Motion.EASE
    }
    function startWithValues() {
        if (pendingChange) restart(heatingFinished ? "ready" : "now")
        else startBrew()
    }
    function saveValues() {
        if (!unsaved || !running) return
        const profile = Adjust.withValues(running, values)
        Profiles.saveProfile(profile).then(() => {
            saved = profile
            savedHere = true
        }).catch(() => {})
    }

    // A new temperature goes to the machine once the knob has rested on it.
    Timer {
        id: temperatureRest
        interval: 1200
        onTriggered: {
            const row = screen.adjustValueRows.find(r => r.key === "temperature")
            if (!row || Adjust.valueOf(screen.values, row) === row.value) return
            screen.restart("")
        }
    }

    // Aborts the running profile and loads it with the values chosen here. The abort leaves the piston
    // down and the heater on; the load waits for "idle", the only state the backend loads a profile in.
    function restart(start) {
        if (restarting || !running) return
        restarting = true
        loadSent = false
        startAfterRestart = start
        pendingProfile = Adjust.withValues(running, values)
        restartTimeout.restart()
        send("abort")
        if (Stats.name === "idle") loadPending()
    }
    function loadPending() {
        loadSent = true
        Api.loadProfileFromJSON(pendingProfile).then(data => {
            if (!(data && typeof data === "object" && "name" in data)) throw new Error("Failed loading profile: " + (data && data.error))
            return Api.startProfile(5000)
        }).catch(error => {
            console.error(error && error.message ? error.message : error)
            restartFailed()
        })
    }
    // The changed profile runs once the machine leaves "idle" again.
    function restartEffect() {
        if (!restarting) return
        if (Stats.name === "idle") {
            if (!loadSent) loadPending()
            return
        }
        if (!loadSent || Stats.name === "starting...") return
        restarting = false
        restartTimeout.stop()
        running = pendingProfile
        if (startAfterRestart === "now" || (startAfterRestart === "ready" && heatingFinished)) {
            startAfterRestart = ""
            startBrew()
        }
    }
    function restartFailed() {
        restarting = false
        startAfterRestart = ""
        restartTimeout.stop()
        idleEffect()
    }
    Timer {
        id: restartTimeout
        interval: 15000
        onTriggered: {
            console.error("The changed profile did not start")
            screen.restartFailed()
        }
    }

    function startBrew() {
        send("continue")
        console.log("action,continue")
    }
    // A brew screen: a double click reaches the machine, but only the barometer may finish.
    function brewDoubleClick() {
        const decision = Logic.decideDoubleClick({ name: Stats.name, extracting: Stats.extracting }, { allowFinish: false })
        console.log("doubleClick decision", JSON.stringify({ screen: Nav.screen, decision: decision, name: Stats.name, extracting: Stats.extracting }))
        if (decision) send(decision)
    }

    GestureHandler {
        enabled: !Nav.bubbleInterceptsGesture
        onPressDown: if (screen.adjusting) screen.adjustPressDown()
        onPressUp: if (screen.adjusting) screen.cancelHold()
        onClick: {
            if (screen.adjusting) {
                if (screen.swallowClick) {
                    screen.swallowClick = false
                    return
                }
                screen.adjustClick()
                return
            }
            Logic.createStartBrewGestureHandlers(screen.heatingFinished, screen.optionSelected, screen.startBrew).click()
        }
        onLongEncoder: {
            // While heating the fill is the hold; once hot a long press brews, as a push does.
            if (screen.adjusting) {
                const row = screen.adjustRows[screen.adjustIndex]
                if (screen.heatingFinished && !screen.restarting && !screen.editing && row && row.key === "push_to_brew")
                    screen.startWithValues()
                return
            }
            Logic.createStartBrewGestureHandlers(screen.heatingFinished, screen.optionSelected, screen.startBrew).longEncoder()
        }
        onDoubleClick: screen.brewDoubleClick()
        onTurnLeft: if (screen.adjusting) screen.adjustTurn(-1)
        onTurnRight: if (screen.adjusting) screen.adjustTurn(1)
    }

    // translateX(heatingFinished ? 10 + BUBBLES_WIDTH / 2 : 0), transition transform 0.6s (ease). The
    // adjust list stays once it is hot, so nothing slides then.
    property real shift: heatingFinished && !adjusting ? 95 : 0
    Behavior on shift {
        NumberAnimation { duration: 600; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
    }

    // ---- left: the bubbles, right-aligned against the middle, centered in the 230 px content. With the
    // adjust list expanded they grow from the middle of the screen to fill it, dimmed behind the
    // list: the frames are scaled, not drawn bigger, so it costs nothing more each frame. The clip keeps
    // them under the title, with a fade so they don't end on a hard line.
    Item {
        y: 95
        width: 480
        height: 480 - y
        clip: true

        BubbleAnimation {
            readonly property real p: screen.expandProgress
            x: (230 - width + screen.shift) * (1 - p) + (240 - width / 2) * p
            y: (screen.headerTop + 10 + 115 - height / 2) * (1 - p) + (290 - height / 2) * p - parent.y
            scale: 1 + 1.6 * p
            opacity: 1 - 0.7 * p
            temperature: screen.temperature
            waterStatus: screen.waterStatus
        }
        Rectangle {
            width: parent.width
            height: 40
            opacity: screen.expandProgress
            gradient: Gradient {
                GradientStop { position: 0; color: "black" }
                GradientStop { position: 1; color: "transparent" }
            }
        }
    }

    // The temperature over the expanded list, in place of the row it leaves beside the bubbles.
    Text {
        visible: opacity > 0
        opacity: screen.expandProgress
        x: 40
        y: 122
        width: 400
        height: 18
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        text: {
            if (!screen.waterStatus) return "No water"
            const now = screen.temperature + " °C"
            if (screen.heatingFinished || !(screen.temperatureTarget > 0)) return now
            return now + "  →  " + Math.round(screen.temperatureTarget) + " °C"
        }
        color: "#e7e7e7"
        font.family: Theme.fontMono
        font.pixelSize: 16
    }

    // ---- right
    // The options: CSSTransition "fade-options", in while heating or on AUTO BREW; 600 ms (ease) of height
    // 0 <-> 114, margin-top -20 <-> 0, margin-bottom 0 <-> 20 and opacity, unmounted after leaving.
    // The adjust list stays in once it is hot, and is a row taller.
    readonly property bool menuIn: !heatingFinished || optionSelected === "auto_start" || adjusting
    // The adjust list: four rows, 38 px beside the bubbles and 50 px expanded.
    readonly property real menuHeight: adjusting ? 4 * (38 + 12 * expandProgress) : 114
    property bool menuMounted: menuIn
    property real menuProgress: menuIn ? 1 : 0
    onMenuInChanged: {
        if (menuIn) {
            menuMounted = true
            menuProgress = 0
            menuAnim.to = 1
        } else {
            menuAnim.to = 0
        }
        menuAnim.restart()
    }
    NumberAnimation {
        id: menuAnim
        target: screen
        property: "menuProgress"
        duration: 600
        easing.type: Easing.Bezier
        easing.bezierCurve: Motion.EASE
        onFinished: if (!screen.menuIn) screen.menuMounted = false
    }
    readonly property real menuSpace: menuMounted ? -20 * (1 - menuProgress) + menuHeight * menuProgress + 20 * menuProgress : 0
    readonly property real rightHeight: menuSpace + tempRow.height
    readonly property real rightTop: headerTop + 10 + (230 - rightHeight) / 2

    Item {
        id: menuBox
        visible: screen.menuMounted
        // Expanded: 400 px wide across the middle (the round edge leaves over 420 px there), under the
        // temperature.
        x: (250 + screen.shift) * (1 - screen.expandProgress) + 40 * screen.expandProgress
        y: (screen.rightTop - 20 * (1 - screen.menuProgress)) * (1 - screen.expandProgress) + 150 * screen.expandProgress
        width: 220 + 180 * screen.expandProgress
        height: screen.menuHeight * screen.menuProgress
        opacity: screen.menuProgress
        clip: true
        Loader {
            active: screen.menuMounted && screen.adjusting
            sourceComponent: HeatingAdjustMenu {
                rows: screen.adjustRows
                activeIndex: screen.adjustIndex
                editing: screen.editing
                holdProgress: screen.holdProgress
                wide: screen.expandProgress
            }
        }
        Loader {
            active: screen.menuMounted && !screen.adjusting
            sourceComponent: HeatingOptions {
                ignoreGestures: screen.heatingFinished || Nav.bubbleInterceptsGesture
                onOptionChange: (key) => screen.optionSelected = key
                onOptionHold: (key) => {
                    if (key === "brew_now" && !screen.heatingFinished) screen.startBrew()
                }
            }
        }
    }

    // The temperatures: a row 15 px in from the left and 10 px from the right, space-between.
    Item {
        id: tempRow
        x: 265 + screen.shift
        y: screen.rightTop + screen.menuSpace
        width: 195
        height: Math.max(leftBox.height, target.mounted ? (target.hasValues ? 51 : 11) : 0)
        // Gives way to the temperature line over the expanded list.
        opacity: 1 - screen.expandProgress
        visible: opacity > 0

        // SwitchTransition keyed on the water status: fade out 300 ms, then the new one in.
        property string key: String(screen.waterStatus)
        property string shownKey: key
        onKeyChanged: leftSwitch.restart()
        SequentialAnimation {
            id: leftSwitch
            NumberAnimation { target: leftBox; property: "opacity"; to: 0; duration: 300; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
            ScriptAction { script: tempRow.shownKey = tempRow.key }
            NumberAnimation { target: leftBox; property: "opacity"; to: 1; duration: 300; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
        }

        Item {
            id: leftBox
            readonly property bool showTemperature: tempRow.shownKey === "true" || screen.heatingFinished
            readonly property bool sensorError: screen.temperature > 500
            width: showTemperature && !sensorError ? bigTemp.width : statusLabel.width
            height: showTemperature && !sensorError ? bigTemp.height : statusLabel.height
            Temperature {
                id: bigTemp
                visible: leftBox.showTemperature && !leftBox.sensorError
                value: screen.temperature
                animated: true
            }
            // StatusLabel: 16 px upper case, 3 px spacing, line-height 120 %, padding 4 / 8.
            Item {
                id: statusLabel
                visible: !bigTemp.visible
                width: Math.min(statusText.implicitWidth, tempRow.width - target.width)
                height: statusText.height + 12
                Text {
                    id: statusText
                    y: 4
                    width: parent.width
                    text: leftBox.showTemperature ? Logic.sensorErrorLabel(screen.temperature) : "No water"
                    color: "white"
                    wrapMode: Text.WordWrap
                    lineHeightMode: Text.FixedHeight
                    lineHeight: 19.2
                    font.family: Theme.fontRegular
                    font.pixelSize: 16
                    font.letterSpacing: 3
                    font.capitalization: Font.AllUppercase
                }
            }
        }

        // Target: CSSTransition "fade" in while heating, 300 ms, unmounted after leaving.
        Item {
            id: target
            readonly property bool shownIn: !screen.heatingFinished
            property bool mounted: shownIn
            visible: mounted
            opacity: shownIn ? 1 : 0
            Behavior on opacity {
                NumberAnimation { duration: 300; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
            }
            onShownInChanged: if (shownIn) mounted = true
            onOpacityChanged: if (opacity === 0 && !shownIn) mounted = false
            readonly property bool hasValues: screen.temperature > 0 && screen.temperature <= 500
            width: hasValues ? Math.max(targetLabel.implicitWidth, smallTemp.width) : 0
            height: tempRow.height
            x: tempRow.width - width
            Text {
                id: targetLabel
                visible: target.hasValues
                y: 4
                height: 15
                verticalAlignment: Text.AlignVCenter
                text: "Target"
                color: "#99e7e7e7"
                font.family: Theme.fontRegular
                font.weight: Font.Light
                font.pixelSize: 15
                font.letterSpacing: 3
                font.capitalization: Font.AllUppercase
            }
            Temperature {
                id: smallTemp
                visible: target.hasValues
                y: target.height - 7 - height
                value: screen.temperatureTarget
                small: true
            }
        }
    }

    // ---- footer: ModularFooter (top 250, padding 10, centered column, gap 13), keyed on
    // heatingFinished-waterStatus with the same 300 ms fade out / in.
    readonly property var estimate: Logic.preheatTimeLeft(waterStatus, temperatureTargetStatus, temperatureTarget, temperature)
    Item {
        id: footer
        x: 20
        y: screen.headerTop + 250
        width: 440
        height: 480 - y

        property string key: screen.heatingFinished + "-" + screen.waterStatus
        property string shownKey: key
        onKeyChanged: footerSwitch.restart()
        SequentialAnimation {
            id: footerSwitch
            NumberAnimation { target: footerContent; property: "opacity"; to: 0; duration: 300; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
            ScriptAction { script: footer.shownKey = footer.key }
            NumberAnimation { target: footerContent; property: "opacity"; to: 1; duration: 300; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
        }

        Item {
            id: footerContent
            anchors.fill: parent
            readonly property bool finished: footer.shownKey.indexOf("true-") === 0
            readonly property bool water: footer.shownKey.slice(-4) === "true"

            Text {
                visible: !footerContent.finished
                x: 10
                y: 10
                width: 420
                height: 15
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: footerContent.water ? "Estimated time" : "Waiting..."
                color: "#99e7e7e7"
                font.family: Theme.fontRegular
                font.weight: Font.Light
                font.pixelSize: 15
                font.letterSpacing: 3
                font.capitalization: Font.AllUppercase
            }
            Text {
                visible: !footerContent.finished
                x: 10
                y: 10 + 15 + 13
                width: 420
                height: screen.estimate.big ? 40 : 20
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: screen.estimate.text
                color: "white"
                font.family: Theme.fontMono
                font.weight: screen.estimate.big ? Font.Light : Font.Normal
                font.pixelSize: screen.estimate.big ? 40 : 20
                font.letterSpacing: screen.estimate.big ? -0.8 : -0.4
            }
            // profile_adjust: what a long press on PUSH TO BREW does while heating, and the restart running.
            Text {
                readonly property bool holdHint: screen.adjusting && !screen.heatingFinished
                                                 && screen.adjustRows[screen.adjustIndex]
                                                 && screen.adjustRows[screen.adjustIndex].key === "push_to_brew"
                visible: screen.restarting || holdHint
                x: 10
                y: 88
                width: 420
                height: 15
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: screen.restarting ? "Applying changes" : "Hold to brew now"
                color: "#99e7e7e7"
                font.family: Theme.fontRegular
                font.weight: Font.Light
                font.pixelSize: 13
                font.letterSpacing: 2
                font.capitalization: Font.AllUppercase
            }
            // PushToStartLabel: 20 px, 4 px spacing, #e7e7e7, upper case, its bottom 60 px from the end
            // (line-height normal is 1 em with ABC Diatype in the Dial's WebKit).
            Text {
                id: pushLabel
                visible: footerContent.finished
                width: parent.width
                height: 20
                y: parent.height - 60 - height
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: "Push to brew"
                color: "#e7e7e7"
                font.family: Theme.fontRegular
                font.pixelSize: 20
                font.letterSpacing: 4
                font.capitalization: Font.AllUppercase
            }
        }
    }
}
