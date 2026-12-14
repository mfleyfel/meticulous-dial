.pragma library
// MyChanges: a profile's values changed in place, on the heating screen (heating_adjust) and after a shot
// (after_shot_adjust). A row is keyed "temperature", "final_weight" or "var:<variable key>"; `values` maps a
// key to the value chosen, and a key that is missing keeps the profile's.

// The steps and limits of Edit profile (SettingNumerical).
var TYPES = {
    temperature: { interval: 0.5, unit: "°C", min: 0, max: 99 },
    output: { interval: 0.5, unit: "g", min: 0, max: 100 },
    pressure: { interval: 0.1, unit: "bar", min: 0, max: 13 },
    flow: { interval: 0.1, unit: "ml/s", min: 0, max: 12 },
    weight: { interval: 0.1, unit: "g", min: 0, max: 2000 },
    time: { interval: 0.1, unit: "s", min: 0, max: 180 },
    power: { interval: 1, unit: "%", min: -99, max: 100 },
    piston_position: { interval: 1, unit: "%", min: 0, max: 100 }
}

// The values a profile can change in place: its temperature, its output and its numerical variables.
function valueRows(profile) {
    if (!profile || profile.manual === true) return []
    const rows = [
        { key: "temperature", label: "Temperature", type: "temperature", value: Number(profile.temperature) },
        { key: "final_weight", label: "Output", type: "output", value: Number(profile.final_weight) }
    ]
    for (const variable of profile.variables || []) {
        if (typeof variable.value !== "number" || !TYPES[variable.type]) continue
        rows.push({ key: "var:" + variable.key, label: variable.name, type: variable.type, value: variable.value })
    }
    return rows.filter(r => isFinite(r.value))
}

function valueOf(values, row) {
    return values[row.key] !== undefined ? values[row.key] : row.value
}

function format(value, type) {
    const config = TYPES[type]
    const digits = config.interval < 1 ? 1 : 0
    return value.toFixed(digits) + " " + config.unit
}

// Whether any value chosen differs from the stored profile's.
function unsaved(profile, values, saved) {
    const before = valueRows(saved)
    return valueRows(profile).some(r => {
        const stored = before.find(s => s.key === r.key)
        return !stored || stored.value !== valueOf(values, r)
    })
}

// The list's rows: `head` (the options above the values), the values marked against the stored profile,
// then SAVE (or SAVED) when there are any.
function menuRows(head, profile, values, saved) {
    const rows = head.slice()
    const before = valueRows(saved)
    const current = valueRows(profile)
    for (const r of current) {
        const value = valueOf(values, r)
        const stored = before.find(s => s.key === r.key)
        rows.push({ key: r.key, kind: "value", label: r.label, value: format(value, r.type),
                    changed: !stored || stored.value !== value })
    }
    if (current.length) {
        const changed = unsaved(profile, values, saved)
        rows.push({ key: "save", kind: "save", label: changed ? "Save" : "Saved", changed: changed })
    }
    return rows
}

// The values with the row keyed `key` stepped by its type's interval, or null at the end of its range.
function step(profile, values, key, direction) {
    const row = valueRows(profile).find(r => r.key === key)
    if (!row) return null
    const config = TYPES[row.type]
    const next = Math.round((valueOf(values, row) + direction * config.interval) * 100) / 100
    if ((direction > 0 && next > config.max) || (direction < 0 && next < config.min)) return null
    const changed = Object.assign({}, values)
    changed[key] = next
    return changed
}

// A copy of the profile with the values chosen, without the Dial's own marks.
function withValues(base, values) {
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
