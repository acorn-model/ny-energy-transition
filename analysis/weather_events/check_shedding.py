"""How much of the finished runs' load shedding falls inside the catalog's events?

Usage, from the repository root, after extract.py (series, capacity, shedding and run-years):
  uv run --no-project --python 3.12 --with numpy==2.5.5 --with pandas==3.1.2 python \
      analysis/weather_events/check_shedding.py <series folder> <shedding.csv.gz> <run_years.csv> <out folder> \
      --runs cp_rng/lc,cp_hh/min10 [--variant base] [--set need.above=95 ...]

--runs names the runs to check, in the historical climate, including those that shed nothing. The run-years file must
list every historical year of each run, and the two files' shed energy must agree to 10 MWh or 0.1%, whichever is
larger; otherwise the script stops and names the run-years. The reference run counts only if --runs names it. A shedding
hour is inside an event if its day, in Eastern Standard Time, is one of the event's days. The types overlap, so their
shares do not add up to 1. Compare each share with days_share, the share of all days that the type covers: a type that
covers a tenth of the days would hold a tenth of the shedding by chance. This does not apply to the "in a shedding zone"
rows, which count an hour if any zone that sheds is in an event. Writes to the out folder:
- shedding_by_type.csv: the share of shed energy (MWh) and of hours with shedding, by event type;
- shedding_unexplained.csv: every shedding hour outside all statewide events, with its day's conditions;
- shedding_by_level.csv: how often a day sheds load, by the percentile of its net load among the run's days of the same
  season, to help choose the need definition's percentile.
"""
import argparse
from pathlib import Path

import numpy as np
import pandas as pd

from catalog import EST, HERE, ZONES, Catalog, add_set_argument, read_definitions


def select(shed, run_years, runs, variant, years):
    """The historical shedding hours of the runs' variant, once every run-year is known to be there."""
    key = ["run", "year"]
    pick = lambda d: d[(d.climate == "historical") & (d.variant == variant) & d.run.isin(runs) & d.year.isin(years)]
    shed, done = pick(shed), pick(run_years)
    named = lambda pairs: ", ".join(f"{r} {y}" for r, y in pairs[:20]) + (
        f" and {len(pairs) - 20} more" if len(pairs) > 20 else "")
    if done.duplicated(key).any() or shed.duplicated([*key, "hour"]).any():
        raise ValueError("the run-years or the shedding file holds the same run-year or hour twice")
    wanted = pd.MultiIndex.from_product([runs, years], names=key)
    missing = wanted.difference(pd.MultiIndex.from_frame(done[key]), sort=False)
    if len(missing):
        raise ValueError(f"{len(missing)} run-years of {variant} have no finished run: {named(list(missing))}")
    total = done.set_index(key).unserved_mwh.reindex(wanted)
    listed = shed[ZONES].sum(axis=1).groupby([shed.run, shed.year]).sum().reindex(wanted, fill_value=0.0)
    # extract.py rounds to 0.1 MW and leaves out hours under 0.1 MW
    wrong = wanted[(listed - total).abs() > np.maximum(10.0, 0.001 * total)]
    if len(wrong):
        raise ValueError(f"the shedding file does not hold the energy that run-years gives for {len(wrong)} run-years "
                         f"of {variant}: {named(list(wrong))}")
    return shed


def locate(shed, first_year, n_days):
    """The index of each shedding hour's day, and which hours are inside the catalog's days."""
    position = (shed.year - first_year) * 8760 + shed.hour - EST
    day = position.to_numpy() // 24
    return day, (position.to_numpy() >= 0) & (day < n_days)


def coverage(cat, shed, day):
    """Whether each shedding hour is inside each kind of event, and the share of days that each kind covers."""
    h, run = cat.c["historical"], shed.run.map({r: k for k, r in enumerate(cat.runs)}).to_numpy()
    zones = shed[ZONES].to_numpy() > 0                      # the zones that shed in each hour
    fixed, need = h["fixed"], h["need"]                     # days x areas by type, and days x areas x runs
    any_fixed = np.any(list(fixed.values()), axis=0)
    inside = {t: m[day, 0] for t, m in fixed.items()}
    days = {t: m[:, 0].mean() for t, m in fixed.items()}

    def add(name, hours, share):
        inside[name], days[name] = hours, share

    add("any fixed", any_fixed[day, 0], any_fixed[:, 0].mean())
    add("high_net_load", need[day, 0, run], need[:, 0].mean())
    add("high_net_load, no fixed", inside["high_net_load"] & ~inside["any fixed"],
        (need[:, 0] & ~any_fixed[:, :1]).mean())
    add("none", ~(inside["high_net_load"] | inside["any fixed"]), (~(need[:, 0] | any_fixed[:, :1])).mean())
    # the same types in the zones that shed, by the zones' own thresholds
    for name, m in (("cold_snap", fixed["cold_snap"]), ("any fixed", any_fixed)):
        add(f"{name}, in a shedding zone", (m[day, 1:] & zones).any(axis=1), m[:, 1:].mean())
    add("high_net_load, in a shedding zone", (need[day, 1:, run] & zones).any(axis=1), need[:, 1:].mean())
    return inside, days


def shares(cat, shed):
    """The table of shares, and the shedding hours that no statewide event covers."""
    day, known = locate(shed, cat.dates[0].year, len(cat.dates))
    outside, shed, day = shed[~known], shed[known], day[known]
    mwh = shed[ZONES].sum(axis=1).to_numpy()
    inside, days = coverage(cat, shed, day)
    table = pd.DataFrame([dict(type=t, mwh_share=mwh[x].sum() / mwh.sum(), hours_share=x.mean(), days_share=days[t],
                               hours=int(x.sum()), mwh=mwh[x].sum()) for t, x in inside.items()])
    none = inside["none"]
    h, k = cat.c["historical"], shed.run.map({r: k for k, r in enumerate(cat.runs)}).to_numpy()
    left = shed[["run", "year", "hour"]][none].copy()
    left["date"], left["mwh"] = cat.dates[day[none]].strftime("%Y-%m-%d"), mwh[none]
    left["zones"] = ["".join(np.array(ZONES)[r > 0]) for r in shed[ZONES].to_numpy()[none]]
    for name, variable in (("temperature_c", "temperature"), ("wind_cf", "wind"), ("solar_cf", "solar")):
        left[name] = h[variable][day[none], 0].round(3)
    left["net_load_over_level"] = (h["net"][day, 0, k] / cat.levels[day, 0, k])[none].round(3)
    return table, left, len(outside)


def by_level(cat, shed, edges=(0, 80, 90, 95, 98, 99, 100)):
    """Run-days with shedding, by season and by the net load's percentile in the run's season."""
    day, known = locate(shed, cat.dates[0].year, len(cat.dates))
    net = cat.c["historical"]["net"][:, 0]                  # days x runs
    sheds = np.zeros(net.shape, bool)
    sheds[day[known], shed.run[known].map({r: k for k, r in enumerate(cat.runs)})] = True
    rows = []
    for season in cat.spec["need"]["seasons"]:
        here = cat.seasons == season
        percentile = 100 * pd.DataFrame(net[here]).rank(pct=True).to_numpy()
        for low, high in zip(edges, edges[1:]):
            x = sheds[here][(percentile > low) & (percentile <= high)]
            rows.append(dict(season=season, percentile_above=low, percentile_to=high, run_days=len(x),
                             run_days_with_shedding=int(x.sum()), share=x.mean() if len(x) else np.nan))
    return pd.DataFrame(rows)


def main():
    p = argparse.ArgumentParser(description="the share of shedding inside the catalog's events")
    p.add_argument("series", type=Path)
    p.add_argument("shedding", type=Path)
    p.add_argument("run_years", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--runs", required=True)
    p.add_argument("--variant", default="base", help="the one model variant to check")
    add_set_argument(p)
    a = p.parse_args()
    runs = list(dict.fromkeys(r for r in a.runs.split(",") if r))
    spec = read_definitions(p, HERE / "definitions.toml", a.set)
    year = pd.read_csv(a.series / "historical.csv.gz", usecols=["year"]).year
    first, last = int(year.min()), int(year.max())
    try:
        shed = select(pd.read_csv(a.shedding), pd.read_csv(a.run_years), runs, a.variant, range(first, last + 1))
    except ValueError as e:
        raise SystemExit(str(e))
    cat = Catalog(a.series, runs, [], spec, add_reference=False)
    table, left, outside = shares(cat, shed)
    a.out.mkdir(parents=True, exist_ok=True)
    table.to_csv(a.out / "shedding_by_type.csv", index=False)
    left.to_csv(a.out / "shedding_unexplained.csv", index=False)
    by_level(cat, shed).to_csv(a.out / "shedding_by_level.csv", index=False)
    print(f"{len(shed)} hours with shedding ({outside} of them outside the catalog's days), "
          f"{shed[ZONES].sum().sum() / 1e6:.2f} TWh, in {len(runs)} runs of {last - first + 1} years")
    print(table.round(4).to_string(index=False))


if __name__ == "__main__":
    main()
