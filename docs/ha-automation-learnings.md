# Learnings — Home Assistant Automations (Washing Machine)

## Deployment

- The script `scripts/deploy-ha-config.sh` expects **relative filenames** (`automations.yaml`), **not absolute paths**. Passing absolute paths makes `resolve_files` fail to find the files and exit with "No valid files to deploy".
- You cannot have **two `input_select:` blocks** at the same level in `configuration.yaml`. YAML merges duplicate keys and the second overwrites the first; all `input_select` entries must live in a single block.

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
- Single `input_select.lavavajillas_estado` with 5 explicit states (`inactivo`, `esperando_hora_barata`, `lavando`, `terminado_pendiente_abrir`, `abierto`) plus 2 internal PVPC control booleans (`lavavajillas_apagada_por_automatizacion`, `lavavajillas_programada_para_manana`).
- Template sensors: `sensor.lavavajillas_hora_mas_barata`, `binary_sensor.lavavajillas_en_hora_barata`, `sensor.lavavajillas_hora_mas_barata_manana`.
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
