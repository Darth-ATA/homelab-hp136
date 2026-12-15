# Learnings — Home Assistant Automations (Washing Machine)

## Deployment

- The script `scripts/deploy-ha-config.sh` expects **relative filenames** (`automations.yaml`), **not absolute paths**. Passing absolute paths makes `resolve_files` fail to find the files and exit with "No valid files to deploy".
- You cannot have **two `input_select:` blocks** at the same level in `configuration.yaml`. YAML merges duplicate keys and the second overwrites the first; all `input_select` entries must live in a single block.

## Testing the templates

`make ha-test` (or `./scripts/test-ha-templates.sh`) runs `scripts/test-ha-templates.py` **inside the
Home Assistant container**, because it imports `homeassistant.helpers.template` and renders with the
real engine: a stubbed state machine, a stubbed clock, and fake prices. Only the data is fake.

That is deliberate. Two bugs shipped because the "test" was a fixture that did not reproduce
production: the UTC offset bug below, and the `'unknown'` timestamp below. Both are now pinned by the
suite, and the suite is validated by reintroducing them:

```bash
# mutate a copy and watch the tests fail -- this is how the harness earns trust
cp /config/configuration.yaml /tmp/mutex-bug.yaml   # then drop `as_local` from the mutex
python3 - /tmp/mutex-bug.yaml      # 4 failures: picks 15 instead of 16, inside the washer's window
```

Three things the harness gets right on purpose:

- It sets `dt_util.set_default_time_zone(Europe/Madrid)` and **fails closed** if the zone is not
  Madrid, because with `UTC` the `as_local` filter is a no-op and the timezone bug becomes invisible.
- Every timestamp fixture is emitted with a `+00:00` offset, the shape production publishes.
- It reads `/config/configuration.yaml` only after the wrapper proves the deployed file matches the
  repository by sha256; a test of a file you are not about to ship is worse than no test.

What it does **not** cover: the automations. `automations.yaml` is not rendered by this harness, so the
five-branch start logic is still verified by reading traces, not by tests.

## HACS / Marketplace

- HACS **does not work on Home Assistant 2026.11 and newer** (verified on 2026.11.2). It has been replaced by the native **Marketplace** integration.
- Community cards such as `custom:button-card` are installed via Settings → Devices & Services → Marketplace.
- Custom components like `claytonjn/hass-circadian_lighting` are available via the native Marketplace (version 2.1.7). Once installed, configure in `configuration.yaml`:
  ```yaml
  circadian_lighting:

  switch:
    - platform: circadian_lighting
      name: "Circadian Lighting - Despacho"
      lights_ct:
        - light.ventilador_de_techo_despacho_main_light
        - light.innr_rb_272_t
  ```
  The `name` and `alias` values are kept in Spanish because they appear in the HA UI for household members; repo code and docs stay in English.

## Skill `homelab-ha-automation`

This skill is mandatory when touching `ha-config/`. Its hard rules:

1. Never assume a Home Assistant automation works just because the YAML is valid.
2. After editing `automations.yaml`/`scripts.yaml`/`configuration.yaml`, run:
   1. Local YAML syntax validation.
   2. Deploy with `./scripts/deploy-ha-config.sh`.
   3. Review `ha core logs` to confirm there are no automation errors or tracebacks.
   4. Check the involved entities in Developer Tools if the change affects a concrete scenario.
3. If you don't have access to the homelab, stop and ask the user before continuing.
4. If there are errors in HA logs, do not consider the task done; fix and re-deploy.

## Washing machine state design

- Before: 5 scattered `input_boolean` helpers with confusing semantics (`lavadora_tendida=ON` meant "pending to hang").
- After: a single `input_select.lavadora_estado` with 5 explicit states (`inactivo`, `esperando_hora_barata`, `lavando`, `terminado_pendiente_tendido`, `tendido`) plus 2 internal PVPC control booleans.
- The "Ya tendí" button only works when the state is `terminado_pendiente_tendido`.
- The reset turns flags off before returning to `inactivo` to prevent the 5-minute reminder from firing again.
- `esperando_hora_barata` exists because `lavando` was lying: when the automation cut the plug to defer the cycle, nothing was running yet. The final action of "Inicio de ciclo" derives the state from a single source of truth instead of guessing per branch:
  `{{ 'esperando_hora_barata' if is_state('input_boolean.lavadora_apagada_por_automatizacion', 'on') else 'lavando' }}`.
  Two ways back to `lavando`: the "Encender" automations set it explicitly when they re-energize the plug, and "Reanudar tras arranque manual" covers a manual re-plug.

## Dishwasher state design

- Follows the same pattern as the washing machine.
- Single `input_select.lavavajillas_estado` with 5 explicit states (`inactivo`, `esperando_hora_barata`, `lavando`, `terminado_pendiente_abrir`, `abierto`) plus 1 internal PVPC control boolean (`lavavajillas_apagada_por_automatizacion`).
- Start scheduling lives in `sensor.lavavajillas_inicio_objetivo` (mode + duration → target hour), not in the automations. See "Start mode design" below.

## Start mode design

- The user picks *when* to run, not *which hour is cheapest*: `input_select.<x>_modo` with `hora_mas_barata`, `listo_por_la_manana`, `manana_00_12`, `tarde_12_24`, `ahora`, `solo_manual`.
- One template sensor per appliance, `sensor.<x>_inicio_objetivo`, translates mode + `input_number.<x>_duracion_min` into a target start timestamp. Automations never compute prices; they compare `now()` against that sensor.
- The chosen block covers the whole cycle (`ceil(minutes/60)` hours), not the single cheapest hour: a 90-minute cycle started at 14:00 pays for 14 and 15.
- `sensor.<x>_fin_estimado` and `binary_sensor.<x>_en_ventana` derive from the start sensor, so "inside the cheap window" has exactly one definition.
- Two automations replace the old tree of `choose` branches: "Inicio de ciclo" decides run-now vs park, and "Encender en hora objetivo" restores the plug. The previous design had four separate sensors, a 2-hour proximity threshold, a "tomorrow" flag and three fallback branches — and the "tomorrow" sensor never looked at tomorrow.
- `sensor.<x>_hora_mas_barata_manana` was a lie: it looped `range(8, 22)` over *today's* `price_%02dh`, so after 22:00 it could not produce a future hour and the flow fell back to 08:00 at an expensive price. Tomorrow's prices are not exposed by `pvpc_next` at all; the new design recomputes at midnight instead of pretending.
- `next_h = now().hour + 1 if now().minute > 0 else now().hour` can reach 24. Every window uses `next_h + n <= 24` as its validity guard, so a window with no room left today returns `unknown` rather than a past hour.
- No known target (no prices, or the window already elapsed) means **run now**. Parking a load with no resume time leaves wet clothes indefinitely, which is worse than an expensive cycle.
- The "Ya lo abrí" button only works when the state is `terminado_pendiente_abrir`.
- The reset turns flags off before returning to `inactivo` to prevent the 5-minute reminder from firing again.
- At end of cycle, the plug (`switch.sonoff_s60zbtpf`) is left **on** so it is accessible for the next load.

## Gotchas found in the field

### `notify.mobile_app_*` rejects a top-level `tag`

The mobile app notify service only accepts `message`, `title`, `target` and `data` (check
`GET /api/services`). Putting `tag` next to `message` fails at runtime with
`Invalid data for call_service: not a valid option at 'tag'` — the YAML is valid and HA loads the
automation without complaint, so it only shows up when the branch actually runs (the night branch
failed at 00:45 and aborted the rest of the script):

```yaml
# Wrong - validates on load, fails on execution
- action: notify.mobile_app_alejandros_iphone
  data:
    message: "..."
    tag: lavadora_inicio

# Right
- action: notify.mobile_app_alejandros_iphone
  data:
    message: "..."
    data:
      tag: lavadora_inicio
```

### `input_select` with `initial:` never restores state

`InputSelect.async_added_to_hass` returns early when `current_option is not None`, and `initial:`
sets it during construction. The state machine therefore resets to the first option on every HA
restart. Removing `initial:` makes it restore the last state via `RestoreEntity`; the first option
is still the default on a clean install. Restarting mid-cycle used to lose `lavando`.

### `automation.trigger` skips conditions by default

In current HA, `skip_condition` on `automation.trigger` defaults to **true**. A manual trigger
(testing, or another automation starting one) runs the actions even when the conditions would
block a real trigger:

```bash
curl -X POST .../api/services/automation/trigger \
  -d '{"entity_id":"automation.lavadora_reanudar_tras_arranque_manual","skip_condition":false}'
```

Use `skip_condition: false` when verifying condition logic, or the test proves nothing.

### `mañana` in templates vs `manana` in entity IDs

The friendly name has `ñ`, but the entity ID is slugified: `sensor.lavadora_hora_mas_barata_manana`.
A template referencing `..._mañana` resolves to `unknown`, `| int(-1)` turns it into `-1`, and the
"fallback to 08:00 when there is no data" branch fires every morning — the washing machine was
being started at 08:00 instead of the cheap hour at 14:00 for exactly this reason. Only an
explicit check of the rendered template exposed it:

```text
states('sensor.lavadora_hora_mas_barata_mañana') -> unknown -> int(-1) -> -1
states('sensor.lavadora_hora_mas_barata_manana') -> 14
```

### `.hour` on a sensor timestamp is UTC, not local

Home Assistant publishes `device_class: timestamp` states with a `+00:00` offset even when the
instance runs in `Europe/Madrid`. `.hour` keeps the offset of the parsed value, while `now().hour`,
`today_at()` and every hour the templates iterate over are **local**:

```text
state                             2026-12-14T13:00:00+00:00
(state | as_datetime).hour        13   <- UTC
(state | as_datetime | as_local).hour  14   <- local, the one to compare
now().hour                        14
```

This broke the washer/dishwasher power mutex: the dishwasher subtracted the washer's window using
hour 13 instead of 14, so it happily scheduled itself on top of the washer (15:00 local, inside the
washer's 14-16 block). It is off by one hour in winter and **two** in summer, which is why it is
worth actually mounting a probe rather than reasoning about it.

Two rules that follow:

- Any hour extracted from a sensor state and compared against `now().hour`, `today_at()` or an
  `input_datetime` hour must go through `as_local`.
- Anything **displayed** from a sensor timestamp (`strftime('%H:%M')` in a notification) also needs
  `as_local`, or the message announces the UTC hour. Comparisons (`> now()`, `<= now() <`) are
  timezone-aware and need no conversion.

The first test suite missed it because the fixture injected the washer hour as `+01:00`, which makes
`.hour` agree with the local hour by accident. Fixtures must use the shape production produces
(`+00:00`); a test that only passes with a hand-made offset is testing the fixture.

### `device_class: timestamp` templates must return `none`, not `'unknown'`

Returning the string `'unknown'` from a timestamp template sensor works — the state ends up
`unknown` — but it also logs an ERROR on every render that takes that branch:

```text
ERROR [template.validators] Received invalid sensor state: unknown
      for entity sensor.lavadora_inicio_objetivo, expected a valid timestamp
```

The entity is fine; the log is not. `homeassistant/components/template/sensor.py` validates any
non-`None` result as a timestamp, and `validate_datetime` logs the failure before returning `None`.
Returning `none` from Jinja reaches that check as a real `None` (`_parse_result('None')` goes through
`ast.literal_eval`) and `_validate_state` returns early:

```jinja
{{ today_at('%02d:00' | format(found.hour)) if found.hour is not none else none }}
```

The same applies to any `device_class: date` or `uptime` sensor. `binary_sensor` templates are
unaffected — `'unknown'` there is a normal state and never validated as a value.

Rule of thumb: `'unknown'` is a *state string* you compare against (`states(x) in ['unknown', ...]`);
`none` is what a template should **return** when it has no value.
