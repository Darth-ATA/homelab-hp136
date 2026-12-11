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
├── .storage/               # HA internal state (for recovery)
│   ├── core.config           # Core config (location, timezone, etc.)
│   ├── core.area_registry   # Area definitions
│   ├── core.config_entries   # Integration configurations
│   └── core.device_registry # Device registry
└── README.md               # This file
```

## Key Automations

### Gym Water Heater

The `automations.yaml` includes an automation that:
- Triggers when you enter the gym zone (Dreamfit Moratalaz)
- Checks if water heater (termostato) is off
- Sends a notification asking if you want to turn it on
- Waits for response and acts accordingly

### Circadian Lighting - Office Ceiling Fan Light

Controlled by the **`hass-circadian_lighting`** component (claytonjn, v2.1.7), installed via HA's native Marketplace.

Adjusts color temperature and brightness of the FanLamp Pro ceiling fan light (`light.ventilador_de_techo_despacho_main_light`) and `light.innr_rb_272_t` following the sun's position during the day, instead of hardcoded time slots.

Configuration in `configuration.yaml`:

```yaml
circadian_lighting:

switch:
  - platform: circadian_lighting
    name: "Circadian Lighting - Despacho"
    lights_ct:
      - light.ventilador_de_techo_despacho_main_light
      - light.innr_rb_272_t
```

The `name` is kept in Spanish because it appears in the HA UI for household members; repo code and docs stay in English.

Control entity: `switch.circadian_lighting_circadian_lighting_despacho` (turn on/off from Settings → Devices & Services → Entities).

The original automation `Circadiana: Luz despacho` is **disabled** (`initial_state: off`) as a fallback to revert if needed.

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
| Cheapest hour (today) | `sensor.lavavajillas_hora_mas_barata` |
| In cheap hour now | `binary_sensor.lavavajillas_en_hora_barata` |
| Cheapest hour (tomorrow) | `sensor.lavavajillas_hora_mas_barata_manana` |
| Off by automation flag | `input_boolean.lavavajillas_apagada_por_automatizacion` |
| Scheduled for tomorrow flag | `input_boolean.lavavajillas_programada_para_manana` |

**States:** `inactivo`, `esperando_hora_barata`, `lavando`, `terminado_pendiente_abrir`, `abierto`

`esperando_hora_barata` means the cycle was started but the automation cut the plug to defer it
to the cheap hour. It is not `lavando`: nothing is running. The same states apply to
`input_select.lavadora_estado` (`terminado_pendiente_tendido`/`tendido` instead of
`terminado_pendiente_abrir`/`abierto`).

**Flow:**
1. Detects cycle start when power > 5W sustained 30s and the state is `inactivo`
2. If not in cheap hour (08-22), turns plug off, schedules for tomorrow's cheapest hour and
   leaves the state as `esperando_hora_barata`; otherwise the state stays `lavando`
3. Turns plug on automatically when the cheapest hour arrives and sets the state back to `lavando`
4. At end of cycle (power < 10W for 5 min), notifies to open the dishwasher and leaves the plug on
5. User taps "Ya lo abrí" to reset to `inactivo`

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
