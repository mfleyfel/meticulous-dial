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

    // ---- MyChanges: heating_adjust. The loaded profile's temperature, output and variables sit in the list
    // under AUTO BREW and PUSH TO BREW (HeatingAdjustMenu), changed in place; BREW NOW gives way to a long
    // press on PUSH TO BREW, so turning down the list can never start the shot. Nothing reaches the machine
    // while the values change: the shot starts with them by aborting and loading the changed profile first
    // (the piston stays down and the heater on, so it is back in seconds), and a new temperature does that
    // as soon as the knob rests, so the heating aims at it. SAVE writes them to the stored profile.
    readonly property bool adjustOn: BackendSettings.value("heating_adjust", false) === true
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

    readonly property var valueTypes: ({
        temperature: { interval: 0.5, unit: "°C", min: 0, max: 99 },
        output: { interval: 0.5, unit: "g", min: 0, max: 100 },
        pressure: { interval: 0.1, unit: "bar", min: 0, max: 13 },
        flow: { interval: 0.1, unit: "ml/s", min: 0, max: 12 },
        weight: { interval: 0.1, unit: "g", min: 0, max: 2000 },
        time: { interval: 0.1, unit: "s", min: 0, max: 180 },
        power: { interval: 1, unit: "%", min: -99, max: 100 },
        piston_position: { interval: 1, unit: "%", min: 0, max: 100 }
    })
    readonly property var adjustValueRows: adjustableValues(running)
    readonly property bool pendingChange: adjustValueRows.some(r => valueOf(r) !== r.value)
    readonly property bool unsaved: {
        const before = adjustableValues(saved)
        return adjustValueRows.some(r => {
            const stored = before.find(s => s.key === r.key)
            return !stored || stored.value !== valueOf(r)
        })
    }
    readonly property var adjustRows: {
        const rows = [
            { key: "auto_start", kind: "option", label: "Auto brew" },
            { key: "push_to_brew", kind: "option", label: "Push to brew" }
        ]
        const before = adjustableValues(saved)
        for (const r of adjustValueRows) {
            const value = valueOf(r)
            const stored = before.find(s => s.key === r.key)
            rows.push({ key: r.key, kind: "value", label: r.label, value: formatValue(value, r.type),
                        changed: !stored || stored.value !== value })
        }
        if (adjustValueRows.length) rows.push({ key: "save", kind: "save", label: unsaved ? "Save" : "Saved", changed: unsaved })
        return rows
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

    // ---- heating_adjust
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

    // The rows a profile can change here: its temperature, its output and its numerical variables.
    function adjustableValues(profile) {
        if (!profile || profile.manual === true) return []
        const rows = [
            { key: "temperature", label: "Temperature", type: "temperature", value: Number(profile.temperature) },
            { key: "final_weight", label: "Output", type: "output", value: Number(profile.final_weight) }
        ]
        for (const variable of profile.variables || []) {
            if (typeof variable.value !== "number" || !valueTypes[variable.type]) continue
            rows.push({ key: "var:" + variable.key, label: variable.name, type: variable.type, value: variable.value })
        }
        return rows.filter(r => isFinite(r.value))
    }
    function valueOf(row) {
        return values[row.key] !== undefined ? values[row.key] : row.value
    }
    function formatValue(value, type) {
        const config = valueTypes[type]
        const digits = config.interval < 1 ? 1 : 0
        return value.toFixed(digits) + " " + config.unit
    }

    // The running profile with the values chosen here.
    function withValues(base) {
        const out = JSON.parse(JSON.stringify(base))
        delete out.isLast
        delete out.temporary
        for (const key in values) {
            if (key === "temperature") {
                out.temperature = values[key]
            } else if (key === "final_weight") {
                out.final_weight = values[key]
            } else {
                const variable = (out.variables || []).find(v => "var:" + v.key === key)
                if (variable) variable.value = values[key]
            }
        }
        return out
    }

    function adjustTurn(direction) {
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
        const row = adjustValueRows.find(r => r.key === key)
        if (!row) return
        const config = valueTypes[row.type]
        const next = Math.round((valueOf(row) + direction * config.interval) * 100) / 100
        if ((direction > 0 && next > config.max) || (direction < 0 && next < config.min)) return
        const changed = Object.assign({}, values)
        changed[key] = next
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
    // A long press on PUSH TO BREW: the shot now, without waiting for the target (BREW NOW).
    function adjustHold() {
        if (restarting || editing) return
        const row = adjustRows[adjustIndex]
        if (row && row.key === "push_to_brew") startWithValues()
    }
    function startWithValues() {
        if (pendingChange) restart(heatingFinished ? "ready" : "now")
        else startBrew()
    }
    function saveValues() {
        if (!unsaved || !running) return
        const profile = withValues(running)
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
            if (!row || screen.valueOf(row) === row.value) return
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
        pendingProfile = withValues(running)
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
        onClick: {
            if (screen.adjusting) {
                screen.adjustClick()
                return
            }
            Logic.createStartBrewGestureHandlers(screen.heatingFinished, screen.optionSelected, screen.startBrew).click()
        }
        onLongEncoder: {
            if (screen.adjusting) {
                screen.adjustHold()
                return
            }
            Logic.createStartBrewGestureHandlers(screen.heatingFinished, screen.optionSelected, screen.startBrew).longEncoder()
        }
        onDoubleClick: screen.brewDoubleClick()
        onTurnLeft: if (screen.adjusting) screen.adjustTurn(-1)
        onTurnRight: if (screen.adjusting) screen.adjustTurn(1)
    }

    // translateX(heatingFinished ? 10 + BUBBLES_WIDTH / 2 : 0), transition transform 0.6s (ease). The
    // heating_adjust list stays once it is hot, so nothing slides then.
    property real shift: heatingFinished && !adjusting ? 95 : 0
    Behavior on shift {
        NumberAnimation { duration: 600; easing.type: Easing.Bezier; easing.bezierCurve: Motion.EASE }
    }

    // ---- left: the bubbles, right-aligned against the middle, centered in the 230 px content
    BubbleAnimation {
        x: 230 - width + screen.shift
        y: screen.headerTop + 10 + 115 - height / 2
        temperature: screen.temperature
        waterStatus: screen.waterStatus
    }

    // ---- right
    // The options: CSSTransition "fade-options", in while heating or on AUTO BREW; 600 ms (ease) of height
    // 0 <-> 114, margin-top -20 <-> 0, margin-bottom 0 <-> 20 and opacity, unmounted after leaving.
    // The heating_adjust list stays in once it is hot, and is a row taller.
    readonly property bool menuIn: !heatingFinished || optionSelected === "auto_start" || adjusting
    readonly property int menuHeight: adjusting ? 152 : 114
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
        x: 250 + screen.shift
        y: screen.rightTop - 20 * (1 - screen.menuProgress)
        width: 220
        height: screen.menuHeight * screen.menuProgress
        opacity: screen.menuProgress
        clip: true
        Loader {
            active: screen.menuMounted && screen.adjusting
            sourceComponent: HeatingAdjustMenu {
                rows: screen.adjustRows
                activeIndex: screen.adjustIndex
                editing: screen.editing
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
            // heating_adjust: what a long press on PUSH TO BREW does while heating, and the restart running.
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
