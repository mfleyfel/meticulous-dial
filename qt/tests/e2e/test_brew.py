"""The brew screens: heating, the barometer, purge, Brew complete with the shot graph, the last shot and the
heating timeout (ported from meticulous-integration tests/test_dial_espresso.py, and the cases of
tests/sw120-heating-long-press.test.mjs; the pure modules run their React unit tests in qt/scripts/js-tests.sh).

Two kinds of tests:
- shots the emulated backend brews (api/emulation.py replays a recorded shot: closing valve, Preinfusion,
  Infusion, retracting, remove cup, purge, idle; about 130 s). It skips the heating (its samples have
  time 0) and never asks "click to purge", and it ignores "finish".
- machine states the emulation cannot produce (heating, no water, sensor errors, manual brews, ...): the
  Dial's socket events are paused (Backend._socket) and the states go in through Backend.onStatus, the
  path a socket "status" event takes.
The actions a screen sends are read from its dialProbe_sent.
"""

import json
import math
import time
import uuid

import pytest


def js(screen, code):
    return screen.c.call({"cmd": "eval", "js": code})["value"]


def default_profile(backend):
    _, defaults = backend.get("/api/v1/profile/defaults")
    return dict(defaults["default"][0])


def a_profile(backend):
    profile = {**default_profile(backend), "id": str(uuid.uuid4()), "name": f"Espresso {uuid.uuid4().hex[:6]}"}
    status, body = backend.post("/api/v1/profile/save", profile)
    assert status == 200, body
    return profile


def routes(screen):
    return [name for _, name in screen.state()["history"]]


def in_order(seen, wanted):
    it = iter(seen)
    return all(any(x == w for x in it) for w in wanted)


def machine_status(screen):
    return js(screen, "Stats.name")


def wait_for(predicate, timeout_s, what):
    deadline = time.monotonic() + timeout_s
    while time.monotonic() < deadline:
        if predicate():
            return
        time.sleep(0.1)
    raise AssertionError(f"timed out waiting for {what}")


def sent(screen):
    return screen.probe("sent") or []


# ---------------------------------------------------------------------------------------------------------
# Injected machine states

DEFAULT_STATUS = {
    "id": "e2e", "state": "brewing", "name": "heating", "extracting": False,
    "sensors": {"p": 0.0, "f": 0.0, "w": 0.0, "t": 60.0, "g": 0.0},
    "time": 0, "profile_time": 0, "profile": "E2E", "setpoints": {"active": None, "temperature": 90},
    "loaded_profile": "E2E",
}


class Machine:
    """Machine states straight into the Dial, its own socket events paused."""

    def __init__(self, screen):
        self.screen = screen

    def pause(self):
        js(self.screen, "Backend._socket.enabled = false")

    def resume(self):
        js(self.screen, "Stats.setWaterStatus(true); Stats.setWaitingForAction(false); Backend._socket.enabled = true")

    def status(self, **changes):
        s = json.loads(json.dumps(DEFAULT_STATUS))
        for k, v in changes.items():
            if isinstance(v, dict) and isinstance(s.get(k), dict) and k != "setpoints":
                s[k].update(v)
            else:
                s[k] = v
        js(self.screen, f"Backend.onStatus({json.dumps(s)}); 'ok'")
        return s

    def stats(self, **changes):
        """The same status name again (Backend.onStatus only refreshes the stats then)."""
        return self.status(**changes)

    def water(self, present):
        js(self.screen, f"Stats.setWaterStatus({'true' if present else 'false'})")

    def sensors(self, **values):
        base = {k: 0 for k in ("t_ext_1", "t_ext_2", "t_bar_up", "t_bar_mu", "t_bar_md", "t_bar_down", "t_tube",
                               "t_motor_temp", "lam_temp", "p", "a_0", "a_1", "a_2", "a_3", "m_pos", "m_spd",
                               "m_pwr", "m_cur", "bh_pwr", "bh_cur", "motor_temp", "weight_pred")}
        base.update(values)
        js(self.screen, f"Stats.setSensors({json.dumps(base)}); 'ok'")

    def idle(self):
        self.status(name="idle", state="idle", extracting=False)


def restore_last_profile(screen):
    """The backend's own last profile again: manual_brew plants a manual one, and Brew complete treats a
    shot as manual (and keeps its graph at idle) while that is the last profile."""
    js(screen, "Profiles.refetchLast(); 'ok'")
    planted = "['manual', 'e2e-adjust'].indexOf(Profiles.lastProfile.profile.id) >= 0"
    wait_for(lambda: js(screen, f"(Profiles.lastProfile && Profiles.lastProfile.profile && {planted}) ? 'planted' : 'real'") == "real",
             10, "the backend's last profile")


@pytest.fixture
def machine(screen):
    screen.wait_for_home()
    m = Machine(screen)
    m.pause()
    m.idle()
    yield m
    m.idle()
    m.resume()
    restore_last_profile(screen)


# ---- heating


def test_heating_shows_the_temperature_its_target_and_the_time_left(screen, machine):
    """Protects: following the preheat (HeatingScreen preheatTimeLeft).

    Limit: the temperature rounded, the target from the setpoint, the estimate in 15 s steps from the
    distance to the target ("a few seconds" within 2 °C, "less than 30 seconds" within 5, "stabilizing..."
    without a setpoint).
    """
    machine.status(name="heating", sensors={"t": 61.4})
    screen.wait_for_route("heating")
    screen.wait_for_text("Estimated time")
    assert screen.probe("temperature") == 61
    assert screen.probe("temperatureTarget") == 90
    assert screen.has_text("Target")
    assert screen.probe("estimate") == "1:45"
    screen.wait_for_text("1:45")

    machine.stats(name="heating", sensors={"t": 86.4})
    wait_for(lambda: screen.probe("estimate") == "less than 30 seconds", 3, "less than 30 seconds")
    machine.stats(name="heating", sensors={"t": 88.5})
    wait_for(lambda: screen.probe("estimate") == "a few seconds", 3, "a few seconds")
    machine.stats(name="heating", sensors={"t": 70}, setpoints={"active": None})
    wait_for(lambda: screen.probe("estimate") == "stabilizing...", 3, "stabilizing...")
    # The cached target stays.
    assert screen.probe("temperatureTarget") == 90


def test_heating_without_water_asks_for_it(screen, machine):
    """Protects: the "pour water" step of a shot (Pour water and click to continue)."""
    machine.status(name="heating", sensors={"t": 70})
    screen.wait_for_route("heating")
    machine.status(name="Pour water and click to continue", sensors={"t": 70})
    screen.wait_for_text("No water")
    screen.wait_for_text("Waiting...")
    screen.wait_for_text("Tap to retry")
    assert screen.probe("bubbleGradient") == 0
    # The bubbles finish their loop, then drain (frames 312-375).
    wait_for(lambda: screen.probe("bubbleSegment") == [312, 375], 15, "the bubbles draining")
    # Water again: the temperature comes back (the footer fades out and in, 600 ms), the bubbles restart.
    machine.water(True)
    wait_for(lambda: screen.probe("bubbleSegment") == [0, 312], 2, "the bubbles back")
    wait_for(lambda: not screen.has_text("No water"), 3, "the temperature back")
    screen.wait_for_text("Estimated time")


@pytest.mark.parametrize(("temperature", "label"), [
    (4000, "Temperature calculation failed"),
    (2000, "Waiting for sensor data to become valid"),
    (1000, "All sensors offline. Please restart"),
    (3000, "Unknown sensor error"),
])
def test_heating_names_the_sensor_errors(screen, machine, temperature, label):
    """Protects: SensorErrorLabel: the firmware's temperature error codes in place of the temperature."""
    machine.status(name="heating", sensors={"t": temperature})
    screen.wait_for_route("heating")
    screen.wait_for_text(label)
    assert not screen.has_text("Target")


def test_heating_options_and_brew_now(screen, machine):
    """Protects: choosing how the shot starts while heating (Heating/OptionsMenu.tsx).

    Limit: PUSH TO BREW focused unless auto_start_shot; turning moves through AUTO BREW, PUSH TO BREW and
    BREW NOW; BREW NOW sends continue after its 2 s fill (brew now, without waiting for the target).
    """
    _, settings = screen_settings(screen)
    machine.status(name="heating", sensors={"t": 70})
    screen.wait_for_route("heating")
    screen.wait_for_focus("Auto brew" if settings.get("auto_start_shot") else "Push to brew")
    screen.controls.left(2)
    screen.wait_for_focus("Auto brew")
    assert screen.probe("option") == "auto_start"
    screen.controls.right()
    screen.wait_for_focus("Push to brew")
    screen.controls.right()
    screen.wait_for_focus("Brew now")
    assert sent(screen) == []
    time.sleep(1.0)
    assert sent(screen) == [], "brew now fired before its fill ended"
    wait_for(lambda: sent(screen) == ["continue"], 3, "continue after the 2 s fill")
    # Leaving BREW NOW before the end cancels it.
    screen.controls.left()
    screen.controls.right()
    time.sleep(0.8)
    screen.controls.left()
    time.sleep(2)
    assert sent(screen) == ["continue"], sent(screen)


def screen_settings(screen):
    return None, json.loads(js(screen, "JSON.stringify(BackendSettings.data || {})"))


def test_heating_finished_push_to_brew(screen, machine):
    """Protects: "click to start": the options leave, both halves slide right, "Push to brew", and a push
    (or a long press, once: sw120) sends continue; before the target a push sends nothing."""
    machine.status(name="heating", sensors={"t": 85})
    screen.wait_for_route("heating")
    screen.wait_for_focus("Push to brew")
    screen.controls.push()
    assert sent(screen) == [], "a push while heating started the shot"
    screen.controls.long_push()
    assert sent(screen) == []

    machine.status(name="click to start", sensors={"t": 90})
    wait_for(lambda: screen.probe("heatingFinished"), 3, "heating finished")
    screen.wait_for_text("Push to brew")
    time.sleep(0.8)
    assert screen.focused() is None, "the options are still there"
    assert not screen.has_text("Estimated time")
    screen.controls.push()
    assert sent(screen) == ["continue"]
    screen.controls.long_push()
    assert sent(screen) == ["continue", "continue"], "a long press must start exactly once"


def test_auto_brew_starts_the_shot_at_the_target(screen, machine):
    """Protects: AUTO BREW: the shot starts by itself when heating ends."""
    machine.status(name="heating", sensors={"t": 85})
    screen.wait_for_route("heating")
    screen.controls.left(2)
    screen.wait_for_focus("Auto brew")
    assert sent(screen) == []
    machine.status(name="click to start", sensors={"t": 90})
    wait_for(lambda: sent(screen) == ["continue"], 3, "the automatic continue")
    # AUTO BREW keeps its menu.
    assert screen.focused() == "Auto brew"


def test_a_double_push_while_heating_aborts(screen, machine):
    """Protects: changing your mind before the shot (brewDoubleClick.ts): heating may only abort."""
    machine.status(name="heating", sensors={"t": 70})
    screen.wait_for_route("heating")
    screen.controls.double_push()
    assert sent(screen) == ["abort"]
    machine.idle()
    screen.wait_for_route("profileHome")


# ---- MyChanges: profile_adjust, while heating

ADJUST_PROFILE = {
    "id": "e2e-adjust", "name": "Adjust", "temperature": 92, "final_weight": 38, "stages": [],
    "variables": [
        {"key": "pressure_cap", "name": "Pressure cap", "type": "pressure", "value": 9},
        {"key": "extraction_flow", "name": "Extraction flow", "type": "flow", "value": 2},
    ],
}

ADJUST_ROWS = ["Auto brew", "Push to brew", "Temperature 92.0 °C", "Output 38.0 g", "Pressure cap 9.0 bar",
               "Extraction flow 2.0 ml/s", "Saved"]


@pytest.fixture
def adjusting(screen, machine, backend):
    """The heating screen with profile_adjust on and a loaded profile with two variables (planted once the
    status change refetched the last profile), the focus on AUTO BREW."""
    _, before = backend.get("/api/v1/settings/")
    if "profile_adjust" not in before:
        pytest.skip("this backend has no profile_adjust setting")
    backend.post("/api/v1/settings/", {"profile_adjust": True})
    try:
        wait_for(lambda: js(screen, "String(BackendSettings.value('profile_adjust', false))") == "true", 5,
                 "the Dial to read profile_adjust")
        machine.status(name="heating", sensors={"t": 70})
        screen.wait_for_route("heating")
        time.sleep(1.0)
        js(screen, f"Profiles.lastProfile = {{ load_time: 0, profile: {json.dumps(ADJUST_PROFILE)} }}")
        wait_for(lambda: screen.probe("adjustRows") == ADJUST_ROWS, 3, "the profile's rows")
        screen.controls.left(2)
        screen.wait_for_focus("Auto brew")
        yield machine
    finally:
        backend.post("/api/v1/settings/", {"profile_adjust": before["profile_adjust"]})


def test_profile_adjust_lists_the_values_and_holding_push_to_brew_brews_now(screen, adjusting):
    """Protects: MyChanges profile_adjust: the profile's temperature, output and variables listed under AUTO
    BREW and PUSH TO BREW, no BREW NOW, so turning to the end never starts the shot; holding the knob on PUSH
    TO BREW fills the row for 1 s and does what BREW NOW did (continue while heating), letting go before the
    end winds it back, and the hold does nothing elsewhere. The list expands across the screen past PUSH TO
    BREW and goes back beside the bubbles on it."""
    assert not screen.probe("expanded")
    screen.controls.right(8)
    screen.wait_for_focus("Saved")
    assert screen.probe("expanded")
    time.sleep(2.5)
    assert sent(screen) == []
    screen.controls.hold(1.4)
    assert sent(screen) == []
    screen.controls.left(5)
    screen.wait_for_focus("Push to brew")
    assert not screen.probe("expanded")
    screen.wait_for_text("Hold to brew now")
    screen.controls.hold(0.5)
    wait_for(lambda: screen.probe("holdProgress") == 0, 2, "the fill wound back")
    assert sent(screen) == []
    screen.controls.hold(1.4)
    wait_for(lambda: sent(screen) == ["continue"], 2, "continue from the hold")


def test_profile_adjust_starts_the_shot_with_the_changed_values(screen, adjusting):
    """Protects: a value changed in place (a push to edit, the knob to step, a push to set), marked unsaved,
    nothing sent while it changes; the hold then aborts the running profile and loads it with the new
    value (the load itself waits for idle and is dropped here, as it would start an emulated shot)."""
    screen.controls.right(4)
    screen.wait_for_focus("Pressure cap")
    screen.controls.push()
    wait_for(lambda: screen.probe("editing"), 2, "editing")
    screen.controls.right(5)
    wait_for(lambda: "Pressure cap 9.5 bar" in screen.probe("adjustRows"), 2, "9.5 bar")
    screen.controls.push()
    wait_for(lambda: not screen.probe("editing"), 2, "editing set")
    assert screen.probe("adjustRows")[-1] == "Save"
    assert sent(screen) == []
    screen.controls.left(3)
    screen.wait_for_focus("Push to brew")
    screen.controls.hold(1.4)
    wait_for(lambda: sent(screen) == ["abort"], 2, "the abort")
    assert screen.probe("restarting")
    pending = screen.probe("pendingProfile")
    assert pending["temperature"] == 92
    assert [v["value"] for v in pending["variables"]] == [9.5, 2]
    screen.probe("dropRestart")


def test_profile_adjust_applies_a_new_temperature_once_the_knob_rests(screen, adjusting):
    """Protects: a new temperature goes to the machine without waiting for the shot: the abort and reload
    once the knob has rested on it for 1.2 s."""
    screen.controls.right(2)
    screen.wait_for_focus("Temperature")
    screen.controls.push()
    screen.controls.right(2)
    wait_for(lambda: "Temperature 93.0 °C" in screen.probe("adjustRows"), 2, "93 °C")
    time.sleep(0.6)
    assert sent(screen) == []
    wait_for(lambda: sent(screen) == ["abort"], 2, "the abort")
    assert screen.probe("pendingProfile")["temperature"] == 93
    screen.probe("dropRestart")


# ---- MyChanges: profile_adjust, after a shot


def test_profile_adjust_lays_the_values_over_the_graph(screen, machine, backend):
    """Protects: MyChanges profile_adjust: holding the knob on the shot's graph opens the profile's values
    under the shot's weight and time (the full scale's hold: let go early and it drops away), changed in
    place (a push to edit, the knob to step, a push to set) and marked yellow, SAVE never reading SAVED;
    another hold goes back to the graph and drops the change. The profile is ADJUST_PROFILE, planted as the home's and the last loaded one, and the graph shows
    a recorded shot."""
    _, before = backend.get("/api/v1/settings/")
    if "profile_adjust" not in before:
        pytest.skip("this backend has no profile_adjust setting")
    backend.post("/api/v1/settings/", {"profile_adjust": True})
    local = js(screen, "JSON.stringify(Profiles.localProfile)")
    try:
        wait_for(lambda: js(screen, "String(BackendSettings.value('profile_adjust', false))") == "true", 5,
                 "the Dial to read profile_adjust")
        machine.status(name="remove cup", extracting=True, sensors={"w": 48, "t": 90})
        screen.wait_for_route("brewComplete")
        machine.status(name="purge", extracting=False, sensors={"w": 48, "t": 90})
        # Planted once the status change refetched the last profile.
        time.sleep(1.0)
        js(screen, f"Profiles.lastProfile = {{ load_time: 0, profile: {json.dumps(ADJUST_PROFILE)} }}; "
                   f"Profiles.localProfile = {json.dumps(ADJUST_PROFILE)}; 'ok'")
        time.sleep(0.5)
        wait_for(lambda: js(screen, f"{_FIND_GRAPH} ? !{_FIND_GRAPH}.loading : false") == "true", 15,
                 "the graph's own query")
        shot = a_recorded_shot()
        js(screen, f"({_FIND_GRAPH}.shot = JSON.parse({json.dumps(json.dumps(shot))}), 'set')")
        wait_for(lambda: screen.probe("graphShown"), 5, "the graph with the shot")

        # Let go before the pull ends: nothing opens, and the let-go is not a push.
        screen.controls.hold(0.6)
        assert not screen.probe("adjustOpen") and not screen.probe("holding")
        assert screen.route() == "brewComplete"

        screen.controls.hold(1.3)
        wait_for(lambda: screen.probe("adjustOpen"), 2, "the values open")
        assert screen.probe("adjustRows") == ["Back"] + ADJUST_ROWS[2:-1] + ["Save"]
        screen.wait_for_focus("Temperature")
        screen.wait_for_text("48.0 g in 30.1 s")

        screen.controls.right()
        screen.wait_for_focus("Output")
        screen.controls.push()
        wait_for(lambda: screen.probe("adjustEditing"), 2, "editing")
        screen.controls.right(2)
        wait_for(lambda: "Output 39.0 g" in screen.probe("adjustRows"), 2, "39 g")
        screen.controls.push()
        wait_for(lambda: not screen.probe("adjustEditing"), 2, "editing set")
        assert screen.probe("adjustRows")[-1] == "Save"
        assert sent(screen) == []

        screen.controls.hold(1.3)
        wait_for(lambda: not screen.probe("adjustOpen"), 2, "back to the graph")
        assert screen.route() == "brewComplete"
        # Closed without saving: the change made here is gone.
        assert "Output 38.0 g" in screen.probe("adjustRows")
    finally:
        js(screen, f"Profiles.localProfile = {local}; 'ok'")
        backend.post("/api/v1/settings/", {"profile_adjust": before["profile_adjust"]})


# ---- barometer


def test_the_barometer_reads_the_running_shot(screen, machine):
    """Protects: the shot's live readout (Barometer.tsx).

    Limit: pressure in large with its needle (0..21 bar over 300°, rounded degrees), time, flow, weight,
    gravimetric flow (one decimal, ".0" padded) and the stage's name with its first letter capitalized.
    """
    machine.status(name="Infusion", extracting=True, profile_time=12345,
                   sensors={"p": 8.73, "f": 2.15, "w": 18.4, "g": 1.92, "t": 90})
    screen.wait_for_route("barometer")
    for text in ["Pressure", "8.7", "bar", "Time", "12.3", "sec", "Flow", "2.2", "ml/s", "Weight", "18.4",
                 "gr", "Grav. Flow", "1.9", "g/s", "Infusion"]:
        assert text in screen.texts(), (text, screen.texts())
    assert screen.probe("needleDeg") == round(120 + 8.73 / 21 * 300)
    machine.stats(name="Infusion", extracting=True, sensors={"p": 0, "f": 0, "w": 3, "g": 0, "t": 90})
    wait_for(lambda: screen.probe("needleDeg") == 120, 2, "the needle at 0")
    assert "0.0" in screen.texts() and "3.0" in screen.texts()
    machine.stats(name="Infusion", extracting=True, sensors={"p": 30, "f": 0, "w": 3, "g": 0, "t": 90})
    wait_for(lambda: screen.probe("needleDeg") == 420, 2, "the needle clamped at 21")
    machine.status(name="retracting", extracting=True)
    screen.wait_for_text("Retracting")


# Finds the Barometer on the route shown (TestServer's eval scope: `router`).
_FIND_BAROMETER = ("(function(){ function find(it) { if (!it) return null;"
                   " if (it.hasOwnProperty('ghostSamples') && it.hasOwnProperty('needleDeg')) return it;"
                   " const k = it.children; for (let i = 0; i < k.length; i++) { const f = find(k[i]); if (f) return f }"
                   " return null } return find(router.current) })()")


def test_the_ghost_rides_along_on_the_barometer(screen, machine, backend):
    """Protects: MyChanges Profile Features (profile_adjust): the last shot of the profile on the gauge, a faint needle at its
    pressure at the same profile time and the cup's weight against its weight then; past its end, its
    weight and time. The last shot is a recorded one, planted once the gauge's own history query is done."""
    _, before = backend.get("/api/v1/settings/")
    if "profile_adjust" not in before:
        pytest.skip("this backend has no profile_adjust setting")
    backend.post("/api/v1/settings/", {"profile_adjust": True})
    try:
        wait_for(lambda: js(screen, "String(BackendSettings.value('profile_adjust', false))") == "true", 5,
                 "the Dial to read profile_adjust")
        machine.status(name="Infusion", extracting=True, profile_time=0,
                       sensors={"p": 0, "f": 0, "w": 0, "g": 0, "t": 90})
        screen.wait_for_route("barometer")
        time.sleep(1.5)
        # Every 250 ms from 53 ms: 0.2 bar and 0.4 g more each, the pressure up to 9 bar; 120 samples.
        shot = a_recorded_shot()
        js(screen, f"{_FIND_BAROMETER}.ghostSamples = {json.dumps(shot['data'])}; 'ok'")
        wait_for(lambda: screen.probe("ghostShown"), 2, "the ghost")

        # Sample 40: 8.0 bar and 16.0 g.
        machine.stats(name="Infusion", extracting=True, profile_time=53 + 40 * 250,
                      sensors={"p": 8.5, "f": 2, "w": 17.4, "g": 1, "t": 90})
        wait_for(lambda: screen.probe("ghostLine") == "+1.4 g vs last shot", 2, "the weight against the ghost")
        assert screen.probe("ghostDeg") == round(120 + 8.0 / 21 * 300)
        screen.wait_for_text("+1.4 g vs last shot")
        machine.stats(name="Infusion", extracting=True, profile_time=53 + 40 * 250,
                      sensors={"p": 8.5, "f": 2, "w": 15.0, "g": 1, "t": 90})
        wait_for(lambda: screen.probe("ghostLine") == "-1.0 g vs last shot", 2, "behind the ghost")

        # Past its end (sample 120: 48.0 g at 30.053 s).
        machine.stats(name="Infusion", extracting=True, profile_time=40000,
                      sensors={"p": 9, "f": 2, "w": 50, "g": 1, "t": 90})
        wait_for(lambda: screen.probe("ghostLine") == "Last shot: 48.0 g in 30.1 s", 2, "the ghost's end")
    finally:
        backend.post("/api/v1/settings/", {"profile_adjust": before["profile_adjust"]})


def test_the_shot_graph_draws_the_shot_before_under_this_one(screen):
    """Protects: MyChanges Profile Features (profile_adjust) on the graph: the shot before, faint, under the shot shown."""
    shot = a_recorded_shot()
    show_shot_on_the_graph(screen, shot)
    assert not screen.probe("ghostCurves")
    ghost = a_recorded_shot(n=100, weight=lambda i: round(i * 0.5, 1))
    answer = screen.c.call({"cmd": "eval", "js": f"({_FIND_GRAPH}.ghostShot = JSON.parse({json.dumps(json.dumps(ghost))}), 'set')"})
    assert answer["value"] == "set", answer
    wait_for(lambda: screen.probe("ghostCurves"), 2, "the ghost's curves")
    screen.controls.push()
    screen.wait_for_route("profileHome")


def test_a_double_push_on_the_barometer_finishes_a_stage_and_aborts_the_retract(screen, machine):
    """Protects: ending a shot early without losing it (brewDoubleClick.ts): "finish" inside a profile
    stage, only on the barometer; "abort" during the machine's own stages."""
    machine.status(name="Infusion", extracting=True, sensors={"p": 9, "t": 90})
    screen.wait_for_route("barometer")
    screen.controls.double_push()
    assert sent(screen) == ["finish"]
    machine.status(name="retracting", extracting=True)
    screen.controls.double_push()
    assert sent(screen) == ["finish", "abort"]
    machine.status(name="Infusion", extracting=False)
    screen.controls.double_push()
    assert sent(screen)[-1] == "abort"


def test_the_barometer_goes_home_when_the_machine_is_idle(screen, machine):
    """Protects: the shot screens never strand the user: idle (and no notification) is home."""
    machine.status(name="Infusion", extracting=True, sensors={"p": 9, "t": 90})
    screen.wait_for_route("barometer")
    machine.idle()
    screen.wait_for_route("profileHome")


def manual_brew(screen, machine, control, target, **extra):
    """A manual brew: the loaded profile carries manual: true (set once the status change refetched it)."""
    status = dict(name=f"Manual {control}", extracting=True, profile="Manual mode",
                  sensors={"p": 6.1, "f": 1.9, "w": 10.2, "g": 1.2, "t": 90},
                  setpoints={"active": control, control: target}, **extra)
    machine.status(**status)
    time.sleep(1.0)
    js(screen, "Profiles.lastProfile = { load_time: 0, profile: { id: 'manual', name: 'Manual mode', manual: true } }")
    machine.stats(**status)
    return status


def test_a_manual_brew_shows_its_target_and_a_trail_while_it_moves(screen, machine):
    """Protects: the manual brew target (useManualTarget, TargetTick, manualTarget.ts).

    Limit: the tick follows the streamed setpoint in tenths (0..12 bar), "Target x.x bar" under the value;
    a trail follows it while it changes and retracts 400 ms after the last change.
    """
    status = manual_brew(screen, machine, "pressure", 6.0)
    screen.wait_for_route("barometer")
    wait_for(lambda: screen.probe("targetShown"), 3, "the target tick")
    assert screen.probe("targetTenths") == 60
    screen.wait_for_text("Target 6.0 bar")
    assert not screen.probe("trail")
    trail_seen = False
    for i in range(1, 9):
        machine.stats(**{**status, "setpoints": {"active": "pressure", "pressure": 6.0 + 0.3 * i}})
        trail_seen = trail_seen or screen.probe("trail")
        time.sleep(0.1)
    assert trail_seen, "no trail while the target moved"
    assert screen.probe("targetTenths") == 84
    screen.wait_for_text("Target 8.4 bar")
    wait_for(lambda: not screen.probe("trail"), 2, "the trail to retract")
    # Out of range: clamped to 12 bar.
    machine.stats(**{**status, "setpoints": {"active": "pressure", "pressure": 15}})
    wait_for(lambda: screen.probe("targetTenths") == 120, 2, "the target clamped")


def test_the_flow_stage_of_a_manual_brew_turns_the_ring_into_flow(screen, machine):
    """Protects: the flow stage: the needle reads flow (ml/s), the second cell the pressure."""
    manual_brew(screen, machine, "flow", 3.0)
    screen.wait_for_route("barometer")
    wait_for(lambda: screen.probe("flowRing"), 3, "the flow ring")
    texts = screen.texts()
    assert texts.index("Flow") < texts.index("Pressure"), texts
    assert screen.probe("ringValue") == "1.9"
    assert screen.probe("targetTenths") == 30
    screen.wait_for_text("Target 3.0 ml/s")


# ---- purge


def test_the_purge_screen_follows_the_piston(screen, machine):
    """Protects: the purge and raise screens (PurgeScreen, PurgePiston): pressure and flow, the piston at
    m_pos (0..74 mm over 60 frames), "Purging" / "Raising"; home when idle; a double push aborts."""
    machine.sensors(m_pos=37)
    machine.status(name="purge", state="purge", sensors={"p": 0.4, "f": 12.78, "t": 30})
    screen.wait_for_route("manual-purge")
    assert "0.4" in screen.texts() and "12.8" in screen.texts(), screen.texts()
    screen.wait_for_text("Purging")
    wait_for(lambda: abs(screen.probe("pistonFrame") - 30) < 0.01, 2, "the piston at 37 mm")
    machine.sensors(m_pos=74)
    wait_for(lambda: abs(screen.probe("pistonFrame") - 60) < 0.01, 2, "the piston at the end")
    screen.controls.double_push()
    assert sent(screen) == ["abort"]
    machine.idle()
    screen.wait_for_route("profileHome")

    machine.status(name="home", state="home", sensors={"p": 0, "f": 0, "t": 30})
    screen.wait_for_route("manual-purge")
    screen.wait_for_text("Raising")
    assert screen.probe("blinkRaised")


def test_a_raise_shows_the_piston_where_it_is_from_the_start(screen, machine):
    """Protects: the raise and purge piston starts at the piston's position (at the bottom, 76.5 mm on an
    idle machine), never at the top it slid down from."""
    machine.sensors(m_pos=76.5)
    machine.status(name="home", state="home", sensors={"p": 0, "f": 0, "t": 30})
    screen.wait_for_route("manual-purge")
    frames = []
    for _ in range(10):
        frames.append(screen.probe("pistonFrame"))
        time.sleep(0.05)
    assert frames == [60] * 10, frames
    machine.idle()
    screen.wait_for_route("profileHome")


def test_the_piston_moves_on_between_readings(screen, machine):
    """Protects: readings 0.8 mm apart every 130 ms (a raise on a machine) move the piston continuously,
    never back, and it ends on the last reading."""
    machine.sensors(m_pos=74)
    machine.status(name="home", state="home", sensors={"p": 0, "f": 0, "t": 30})
    screen.wait_for_route("manual-purge")
    seen, position, readings = [], 74.0, 0
    next_reading = time.monotonic()
    end = next_reading + 2.6
    while time.monotonic() < end:
        if time.monotonic() >= next_reading and position > 60:
            position = round(position - 0.8, 2)
            machine.sensors(m_pos=position)
            readings += 1
            next_reading += 0.13
        seen.append(screen.probe("pistonFrame"))
    wait_for(lambda: abs(screen.probe("pistonFrame") - position / 74 * 60) < 0.01, 2, "the last reading")
    back = [(i, a, b) for i, (a, b) in enumerate(zip(seen, seen[1:])) if b > a + 1e-6]
    assert not back, f"the piston went back up (probe, frame, next frame): {back[:5]}"
    distinct = len({round(v, 4) for v in seen})
    assert distinct > 2 * readings, f"{distinct} positions shown for {readings} readings"
    machine.idle()
    screen.wait_for_route("profileHome")


@pytest.mark.parametrize("entry", ["raise", "purge"])
def test_the_push_that_picks_raise_or_purge_never_reaches_the_home(screen, machine, entry):
    """Protects: raise and purge act on the push's press and close the quick settings; that press never
    reaches the home under them (React handlers hear only the gestures after they come on): the card is not
    selected and the "Hold to start" ring does not fill, however long the push is held."""
    selected = screen.probe("cardSelected")
    screen.controls.context()
    screen.focus(entry)
    screen.controls._button("ENCODER_PRESSED")
    try:
        screen.wait_for_bubble_closed()
        time.sleep(0.5)
        assert screen.route() == "profileHome"
        assert screen.probe("pressingDown") is False
        assert screen.probe("cardSelected") == selected
    finally:
        screen.controls._button("ENCODER_RELEASED")
        screen.controls._button("ENCODER_PUSH")
    # The emulated machine raised or purged meanwhile: let it finish before the next test.
    machine.resume()
    time.sleep(0.5)
    wait_for(lambda: machine_status(screen) == "idle", 40, f"the machine idle after the {entry}")
    screen.wait_for_home()


# ---- brew complete


def test_brew_complete_shows_the_weight_and_answers_click_to_purge(screen, machine):
    """Protects: Brew complete before the purge: the weight, "Remove cup" / "Push to purge", the brew
    time; a push answers "click to purge"; without a scale "Scale not connected"."""
    machine.status(name="Infusion", extracting=True, sensors={"p": 9, "t": 90})
    machine.status(name="remove cup", extracting=True, profile_time=41000, sensors={"w": 36.24, "t": 90})
    screen.wait_for_route("brewComplete")
    for text in ["36.2", "g", "REMOVE CUP", "BREW TIME", "0:41"]:
        assert text in screen.texts(), (text, screen.texts())
    machine.status(name="click to purge", extracting=True, profile_time=41000, sensors={"w": 36.24, "t": 90})
    screen.wait_for_text("Push to purge")
    screen.controls.push()
    assert sent(screen) == ["continue"]
    js(screen, "Backend.onStatus(Object.assign({}, Stats.status, { sensors: { p: 0, f: 0, w: NaN, t: 90, g: 0 } })); 'ok'")
    screen.wait_for_text("Scale not connected")


def test_brew_complete_goes_home_at_idle_unless_the_knob_turned(screen, machine):
    """Protects: Brew complete leaves by itself at idle; turning the knob keeps it for reading, until a
    push."""
    machine.status(name="remove cup", extracting=True, sensors={"w": 30, "t": 90})
    screen.wait_for_route("brewComplete")
    machine.idle()
    screen.wait_for_route("profileHome")

    machine.status(name="remove cup", extracting=True, sensors={"w": 30, "t": 90})
    screen.wait_for_route("brewComplete")
    screen.controls.right()
    assert screen.probe("keepGraph")
    machine.idle()
    time.sleep(1.5)
    assert screen.route() == "brewComplete"
    screen.controls.push()
    screen.wait_for_route("profileHome")


# ---- heating timeout


def test_the_heating_timeout_is_set_on_its_gauge(screen, backend):
    """Protects: Pre/Post-heat (HeatTimeoutAfterShot): 0..10 minutes, saved with a push, back to the brew
    settings menu; fast turns each count (test_dial_input)."""
    _, settings = backend.get("/api/v1/settings/")
    before = settings["heating_timeout"]
    try:
        screen.wait_for_home()
        screen.c.call({"cmd": "screen", "name": "heat_timeout_after_shot"})
        screen.wait_for_route("heat_timeout_after_shot")
        assert screen.probe("heatingTimeout") == (before or 10)
        assert "MIN" in [t.upper() for t in screen.texts()] and "Time" in screen.texts()
        for _ in range(12):
            screen.c.call({"cmd": "button", "type": "ENCODER_COUNTERCLOCKWISE", "t": 20})
        time.sleep(0.5)
        assert screen.probe("heatingTimeout") == 0, "fast turns were lost"
        screen.controls.right(4)
        assert screen.probe("heatingTimeout") == 4
        screen.controls.push()
        screen.wait_for_route("profileHome")
        screen.wait_for_bubble("brewSettings")
        wait_for(lambda: backend.get("/api/v1/settings/")[1]["heating_timeout"] == 4, 5, "the setting saved")
        screen.controls.context()
    finally:
        backend.post("/api/v1/settings/", {"heating_timeout": before})


# ---------------------------------------------------------------------------------------------------------
# Shots the emulated backend brews (about 130 s each)


def start_from_home(screen, profile):
    """Hold the knob on the profile's card (home hold-to-start)."""
    screen.wait_for_home()
    screen.wait_for_cards([profile["name"]])
    screen.go_to_card(profile["name"])
    screen.controls.hold(2.2)
    screen.wait_for_any_route(["heating", "manual-purge", "barometer"], timeout_s=15)


@pytest.fixture
def shot_profile(backend):
    profile = a_profile(backend)
    yield profile
    backend.request("DELETE", f"/api/v1/profile/delete/{profile['id']}")


def test_an_espresso_brewed_from_the_dial_reaches_the_history(screen, backend, shot_profile):
    """Protects: the whole espresso at the machine (test_dial_espresso espresso-complete).

    Limit: the Dial follows the status to its screens (heating, barometer, Brew complete, home) and the
    shot is recorded for the profile held on the home.
    """
    start_from_home(screen, shot_profile)
    screen.wait_for_route("barometer", timeout_s=30)
    screen.wait_for_route("brewComplete", timeout_s=120)
    screen.wait_for_route("profileHome", timeout_s=120)
    seen = routes(screen)
    assert in_order(seen, ["profileHome", "barometer", "brewComplete", "profileHome"]), seen
    _, shot = backend.get("/api/v1/history/last")
    assert shot["profile"]["id"] == shot_profile["id"]


def test_the_shot_graph_stays_while_you_look_at_it_and_a_push_puts_it_away(screen, backend, shot_profile):
    """Protects: looking back at how the shot went (test_dial_espresso).

    Limit: Brew complete shows the shot's graph from the purge on; turning moves through the shot and
    keeps the graph when the machine is idle again; a push puts it away. Then the same shot is the
    quick settings' "Last shot".
    """
    start_from_home(screen, shot_profile)
    screen.wait_for_route("brewComplete", timeout_s=150)
    wait_for(lambda: machine_status(screen) == "purge", 60, "the purge")
    wait_for(lambda: screen.probe("graphShown") and screen.probe("graphCurves") >= 2, 15, "the shot's graph")
    before = screen.probe("selection")
    screen.controls.right(3)
    assert screen.probe("selection") != before, "turning the knob did not move through the shot"

    wait_for(lambda: machine_status(screen) == "idle", 120, "the machine idle after the purge")
    time.sleep(5)
    assert screen.route() == "brewComplete" and screen.probe("graphShown"), "the graph left while being read"
    screen.controls.push()
    screen.wait_for_home()

    # The last shot from the quick settings: the same graph, and a push goes home.
    screen.controls.context()
    screen.select("Last shot")
    screen.wait_for_route("shot_history")
    wait_for(lambda: screen.probe("graphShown"), 15, "the last shot's graph")
    step = screen.probe("selectedIndex")
    screen.controls.right(2)
    assert screen.probe("selectedIndex") > step
    screen.controls.push()
    screen.wait_for_route("profileHome")


# The graph's value labels, in ShotGraph's order (dataTypes: flow, pressure, weight; one decimal each).
GRAPH_KEYS = ["flow", "pressure", "weight"]

# Finds the ShotGraph on the route shown, through the test port's eval (TestServer's scope: `router`).
_FIND_GRAPH = ("(function(){ function find(it) { if (!it) return null;"
               " if (it.hasOwnProperty('labelValues') && it.hasOwnProperty('samples')) return it;"
               " const k = it.children; for (let i = 0; i < k.length; i++) { const f = find(k[i]); if (f) return f }"
               " return null } return find(router.current) })()")


def show_shot_on_the_graph(screen, shot):
    """The last shot screen with `shot` as the graph's shot (once its own query has answered)."""
    screen.c.call({"cmd": "screen", "name": "shot_history"})
    screen.wait_for_route("shot_history")
    wait_for(lambda: screen.c.call({"cmd": "eval", "js": f"{_FIND_GRAPH} ? !{_FIND_GRAPH}.loading : false"})["value"] == "true",
             15, "the graph's own query")
    answer = screen.c.call({"cmd": "eval", "js": f"({_FIND_GRAPH}.shot = JSON.parse({json.dumps(json.dumps(shot))}), 'set')"})
    assert answer["value"] == "set", answer
    wait_for(lambda: screen.probe("graphShown"), 5, "the graph with the shot")


def expected_selection(point) -> str:
    """What the graph should read at `point`: the time in s, then flow, pressure and weight, a value the
    backend does not have (its "NaN") reading 0.0."""
    def value(key):
        v = point["shot"].get(key)
        try:
            v = float(v)
        except (TypeError, ValueError):
            return "0.0"
        return "0.0" if math.isnan(v) or math.isinf(v) else f"{v:.1f}"
    return " ".join([f"{point['time'] / 1000:.1f}"] + [value(k) for k in GRAPH_KEYS])


def scrub_and_compare(screen, shot, detents=(0, 3, 7, 12, 25, 60)):
    """Turns right through the graph and checks the readout against the shot's own data at every stop."""
    data = shot["data"]
    step = round(max(0, len(data) - 1) / 50)
    turned = 0
    for target in detents:
        screen.controls.right(target - turned)
        turned = target
        index = min(target * step, len(data) - 1)
        wait_for(lambda: screen.probe("selectedIndex") == index, 5, f"the cursor at sample {index}")
        assert screen.probe("selection") == expected_selection(data[index]), (index, data[index]["shot"])
    return turned


def a_recorded_shot(n=121, weight=lambda i: round(i * 0.4, 1)) -> dict:
    """A shot as the machine's history holds it (POST /history with dump_data), every 250 ms."""
    data = []
    for i in range(n):
        data.append({"shot": {"pressure": round(min(9.0, i * 0.2), 1), "flow": round(2.0 + (i % 17) * 0.3, 1),
                              "weight": weight(i), "gravimetric_flow": 0.0,
                              "setpoints": {"active": "pressure", "pressure": 9.0}},
                     "time": 53 + i * 250, "profile_time": 53 + i * 250, "status": "Infusion"})
    return {"id": str(uuid.uuid4()), "name": "Graph test", "time": time.time(), "data": data,
            "profile": {"id": str(uuid.uuid4()), "name": "Graph test"}}


def test_scrubbing_the_shot_graph_reads_the_shot_at_the_cursor(screen, backend):
    """Protects: reading how the shot went: turning moves the cursor through the shot and the flow, pressure
    and weight under it are the shot's own values at that time (ShotGraphScreen: selectedPoint.shot[key]).
    The graph shows one of the emulated backend's own shots, as POST /history with dump_data returns it."""
    status, body = backend.post("/api/v1/history", {"max_results": 1, "dump_data": True})
    if status != 200 or not body.get("history"):
        pytest.skip("the backend has no shot yet")
    shot = body["history"][0]
    show_shot_on_the_graph(screen, shot)
    assert screen.probe("selectedIndex") == 0
    assert screen.probe("selection") == expected_selection(shot["data"][0])
    scrub_and_compare(screen, shot)
    screen.controls.push()
    screen.wait_for_route("profileHome")


def test_a_reading_the_shot_lacks_reads_zero_and_the_others_still_follow(screen):
    """Protects: the graph of a shot made without a scale (Alu, 10.10.0.130): the machine writes the missing
    weight as the string "NaN"; the labels froze at 0 while the cursor moved (a TypeError in the readout).
    Now the weight reads 0.0 (React's `|| 0.0`) and flow and pressure follow the cursor."""
    shot = a_recorded_shot(weight=lambda i: "NaN")
    show_shot_on_the_graph(screen, shot)
    assert screen.probe("selection") == expected_selection(shot["data"][0])
    scrub_and_compare(screen, shot)
    # The end of the shot: the last sample, and the end weight above the plot reads 0.0 too.
    screen.controls.right(30)
    last = shot["data"][-1]
    wait_for(lambda: screen.probe("selectedIndex") == len(shot["data"]) - 1, 5, "the cursor at the end")
    assert screen.probe("selection") == expected_selection(last)
    assert "0.0" in screen.texts()
    screen.controls.push()
    screen.wait_for_route("profileHome")


def test_the_graph_follows_a_recorded_shot_with_every_reading(screen):
    """Protects: the same readout on a shot with a scale: every value is the sample's own at the cursor."""
    shot = a_recorded_shot()
    show_shot_on_the_graph(screen, shot)
    scrub_and_compare(screen, shot)
    screen.controls.push()
    screen.wait_for_route("profileHome")


def test_aborting_the_retract_raises_the_piston_and_returns_home(screen, backend, shot_profile):
    """Protects: a double push during the retract aborts (end_profile: the machine homes the piston); the
    Dial shows the raise and comes back home. Inside the profile's stage it finishes (the emulation
    ignores "finish": the shot goes on)."""
    start_from_home(screen, shot_profile)
    wait_for(lambda: machine_status(screen) == "Infusion", 60, "the Infusion stage")
    screen.wait_for_route("barometer")
    screen.controls.double_push()
    assert sent(screen) == ["finish"]
    assert machine_status(screen) == "Infusion", "the shot did not go on after finish"
    wait_for(lambda: machine_status(screen) == "retracting", 90, "the retract")
    screen.controls.double_push()
    # The abort makes the backend home the piston (only then does the emulation play "home"): the raise
    # follows at once, so the barometer (and its probe) may be gone already.
    screen.wait_for_route("manual-purge", timeout_s=15)
    seen = routes(screen)
    last_barometer = len(seen) - 1 - seen[::-1].index("barometer")
    assert seen[last_barometer:][:2] == ["barometer", "manual-purge"], seen
    screen.wait_for_route("profileHome", timeout_s=60)


# ---- scale_vessel_subtract: the small scale for a vessel on the heating screen

# The scale overlay, mounted once over everything (TestServer's eval scope: `root`).
_SCALE = ("(function(){ for (let i = 0; i < root.children.length; i++) { const c = root.children[i];"
          " if (c.item && typeof c.item.scaleProbe === 'function') return c.item } return null })()")


def scale_probe(screen):
    return json.loads(js(screen, f"JSON.stringify({_SCALE}.scaleProbe())"))


def save_dial_settings(screen, backend, change):
    backend.post("/api/v1/settings/", change)
    for key, value in change.items():
        wait_for(lambda: json.loads(js(screen, f"JSON.stringify(BackendSettings.value('{key}', null))")) == value,
                 5, f"the Dial to read {key}")


def test_a_vessel_opens_the_small_scale_while_heating(screen, machine, backend):
    """Protects: with scale_vessel_subtract, a saved vessel on the scale opening the small scale on the
    heating screen (no tare), keeping it open past the usual 10 s, and closing it 5 s after the vessel comes
    off; closed by hand, it stays closed until the vessel has been off. The emulated scale reads about 0 g
    and replaces any reading set here, so a vessel saved at the reading is put on, one 60 g over it is
    taken off."""
    _, before = backend.get("/api/v1/settings/")
    if "scale_vessels" not in before:
        pytest.skip("this backend has no scale_vessels setting")
    reading = float(js(screen, "String(Stats.sensors.w || 0)"))
    cup = {"name": "cup", "weight": max(round(reading, 2) + 0.2, 0.2)}
    jar = {"name": "jar", "weight": round(reading, 2) + 60}
    try:
        save_dial_settings(screen, backend, {"scale_vessels": [jar], "scale_vessel_subtract": True})
        js(screen, f"(function(){{ const s = {_SCALE}; s.closeScale(); s.setScaleState('closed_cold', '');"
                   " s.emittedActions = [] })(); 'ok'")
        machine.status(name="heating", sensors={"t": 70})
        screen.wait_for_route("heating")

        save_dial_settings(screen, backend, {"scale_vessels": [jar, cup]})
        wait_for(lambda: scale_probe(screen)["visibility"] == "small", 3, "the small scale for the cup")
        probe = scale_probe(screen)
        assert probe["autoOpened"] and probe["vessel"] == "cup", probe
        assert probe["actions"] == [], probe  # not tared
        time.sleep(11)
        assert scale_probe(screen)["visibility"] == "small"  # past the small scale's 10 s

        save_dial_settings(screen, backend, {"scale_vessels": [jar]})
        time.sleep(3)
        assert scale_probe(screen)["visibility"] == "small"
        wait_for(lambda: scale_probe(screen)["visibility"] == "closed", 4, "the scale closed 5 s after")

        save_dial_settings(screen, backend, {"scale_vessels": [jar, cup]})
        wait_for(lambda: scale_probe(screen)["visibility"] == "small", 3, "the small scale for the cup again")
        js(screen, f"{_SCALE}.closeScale(); 'ok'")
        wait_for(lambda: scale_probe(screen)["visibility"] == "closed", 2, "the scale closed by hand")
        time.sleep(1.5)
        assert scale_probe(screen)["visibility"] == "closed"  # the cup is still on

        save_dial_settings(screen, backend, {"scale_vessel_subtract": False, "scale_vessels": [jar]})
        save_dial_settings(screen, backend, {"scale_vessels": [jar, cup]})
        time.sleep(1.5)
        assert scale_probe(screen)["visibility"] == "closed"  # off without scale_vessel_subtract
    finally:
        backend.post("/api/v1/settings/", {k: before[k] for k in ("scale_vessel_subtract", "scale_vessels")})
        js(screen, f"{_SCALE}.closeScale(); 'ok'")
        machine.idle()
