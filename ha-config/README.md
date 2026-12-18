# Home Assistant Configuration as Code

This directory contains the Home Assistant configuration files that can be used to recover or recreate your Home Assistant instance.

## Structure

```
ha-config/
├── home_assitant-vm.tf       # Terraform config for HA VM
├── configuration.yaml          # Main HA configuration
├── automations.yaml          # Automations (incl. gym water heater notification)
├── scripts.yaml              # Scripts (empty)
├── scenes.yaml               # Scenes (empty)
├── blueprints/              # Blueprints
│   ├── automation/
│   │   └── homeassitant/
│   │       ├── motion_light.yaml
│   │       └── notify_leaving_zone.yaml
│   └── script/
│       └── homeassitant/
│           └── confirmable_notification.yaml
├── .storage/                       # HA internal state (for recovery)
│   ├── core.config                 # Core config (location, timezone, etc.)
│   ├── core.area_registry          # Area definitions
│   ├── core.config_entries         # Integration configurations
│   ├── core.device_registry        # Device registry
│   └── lovelace.dashboard_dashboard # Dashboard (UI-managed, see below)
└── README.md               # This file
```

## Key Automations

### Gym Water Heater

The `automations.yaml` includes an automation that:
- Triggers when you enter the gym zone (Dreamfit Moratalaz)
- Checks if water heater (termostato) is off
- Sends a notification asking if you want to turn it on
- Waits for response and acts accordingly

### Adaptive Lighting - Office Fan Light, Living Room Sofa Strip, Guest Bedroom Bulb

Controlled by the **`adaptive_lighting`** custom component (basnijholt, v1.35.1), installed via HACS/Marketplace. It replaces the old `circadian_lighting` integration (removed from `configuration.yaml`; it was logging `Platform error: switch - Integration 'circadian_lighting' not found` on every boot).

One instance, `General` (`switch.adaptive_lighting_general`), controls:

- `light.ventilador_de_techo_despacho_main_light` (FanLamp Pro ceiling fan light, BLE)
- `light.salon_sofa_tira_hue` (Hue LED strip under the sofa, ZHA)
- `light.innr_rb_272_t` (innr RB 272 T bulb, guest bedroom, ZHA)

Settings (UI-managed, stored in `.storage/core.config_entries`, not in this repo):

| Option | Value | Why |
|---|---|---|
| `min_color_temp` / `max_color_temp` | 2500K / 5500K | Warm evening, cool midday (all three lights cover this range: fan light and innr 2000–6535K, Hue strip 1000–20000K) |
| `min_brightness` / `max_brightness` | 10% / 100% | Keeps night brightness low without leaving the room unusable |
| `color_temp_mode` | `tanh` (light 3600s, dark 900s) | 5500K from ~1h after sunrise to ~1h before sunset; 2500K from ~15min after sunset |
| `brightness_mode` | `tanh` (light 3600s, dark 900s) | Starts dimming 1h before sunset and reaches the floor ~15min after sunset |
| `sleep_brightness` / `sleep_color_temp` | 5% / 1000K | Sleep mode (clamped to each light's minimum) |
| `transition` / `interval` | 45s / 90s | Smooth changes every 90 seconds |
| `take_over_control` | `true`, `pause_all` | Manual changes from HA pause adaptation for that light |
| `skip_redundant_commands` | `true` | Avoids needless BLE writes to the fan light |
| `sunrise_time` / `sunset_time` | None | Follows real sunrise/sunset (Madrid) with 0 offset |

Control entities: `input_boolean.adaptive_lighting_activo` (dashboard toggle) is synced to `switch.adaptive_lighting_general` by the automation `Adaptive Lighting: Sincronizar maestro`. Per-instance switches: `switch.adaptive_lighting_general_adapt_color`, `switch.adaptive_lighting_general_adapt_brightness`, `switch.adaptive_lighting_general_sleep_mode`.

### Circadian Fan Speed - Office Ceiling Fan

Automation: `Circadiana: Ventilador despacho`

Adjusts fan speed based on time of day and solar elevation. Since there's no indoor temperature sensor yet, it uses:

- **Time of day** - the west-facing window makes afternoons (12:00-18:00) the hottest period
- **Solar elevation** - when `sun.sun` elevation > 35°, the fan runs faster (75%) vs moderate (50%)

| Time | Fan Speed | Condition |
|------|-----------|-----------|
| 00:00-08:00 | Off | Cool hours |
| 08:00-12:00 | 25% | Light circulation |
| 12:00-18:00 | 50-75% | 75% if sun elevation > 35° |
| 18:00-21:00 | 50% | Moderate |
| 21:00+ | 25% | Night breeze |

**Future upgrade**: Add a temperature sensor (Aqara Zigbee, Shelly, or ESPHome) and switch the fan automation from time+sun logic to direct temperature thresholds.

### Dishwasher PVPC Automation

Replicates the washing machine PVPC automation for the Laurus LSV60-4 dishwasher connected to the Sonoff S60ZBTPF smart plug.

**Entities:**

| Entity | ID |
|--------|-----|
| Plug switch | `switch.sonoff_s60zbtpf` |
| Power sensor | `sensor.sonoff_s60zbtpf_potencia` |
| Dishwasher state | `input_select.lavavajillas_estado` |
| Start mode | `input_select.lavavajillas_modo` |
| Target start | `sensor.lavavajillas_inicio_objetivo` |
| Estimated end | `sensor.lavavajillas_fin_estimado` |
| Inside its window now | `binary_sensor.lavavajillas_en_ventana` |
| Cycle duration | `input_number.lavavajillas_duracion_min` |
| Ready by | `input_datetime.lavavajillas_hora_listo` |
| Off by automation flag | `input_boolean.lavavajillas_apagada_por_automatizacion` |

**States:** `inactivo`, `esperando_hora_barata`, `lavando`, `terminado_pendiente_abrir`, `abierto`

`esperando_hora_barata` means the cycle was started but the automation cut the plug to defer it
to the target hour. It is not `lavando`: nothing is running. The same states apply to
`input_select.lavadora_estado` (`terminado_pendiente_tendido`/`tendido` instead of
`terminado_pendiente_abrir`/`abierto`).

**Start modes** (`input_select.<appliance>_modo`):

| Mode | Meaning |
|------|---------|
| `hora_mas_barata` | cheapest block between now and midnight |
| `listo_por_la_manana` | cheapest block that **ends** before `input_datetime.<x>_hora_listo` (default 08:00) |
| `manana_00_12` | cheapest block between 00:00 and 12:00 |
| `tarde_12_24` | cheapest block between 12:00 and 24:00 |
| `ahora` | never defers |
| `solo_manual` | never touches the plug |

`listo_por_la_manana` is the "para tender sobre las 8-9" option: it is not a fixed hour but
`hora_listo` minus the cycle duration, so a 90-minute cycle that must be ready at 08:00 starts at
the cheapest hour that still ends before 08:00.

**Flow:**
1. Detects cycle start when power > 5W sustained 30s and the state is `inactivo`
2. If the start is inside `binary_sensor.<x>_en_ventana`, the cycle runs as-is
3. Otherwise, if `sensor.<x>_inicio_objetivo` is in the future, turns the plug off and leaves the
   state as `esperando_hora_barata`
4. Turns the plug back on when the target hour arrives and sets the state back to `lavando`
5. At end of cycle (power < 10W for 5 min), notifies to open the dishwasher and leaves the plug on
6. User taps "Ya lo abrí" to reset to `inactivo`

`switch.turn_on` does not guarantee the program resumes: both machines keep the selected program
in memory but the observed history shows power coming back anywhere between 0 and 15 minutes
later, and sometimes never. The notification says so instead of promising a running cycle.

### Power: the two appliances may share a block (mutex removed)

The power mutex was removed on 2026-12-17 by user decision: both appliances may target the same
cheapest block. `sensor.lavavajillas_inicio_objetivo` no longer reads
`sensor.lavadora_inicio_objetivo`, so the two templates are independent and the dishwasher always
takes the global cheapest block for its own mode.

Why it existed at all: `sensor.esios_available_power` is 3450 W (P1) and the measured peaks are
2235 W (washing machine) and 2141 W (dishwasher) — a worst-case simultaneous 4376 W, which the
meter's power limit can cut. The dishwasher's most common program draws ~1250-1300 W, so the
typical 2200 + 1250 = 3450 W case sits right at the limit. If the breaker trips, the user acts.

Both appliances also have a "Reanudar tras arranque manual" automation: if the plug is switched
on by hand while the state is `esperando_hora_barata`, the power rising above 5W for 30s sets the
state back to `lavando` and clears the PVPC pause flags.

### Entity IDs

The automations use these entity IDs (verify in HA Developer Tools > States and adjust if needed):

| Entity | ID |
|--------|-----|
| Fan Light | `light.ventilador_de_techo_despacho` |
| Fan | `fan.ventilador_de_techo_despacho` |
| Sun | `sun.sun` (built-in) |

**Note**: ble_adv may expose the fan as `number.<name>_speed` (1-6) instead of a `fan` entity. If so, replace `fan.set_percentage` with `number.set_value` and adjust the range.

## Dashboard (UI-managed)

The Lovelace dashboard is edited in the UI, so it has no YAML source: Home Assistant keeps it in `/config/.storage/lovelace.dashboard_dashboard`. That file is versioned here as a snapshot, which means **the repository is a copy, not the source of truth** — the running instance wins until someone pulls the change down.

To keep the two in sync, edit the dashboard in the UI, then:

```bash
./scripts/snapshot-ha-dashboard.sh          # pull the current version into the repo
./scripts/snapshot-ha-dashboard.sh --check  # only report drift; exit 2 when stale
git diff ha-config/.storage/lovelace.dashboard_dashboard
git commit -am "docs(ha): refresh dashboard snapshot"
```

The script validates the JSON before writing, prints which cards changed, and refuses to touch the file when the download is empty or malformed.

Two consequences worth knowing:

- `scripts/deploy-ha-config.sh` deploys the top-level YAML only. It never pushes this file, so deploying automations cannot silently revert a UI edit.
- Restoring the snapshot is therefore manual: copy it to `/config/.storage/lovelace.dashboard_dashboard` and restart HA Core. On a rebuilt instance the cards come back, but a stale snapshot would overwrite newer UI work — run `--check` first.

## Testing the templates

`make ha-test` runs the template suite against the deployed configuration:

```bash
./scripts/test-ha-templates.sh              # verify sha256 drift, then test
./scripts/test-ha-templates.sh --allow-drift  # test whatever is deployed
```

Exit codes matter: `0` passed, `1` assertions failed, `2` could not run (unreachable VM, container down, or the deployed file differs from the repository). That last case is deliberate — the suite refuses to describe a file you are not about to ship.

The assertions live in `scripts/test-ha-templates.py` and import Home Assistant's own template engine, so they render with the real filters (`as_local`, `today_at`, `as_datetime`) against a stubbed state machine and clock. See `docs/ha-automation-learnings.md` for why that distinction is not optional here.

## Recovery Instructions

### Option 1: Full Recovery (using .storage files)

1. Deploy HAOS VM using Terraform:
   ```bash
   cd /Users/alejandrotorresaguilera/homelab-terraform
   terraform apply -target=proxmox_virtual_environment_vm.home_assitant
   ```

2. Wait for HA to boot, then copy config files to VM:
   ```bash
   # Via Proxmox host
   scp -r ha-config/* root@10.10.10.134:/mnt/pve/nfs/...
   # Or use guest exec to copy files
   ```

3. Restart Home Assistant

### Option 2: Fresh Setup

1. Deploy HAOS VM using Terraform
2. Complete onboarding via http://10.10.10.100:8123
3. Copy `configuration.yaml` and `automations.yaml` to HA
4. Manually configure integrations (Zigbee, Ring, Mobile Apps, etc.)

## Sensitive Data

The `.storage/core.config_entries` file has been sanitized:
- Replace `CHANGE_ME_HACS_TOKEN` with your HACS token
- Replace `CHANGE_ME_RING_PASSWORD` with your Ring password
- Mobile app secrets and push tokens are preserved (needed for notifications)

## Integrations Configured

- **Sun** - Sunrise/sunset tracking
- **Supervisor** - HA Supervisor
- **go2rtc** - WebRTC streaming
- **Backup** - HA Backup
- **Shopping List** - Grocery list
- **Google Translate** - Text-to-speech
- **Met** - Weather forecast (met.no)
- **Radio Browser** - Radio stations
- **Google Cast** - Cast devices (TCL C6K TV)
- **Mobile App** - Alejandro's iPhone, Miriam iPhone
- **ZHA** - Zigbee devices (Sonoff dongle, S60ZBTPF switch)
- **HACS** - Home Assistant Community Store
- **Ring** - Ring integration

## Network Info

- **HA IP**: 10.10.10.100
- **HA VM ID**: 100 (Proxmox)
- **Access**: http://10.10.10.100:8123
- **Proxmox Host**: 10.10.10.134
