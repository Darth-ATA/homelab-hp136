# Feature: selectable start mode for laundry appliances

Branch: `feat/ha-modo-inicio-lavado` · Delivery: single PR (forecast ~350 authored lines) · Runner: `scripts/deploy-ha-config.sh` + live template rendering through `/api/template`

## Specs

S1. Each appliance gets a mode selector, `input_select.<x>_modo`, with exactly these options and labels:
`hora_mas_barata`, `listo_por_la_manana`, `manana_00_12`, `tarde_12_24`, `ahora`, `solo_manual`.
The user's requested modes, verbatim: "Hora mas barata (diciendo la hora que será)", "Para abrir/tender sobre las 8-9", "Hora mas barata de por la mañana 00:00 to 12:00 dando igual la hora a tender/abrir", "Hora mas barata de por la tarde 12:00 to 23:59".

S2. The dashboard must state the chosen mode and the resulting start hour (`hora_mas_barata (14:00)`).

S3. Cycle duration is a per-appliance `input_number.<x>_duracion_min`: 90 min for the washing machine, 105 min for the dishwasher, measured from `statistics_short_term` (washer 65-115, dishwasher 90-105).

S4. The block chosen is the cheapest block of consecutive hours covering that duration, not the single cheapest hour.

S5. Power constraint: `sensor.esios_available_power` is 3450 W and each machine peaks ~2050 W, so both must never share an hour. The dishwasher yields: its candidate blocks that overlap `sensor.lavadora_inicio_objetivo` within the duration are excluded. The dependency is one-directional to avoid a circular template.

S6. `ahora` never defers. `solo_manual` never touches the plug.

S7. `listo_por_la_manana` picks the cheapest block that **ends** before `input_datetime.<x>_hora_listo` (default 08:00).

S8. Price data is today-only (`pvpc_next` exposes `price_00h..price_23h`, no tomorrow). A window already in the past yields no target; everything recomputes after midnight.

S9. Existing behaviour preserved: end of cycle, reminder, "ya tendí"/"ya lo abrí", reset, resume after manual start, and the `esperando_hora_barata` state with its colour.

S10. No new dependency: the block selection is Jinja inside the repository, not a Marketplace template.

S11. (added from L7) When today's window is exhausted but prices exist, the cycle is parked until 00:00 instead of running immediately at a bad price. When there is no price data at all, the cycle runs immediately: a load must never be stranded wet with no resume time.

## Tasks

| ID | Specs | Route | Status | Commit |
|---|---|---|---|---|
| T1 | S3 S4 S7 S8 S11 | inline | done | `d695b51` |
| T2 | S1 S5 S6 | inline | done | `d695b51` |
| T3 | S9 | inline | done | `d695b51` |
| T4 | S2 | inline | done | `d695b51` |
| T5 | S10 | inline | done | `d695b51` |
| T6 | all | inline | done | `d695b51` |

T1 helpers and template sensors (configuration.yaml) · T2 automations · T3 keep-and-repoint the untouched automations · T4 dashboard cards · T5 docs · T6 deploy + live verification.

## Log

L1 (user, verbatim): "Me gustaría ahora que veamos cual puede ser la mejor manera de para la lavadora/lavavajillas podamos elegir entre varias opciones de cuando empezar el lavado.

Se me ocurre ofrecer las siguientes opciones (si se te ocurren mas comentamelo)
Hora mas barata (diciendo la hora que será)
Para abrir/tender sobre las 8-9
Hora mas barata de por la mañana 00:00 to 12:00 dando igual la hora a tender/abrir
Hora mas barata de por la tarde 12:00 to 23:59

No sé la mejor opción para esto, haz una investigación de lo que home assistant ofrece o algún paquete del marketplace de Home Assistant"

L2 (user, verbatim): "De acuerdo" — approves the proposed architecture (mode + target start sensor + power mutex) and the mode list including `ahora` and `solo_manual`.

L3 (evidence): `sensor.esios_current_price` exposes only `price_00h..price_23h` (today). `pvpc_next` 2.2.2 keeps tomorrow in `coordinator.data` after ~20:15 but exposes no attribute for it. `sensor.*_hora_mas_barata_manana` never looked at tomorrow: it re-read today's `price_%02dh` over `range(8,22)`.

L4 (evidence): Home Assistant 2026.11 folds HACS in as the Marketplace, so `cheapest_energy_hours` (TheFes) is installable natively, but it lands in `custom_templates/` outside git. Rejected per S10.

L5 (decision): the mutex is implemented as a one-directional read of `sensor.lavadora_inicio_objetivo` from the dishwasher, so no template cycle exists.

L6 (evidence, measured): a restored plug does not reliably resume the program. Plug `on` transitions in the last 20 days vs. power peaks in the following 6/15 minutes: `03/12 14:00` → 9 W then 2206 W; `11/12 08:00` → 74 W and it stayed in standby. The device keeps the program but the restart is not automatic or immediate. The notification therefore says "si el programa no retoma solo, dale al botón" instead of promising a running cycle.

L7 (bug found before deploy): with `next_h = now().hour + 1 if now().minute > 0 else now().hour`, after 23:00 `next_h` is 24, every window's `valid` guard fails and the old fallback would have started the cycle at 23:30 at a bad price. Fixed by splitting the two causes into separate branches (S11). Verified live: at 22:30 with `hora_mas_barata`, branch 4 ("precios disponibles") is the winner and the cycle parks.

L8 (decision): `input_number` and `input_datetime` in this HA version are **not** `RestoreEntity` (`components/input_number/entity.py:85`, `async_added_to_hass` returns early when `initial` is set, and falls back to `native_min_value` when there is nothing to restore). Without `initial` a fresh install boots the duration at 30 min and `hora_listo` at 00:00. `initial: 90` / `initial: 105` / `initial: "08:00:00"` is therefore the only way to make the repository reproducible; the cost is that a user tweak is lost on restart. Chosen deliberately: a wrong silent default is worse than a visible reset to the measured value.

L9 (evidence, 72/72 passing): the real Jinja from `configuration.yaml` was rendered through `/api/template` with `now()` replaced by a fixed instant (5 times of day × 6 modes × 2 appliances), compared against an independent Python model of the same rules. Also covered: the mutex with the washer pinned at 14:00 (dishwasher moves 14:00 → 12:00 or 16:00), `listo_por_la_manana` with `hora_listo = 12:00` (07:30 and 09:10 → 10:00; 10:20 and 11:30 → no room), unknown mode → `unknown`, and duration 600 min → no error.

L10 (evidence, live): entities created with the intended ids and defaults (`lavadora_duracion_min = 90`, `lavavajillas_duracion_min = 105`, both `hora_listo = 08:00`). Setting `input_select.<x>_modo` to `ahora` produced `inicio_objetivo = now`, `fin_estimado = now + 90/105 min` and `binary_sensor.<x>_en_ventana = on`, then both were restored to `hora_mas_barata`. Templates re-render every minute (`sensor.lavadora_inicio_objetivo` went `21:33:40 → 21:34:00`), so windows open and close on their own.

L11 (cleanup): the template `name:` decides the entity id, so the first deploy created `binary_sensor.*_en_ventana_de_lavado`. Renamed the YAML `name:` to `"<X> - En ventana"` and renamed the registry entries so a clean rebuild produces the same ids as the live instance. Removed 10 orphaned registry entries left by the old design: `binary_sensor.*_en_hora_barata`, `sensor.*_hora_mas_barata{,_manana}`, `automation.*_encender_manana_en_hora_barata`, `input_boolean.*_programada_para_manana`. Registry went 363 → 353.

L12 (deployment note): the dashboard is UI-managed in `/config/.storage/lovelace.dashboard_dashboard`, not in git. The `state_display` of both cards was rewritten to read `input_select.<x>_modo` + `sensor.<x>_inicio_objetivo`, and two `entities` cards were appended ("Lavadora - cuando lavar", "Lavavajillas - cuando lavar") holding mode, target start, ready-by and duration. A rebuild of the instance will not restore these cards; the YAML sensors will.

L13 (verification): YAML parses (21 automations), `ha core info` reports 2026.12.2, no config errors, and the two old "mañana" sensors and their flags are gone from `states`.

L14 (delivery): pushed `feat/ha-modo-inicio-lavado` and opened PR #123; merged by the user as `b7f1b85` (merge commit of PR #123) on 2026-12-14. Local branch deleted after the fast-forward.

L15 (bug found the day after the merge, fixed in `fix/mutex-hora-local`): the power mutex was off by the UTC offset. `sensor.lavadora_inicio_objetivo` publishes `2026-12-14T13:00:00+00:00`, and `.hour` on that value returns 13 (UTC) while `next_h`, `today_at()` and the candidate hours `h` are local (14). Live symptom: washer block 14:00-16:00 local and dishwasher scheduled at 15:00 local — inside the washer's window, which is exactly what the mutex exists to prevent. Fixed with `as_local` on the hour extraction and on both `hora_objetivo` notification variables (they were announcing the UTC hour). Off by one hour in winter and two in summer.

L16 (evidence): the original 72-case suite missed it because the mutex fixture injected the washer target as `+01:00`, which made `.hour` match the local hour by accident. Rebuilt to inject the production shape (`+00:00`) and swept six washer hours across two times of day and three modes: **104/104** passing. Live after the fix: washer 14:00-16:00, dishwasher 16:00-18:00, no overlap, notifications showing 14:00 / 16:00. The grid cases were also made hermetic (washer sensor stubbed to `unknown`) so the live schedule cannot make them fail.
