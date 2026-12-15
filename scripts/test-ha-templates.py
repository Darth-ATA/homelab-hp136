#!/usr/bin/env python3
"""Template tests for the Home Assistant config in this repository.

This file does NOT run on the workstation: it runs *inside* the Home Assistant
container, because it imports Home Assistant's own template engine. Rendering
the templates with anything else (a hand-written Jinja environment, a fixture
that guesses the shape of a state) is how this repository shipped two real bugs:

  * a power mutex that compared the washer hour in UTC against local candidate
    hours, so the dishwasher scheduled itself on top of the washer;
  * four timestamp sensors returning the string 'unknown', which the timestamp
    validator logged as an error on every render.

So the assertions below are executed by `homeassistant.helpers.template`, the
same code that runs in production, with a stubbed state machine and a stubbed
clock. Only the data is fake; the engine is not.

Run it with:

    ./scripts/test-ha-templates.sh

That wrapper verifies the deployed configuration matches the repository copy
(sha256), ships this file into the container and propagates the exit code.
"""

from __future__ import annotations

import sys
from datetime import date, datetime, time, timedelta, timezone
from types import SimpleNamespace
from zoneinfo import ZoneInfo

import yaml
from homeassistant.helpers import template as tpl
from homeassistant.util import dt as dt_util

CONFIG_PATH = "/config/configuration.yaml"
TZ = ZoneInfo("Europe/Madrid")

# Production publishes every device_class: timestamp state with a +00:00 offset,
# even on a Europe/Madrid instance. The fixtures below build their timestamps the
# same way on purpose; a fixture that injects +01:00 makes .hour agree with the
# local hour by accident and hides the UTC bug. `test_fixture_shape` pins it.
UTC = timezone.utc

# ---------------------------------------------------------------------------
# Price fixture
# ---------------------------------------------------------------------------
# Three valleys, each cheap enough to be the unique optimum of exactly one mode:
#
#   block 05-07  ->  0.04   reachable by manana_00_12 / listo_por_la_manana
#   block 13-15  ->  0.10   reachable by hora_mas_barata when 21-23 is taken
#   block 21-23  ->  0.06   the global optimum for hora_mas_barata
#
# Everything else is 0.20 so a mode that ignores its own window is obvious.
PRICES = {h: 0.20 for h in range(24)}
PRICES[5] = PRICES[6] = 0.02
PRICES[13] = PRICES[14] = 0.05
PRICES[21] = PRICES[22] = 0.03

# A second fixture where the cheapest blocks sit right against the washer window,
# so a mutex evaluated one hour off picks a block that actually overlaps.
PRICES_MUTEX = {h: 0.20 for h in range(24)}
PRICES_MUTEX[15] = PRICES_MUTEX[16] = 0.01
PRICES_MUTEX[17] = PRICES_MUTEX[18] = 0.02

WASHER_MIN = 90  # ceil(90 / 60) = 2 h blocks
DISHWASHER_MIN = 105  # ceil(105 / 60) = 2 h blocks


# ---------------------------------------------------------------------------
# Minimal hass stub
# ---------------------------------------------------------------------------
class _Config:
    legacy_templates = False


class FakeHass:
    """Just enough Home Assistant for TemplateEnvironment to build.

    It must be hashable (the hass loader is cached by it) and expose .loop,
    .data and .config.
    """

    loop = None

    def __init__(self) -> None:
        self.data: dict = {}
        self.config = _Config()


HASS = FakeHass()


# ---------------------------------------------------------------------------
# Rendering
# ---------------------------------------------------------------------------
def render(source: str, variables: dict) -> object:
    """Render a template with the real engine and return the parsed result."""
    return tpl.Template(source, HASS).async_render(variables, parse_result=True)


def at(hour: int, minute: int = 0) -> datetime:
    """A local Madrid timestamp on the current date.

    The date is deliberately the real one: `today_at()` inside the templates is
    Home Assistant's own function and resolves against today, so pinning a fake
    date here would make `now()` and `today_at()` disagree and the suite would
    fail depending on when it runs. Hour and minute are what the rules depend on.
    """
    return datetime.combine(date.today(), time(hour, minute), tzinfo=TZ)


def utc_state(day: date, hour: int, minute: int = 0) -> str:
    """A timestamp state string shaped exactly like production: ...+00:00."""
    return datetime.combine(day, time(hour, minute), tzinfo=UTC).isoformat()


TODAY = date.today()


def base_states() -> dict[str, str]:
    """Every entity the templates read, in a neutral configuration."""
    return {
        "input_select.lavadora_modo": "hora_mas_barata",
        "input_select.lavavajillas_modo": "hora_mas_barata",
        "input_number.lavadora_duracion_min": str(WASHER_MIN),
        "input_number.lavavajillas_duracion_min": str(DISHWASHER_MIN),
        "input_datetime.lavadora_hora_listo": "08:00:00",
        "input_datetime.lavavajillas_hora_listo": "08:00:00",
        "sensor.lavadora_inicio_objetivo": "unknown",
        "sensor.lavavajillas_inicio_objetivo": "unknown",
        "sensor.lavadora_fin_estimado": "unknown",
        "sensor.lavavajillas_fin_estimado": "unknown",
    }


def context(now: datetime, prices: dict[int, float] | None = None, **states: str):
    """Build the render variables for one scenario."""

    def fake_states(entity_id: str) -> str:
        return states.get(entity_id, "unknown")

    def fake_state_attr(entity_id: str, attribute: str):
        if entity_id != "sensor.esios_current_price":
            return None
        price = (prices if prices is not None else PRICES).get(
            int(attribute.removeprefix("price_")[:2])
        )
        return price

    return {
        "states": fake_states,
        "state_attr": fake_state_attr,
        "now": lambda: now,
    }


# ---------------------------------------------------------------------------
# Tiny assertion harness
# ---------------------------------------------------------------------------
class Suite:
    def __init__(self) -> None:
        self.failures: list[str] = []
        self.count = 0
        self.group = ""

    def section(self, name: str) -> None:
        self.group = name
        print(f"\n{name}")

    def eq(self, label: str, actual: object, expected: object) -> None:
        self.count += 1
        if actual == expected:
            print(f"  ok   {label}")
            return
        self.failures.append(f"[{self.group}] {label}: esperado {expected!r}, obtenido {actual!r}")
        print(f"  FAIL {label}: esperado {expected!r}, obtenido {actual!r}")



def hour_of(value: object) -> int | None:
    parsed = as_timestamp(value)
    return parsed.hour if parsed is not None else None


def as_timestamp(value: object) -> datetime | None:
    """Parse a render result the way the timestamp validator does.

    That is the important part: `validate_datetime` calls
    `dt_util.parse_datetime` and then requires a timezone, so the suite parses
    the result with the same function instead of trusting the type. A rendered
    `today_at(...)` comes back as a string, and a `'unknown'` string comes back
    as an unparseable one; only the second is a bug.
    """
    if value is None:
        return None
    if isinstance(value, datetime):
        parsed = value
    elif isinstance(value, str):
        parsed = dt_util.parse_datetime(value)
    else:
        return None
    if parsed is None or parsed.tzinfo is None:
        return None
    return parsed


def as_state(value: object) -> str:
    """Turn a render result into the state string production would publish.

    Everything HA exposes for a timestamp sensor comes back as ...+00:00, and the
    fixtures have to look the same or they hide timezone bugs.
    """
    parsed = as_timestamp(value)
    if parsed is None:
        return "unknown"
    return parsed.astimezone(UTC).isoformat()


def timestamp_problem(value: object) -> str | None:
    """None when the validator accepts the result, otherwise what is wrong.

    The template does not return a datetime: it returns the rendered string, and
    `validate_datetime` parses it. `None` is the documented "no value" answer and
    is accepted silently, so the only real failure is a string that does not
    parse as a timezone-aware timestamp -- which is exactly what `'unknown'` was.
    """
    if value is None:
        return None
    if as_timestamp(value) is not None:
        return None
    if isinstance(value, str) and dt_util.parse_datetime(value) is not None:
        return f"timestamp sin zona horaria: {value!r}"
    return f"invalido para device_class timestamp: {value!r}"


# ---------------------------------------------------------------------------
# Load the templates from the deployed configuration
# ---------------------------------------------------------------------------
class _PermissiveLoader(yaml.SafeLoader):
    """Ignores !include and friends: only the template block is needed."""


_PermissiveLoader.add_multi_constructor("!", lambda loader, suffix, node: None)


def load_templates(path: str) -> dict[str, str]:
    with open(path, encoding="utf-8") as handle:
        config = yaml.load(handle, Loader=_PermissiveLoader)

    found: dict[str, str] = {}
    for block in config.get("template") or []:
        for domain in ("sensor", "binary_sensor"):
            for entity in block.get(domain) or []:
                unique_id = entity.get("unique_id")
                if unique_id:
                    found[unique_id] = entity["state"]
    return found


# ---------------------------------------------------------------------------
# Scenarios
# ---------------------------------------------------------------------------
def run(templates: dict[str, str]) -> Suite:
    suite = Suite()

    inicio_lav = templates["lavadora_inicio_objetivo"]
    fin_lav = templates["lavadora_fin_estimado"]
    inicio_lavv = templates["lavavajillas_inicio_objetivo"]
    ventana_lav = templates["lavadora_en_ventana"]
    ventana_lavv = templates["lavavajillas_en_ventana"]

    # -----------------------------------------------------------------------
    suite.section("Fixture shape (production emits +00:00, never +01:00)")
    # -----------------------------------------------------------------------
    samples = [utc_state(TODAY, 13), utc_state(date(2026, 7, 15), 12)]
    suite.eq("todos los timestamps del fixture tienen offset 0", 
             {datetime.fromisoformat(s).utcoffset() for s in samples},
             {timedelta(0)})
    suite.eq("el fixture NO es naive (+00:00 explicito)",
             all(datetime.fromisoformat(s).tzinfo is not None for s in samples), True)

    # -----------------------------------------------------------------------
    suite.section("Timestamp sensors return datetime or None, never a string")
    # -----------------------------------------------------------------------
    # This is the regression that logged 'Received invalid sensor state: unknown'
    # on every render. The validator only complains about non-None results.
    cases = {
        "hora_mas_barata @ 08:40": context(at(8, 40)),
        "manana_00_12 @ 10:30 (no cabe bloque)": context(
            at(10, 30), **{"input_select.lavadora_modo": "manana_00_12"}
        ),
        "hora_mas_barata @ 22:30 (ventana agotada)": context(at(22, 30)),
        "solo_manual (sin objetivo)": context(
            at(9, 0), **{"input_select.lavadora_modo": "solo_manual"}
        ),
        "sin datos de precios": context(at(9, 0), prices={}),
    }
    for label, variables in cases.items():
        # `fin_estimado` reads `inicio_objetivo` from the state machine, which is
        # 'unknown' in these scenarios, so None is the correct answer there. What
        # must never happen is an unparseable string reaching the validator.
        suite.eq(
            f"lavadora inicio objetivo [{label}]",
            timestamp_problem(render(inicio_lav, variables)),
            None,
        )
        suite.eq(
            f"lavadora fin estimado [{label}]",
            timestamp_problem(render(fin_lav, variables)),
            None,
        )

    # -----------------------------------------------------------------------
    suite.section("hora_mas_barata picks the cheapest block, not the cheapest hour")
    # -----------------------------------------------------------------------
    # 21-23 is the global optimum. A cycle of 90 min spans two hours, so the
    # block has to be scored as a whole: 22-23 alone would look cheaper.
    suite.eq(
        "lavadora objetivo @ 08:40",
        hour_of(render(inicio_lav, context(at(8, 40)))),
        21,
    )
    suite.eq(
        "lavadora fin estimado = objetivo + 90 min",
        as_timestamp(render(fin_lav, context(
            at(8, 40), **{"sensor.lavadora_inicio_objetivo": as_state(at(21, 0))},
        ))),
        datetime.combine(TODAY, time(22, 30), tzinfo=TZ),
    )
    # next_h rounds up past the current hour: at 20:59 the 21:00 block is still
    # ahead, so it must be chosen. At 21:01 it is in the past, and the only block
    # left before midnight is 22-24.
    suite.eq(
        "lavadora objetivo @ 20:59 todavia puede usar el bloque 21-23",
        hour_of(render(inicio_lav, context(at(20, 59)))),
        21,
    )
    suite.eq(
        "lavadora objetivo @ 21:01 ya no puede empezar a las 21 y cae a las 22",
        hour_of(render(inicio_lav, context(at(21, 1)))),
        22,
    )
    # 22:30 leaves 1 h before midnight and the cycle needs 2, so no block fits and
    # the answer is None -- the branch that used to return the string 'unknown'.
    suite.eq(
        "lavadora objetivo @ 22:30 -> None (no cabe un bloque de 2 h)",
        render(inicio_lav, context(at(22, 30))),
        None,
    )

    # -----------------------------------------------------------------------
    suite.section("Window modes respect their own boundaries")
    # -----------------------------------------------------------------------
    suite.eq(
        "manana_00_12 @ 00:30 -> 05:00 (dentro de 00-12)",
        hour_of(render(inicio_lav, context(at(0, 30), **{"input_select.lavadora_modo": "manana_00_12"}))),
        5,
    )
    suite.eq(
        "manana_00_12 nunca cruza las 12:00 @ 11:30",
        render(inicio_lav, context(at(11, 30), **{"input_select.lavadora_modo": "manana_00_12"})),
        None,
    )
    suite.eq(
        "tarde_12_24 @ 00:30 -> 21:00 (no mira la manana)",
        hour_of(render(inicio_lav, context(at(0, 30), **{"input_select.lavadora_modo": "tarde_12_24"}))),
        21,
    )
    suite.eq(
        "tarde_12_24 @ 09:00 sigue respetando el inicio a las 12",
        hour_of(render(inicio_lav, context(at(9, 0), **{"input_select.lavadora_modo": "tarde_12_24"}))),
        21,
    )
    suite.eq(
        "listo_por_la_manana (listo 08:00) @ 00:30 -> 05:00",
        hour_of(render(inicio_lav, context(at(0, 30), **{"input_select.lavadora_modo": "listo_por_la_manana"}))),
        5,
    )
    start = as_timestamp(
        render(inicio_lav, context(at(0, 30), **{"input_select.lavadora_modo": "listo_por_la_manana"}))
    )
    suite.eq(
        "listo_por_la_manana deja 2 h de ciclo antes de las 08:00",
        start is not None
        and start + timedelta(minutes=WASHER_MIN)
        <= datetime.combine(TODAY, time(8, 0), tzinfo=TZ),
        True,
    )
    suite.eq(
        "ahora devuelve el instante actual",
        as_timestamp(render(inicio_lav, context(at(9, 17), **{"input_select.lavadora_modo": "ahora"}))),
        at(9, 17),
    )

    # -----------------------------------------------------------------------
    suite.section("Power mutex: the dishwasher never overlaps the washer")
    # -----------------------------------------------------------------------
    # Washer target injected the way production publishes it. 13:00Z is 14:00
    # local in winter, so the forbidden window is 14-16. Reading .hour instead
    # of as_local().hour would give 13, forbidding 13-15 and letting 15-17
    # through: exactly the bug that shipped.
    winter = utc_state(TODAY, 13)
    summer = utc_state(date(2026, 7, 15), 12)  # 14:00 local in CEST too
    for label, washer_state, forbidden in (
        ("invierno 13:00Z = 14:00 local", winter, {14, 15}),
        ("verano 12:00Z = 14:00 local", summer, {14, 15}),
    ):
        variables = context(
            at(9, 0),
            prices=PRICES_MUTEX,
            **{"sensor.lavadora_inicio_objetivo": washer_state},
        )
        picked = hour_of(render(inicio_lavv, variables))
        suite.eq(f"lavavajillas evita la ventana de la lavadora [{label}]",
                 picked, 16)
        suite.eq(f"la hora elegida no cae dentro de la ventana [{label}]",
                 picked in forbidden, False)

    # The same washer window, with the dishwasher forced to look at the block
    # that overlaps: it must fall through to the next cheapest free one.
    variables = context(
        at(9, 0),
        prices=PRICES,
        **{"sensor.lavadora_inicio_objetivo": utc_state(TODAY, 20)},  # 21:00 local
    )
    suite.eq(
        "con la lavadora en 21-23 el lavavajillas cae al siguiente barato",
        hour_of(render(inicio_lavv, variables)),
        13,
    )
    # One-directional dependency: the dishwasher must not influence the washer.
    suite.eq(
        "la lavadora manda: su objetivo no depende del lavavajillas",
        hour_of(render(inicio_lav, context(at(8, 40), **{
            "sensor.lavavajillas_inicio_objetivo": utc_state(TODAY, 19),
        }))),
        21,
    )

    # -----------------------------------------------------------------------
    suite.section("Run window: inicio <= now < fin")
    # -----------------------------------------------------------------------
    # The binary_sensor answers with the strings 'true'/'false' or a rendered
    # boolean, so the test normalises instead of trusting one representation.
    window = {
        "sensor.lavadora_inicio_objetivo": as_state(at(21, 0)),
        "sensor.lavadora_fin_estimado": as_state(at(22, 30)),
    }

    def is_on(value: object) -> bool:
        return str(value).strip().lower() == "true"

    suite.eq("antes de empezar", is_on(render(ventana_lav, context(at(20, 30), **window))), False)
    suite.eq("justo al empezar", is_on(render(ventana_lav, context(at(21, 0), **window))), True)
    suite.eq("durante el ciclo", is_on(render(ventana_lav, context(at(22, 29), **window))), True)
    suite.eq("al terminar (fin es exclusivo)", is_on(render(ventana_lav, context(at(22, 30), **window))), False)
    suite.eq(
        "con objetivo desconocido",
        is_on(render(ventana_lav, context(at(9, 0), **{"input_select.lavadora_modo": "solo_manual"}))),
        False,
    )
    suite.eq(
        "el sensor del lavavajillas usa su propia ventana",
        is_on(render(ventana_lavv, context(
            at(16, 0),
            **{
                "sensor.lavavajillas_inicio_objetivo": as_state(at(16, 0)),
                "sensor.lavavajillas_fin_estimado": as_state(at(17, 45)),
            },
        ))),
        True,
    )

    # -----------------------------------------------------------------------
    suite.section("Durations drive the block size")
    # -----------------------------------------------------------------------
    long_cycle = context(at(8, 40), **{"input_number.lavadora_duracion_min": "180"})
    picked = hour_of(render(inicio_lav, long_cycle))
    # 3 h blocks change the search space, not the invariant: whatever it picks has
    # to fit inside the same day, because the block loop stops at h + n <= 24.
    suite.eq("un ciclo de 3 h sigue cabiendo hoy", picked is not None, True)
    suite.eq("y el bloque no cruza medianoche", picked is not None and picked + 3 <= 24, True)
    suite.eq(
        "sin precios el objetivo es None, no una hora inventada",
        render(inicio_lav, context(at(8, 40), prices={})),
        None,
    )

    return suite


def main() -> int:
    # An optional path argument exists so the suite can be pointed at a mutated
    # copy of the configuration, which is how the harness itself is validated:
    # reintroduce the UTC bug in /tmp/copy.yaml and watch these tests fail.
    config_path = sys.argv[1] if len(sys.argv) > 1 else CONFIG_PATH

    dt_util.set_default_time_zone(TZ)
    print(f"Home Assistant template tests")
    print(f"  config : {config_path}")
    print(f"  zona   : {dt_util.DEFAULT_TIME_ZONE}")
    print(f"  ahora  : {dt_util.now():%Y-%m-%d %H:%M %Z}")

    if str(dt_util.DEFAULT_TIME_ZONE) != "Europe/Madrid":
        print("\nERROR: la zona horaria del proceso no es Europe/Madrid.", file=sys.stderr)
        print("Sin ella as_local() es un no-op y el bug de UTC pasaria inadvertido.", file=sys.stderr)
        return 2

    templates = load_templates(config_path)
    missing = {
        "lavadora_inicio_objetivo", "lavadora_fin_estimado",
        "lavavajillas_inicio_objetivo", "lavavajillas_fin_estimado",
        "lavadora_en_ventana", "lavavajillas_en_ventana",
    } - templates.keys()
    if missing:
        print(f"\nERROR: faltan plantillas en {config_path}: {sorted(missing)}", file=sys.stderr)
        return 2

    result = run(templates)

    total = result.count
    failed = len(result.failures)
    print(f"\n{'=' * 62}")
    if failed:
        print(f"FALLARON {failed} de {total} comprobaciones")
        for line in result.failures:
            print(f"  - {line}")
        return 1
    print(f"OK: {total}/{total} comprobaciones")
    return 0


if __name__ == "__main__":
    sys.exit(main())
