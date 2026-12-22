"""Build the weather-event catalog: the historical cold snaps, heat waves, droughts and high net loads, each paired with
the same dates in the warmed climates.

Usage, from the repository root, after extract.py (its docstring gives the commands):
  uv run --no-project --python 3.12 --with numpy==2.5.5 --with pandas==3.1.2 python \
      analysis/weather_events/catalog.py <series folder> <out folder> [--runs cp_rng/lc,cp_hh/min10]
      [--climates rcp85hotter_2020_2059,...] [--zones] [--set need.above=95 ...]

The series folder holds <climate>.csv.gz, extract.py's series, for historical and the warmed climates (by default every
one there), and capacity.csv.gz. README.md describes the method, and definitions.toml the events. Writes to the out
folder:
- thresholds.csv: every threshold, in the variable's units;
- weather_events.csv: the events of the fixed definitions, statewide and by zone;
- net_load_events.csv: the events of the need definition for each of --runs, statewide, and by zone with --zones;
- counts.csv: the number of events and event days of every type in each climate, by period of weather years and season;
- change.csv: for each run, climate and season, the change in the number of need events and of their days from the
  historical climate, split into the part from load alone (the warmed load with the historical wind, solar and hydro)
  and the rest.

A warmed climate replays the historical weather sequence forty years on. The catalog shows how an event changes with
warming and which events cross a threshold, not how often a weather pattern would occur in a warmer climate.
"""
import argparse
import tomllib
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import pandas as pd

HERE = Path(__file__).resolve().parent
ZONES = list("ABCDEFGHIJK")
AREAS = ["NY"] + ZONES
EST = 5                                     # hours that Eastern Standard Time is behind UTC
SHIFT = 40                                  # a warmed run's year y replays the weather of y - 40
MONTH_DAY = pd.date_range("2019-01-01", "2019-12-31").strftime("%m-%d")     # the model's year has no 29 February


@dataclass
class Block:
    """A few years of one climate's hourly series, in whole EST days: each day's first hour is 05:00 UTC."""
    year: np.ndarray                        # weather year of each day, as the file gives it
    day: np.ndarray                         # day of the model's year, 0-364
    temperature: np.ndarray                 # hours x areas, C; statewide, weighted by the zones' mean historical load
    load: np.ndarray                        # hours x areas, MW
    hydro: np.ndarray                       # hours x areas, MW
    cf: np.ndarray                          # hours x sites


def daily(x, how="mean"):
    return getattr(x.reshape(-1, 24, *x.shape[1:]), how)(axis=1)


def with_state(by_zone, weights=None):
    """Zonal columns with the state's value first: the sum, or the weighted mean."""
    state = by_zone.sum(axis=1) if weights is None else by_zone @ weights
    return np.column_stack([state, by_zone])


def read_hours(path, columns, years=4):
    """extract.py's series, `years` years at a time to save memory, in whole EST days.

    The first five hours, which belong to the day before, and the unfinished last day are left out.
    """
    kept, rows, first = None, 0, None
    with pd.read_csv(path, usecols=["year", "hour", *columns], chunksize=years * 8760) as chunks:
        for d in chunks:
            first = d.year.iloc[0] if first is None else first
            position = np.arange(rows, rows + len(d))
            if (d.hour.to_numpy() != position % 8760).any() or (d.year.to_numpy() != first + position // 8760).any() \
                    or d.isna().any(axis=None):
                raise ValueError(f"{path} does not hold whole consecutive years of 8,760 hours")
            d = d.iloc[EST:] if rows == 0 else pd.concat([kept, d])
            rows += len(position)
            whole = len(d) // 24 * 24
            kept = d.iloc[whole:]
            yield d.iloc[:whole]
    if rows % 8760:
        raise ValueError(f"{path} does not hold whole consecutive years of 8,760 hours")


def zonal(d, prefix):
    return d[[f"{prefix}_{z}" for z in ZONES]].to_numpy(float)


def mean_load_shares(path):
    """The zones' shares of the climate's mean load."""
    total = sum(zonal(d, "L").sum(axis=0) for d in read_hours(path, [f"L_{z}" for z in ZONES]))
    return total / total.sum()


def read_blocks(path, sites, load_shares):
    for d in read_hours(path, [f"{x}_{z}" for x in "TLH" for z in ZONES] + sites):
        first = np.arange(len(d) // 24) * 24
        yield Block(d.year.to_numpy()[first], d.hour.to_numpy()[first] // 24, with_state(zonal(d, "T"), load_shares),
                    with_state(zonal(d, "L")), with_state(zonal(d, "H")), d[sites].to_numpy("float32") / 1000)


def site_weights(capacity, run, sites, kinds):
    """MW at each site (rows) by area (columns) of a run's units of the given kinds."""
    c = capacity[(capacity.run == run) & capacity.kind.isin(kinds)]
    if c.empty:
        raise ValueError(f"capacity.csv.gz holds no {'/'.join(kinds)} units of {run}")
    w = c.pivot_table(index="site", columns="zone", values="mw", aggfunc="sum")
    w = w.reindex(index=sites, columns=ZONES).fillna(0.0).to_numpy()
    return with_state(w)


WIND, SOLAR = ("onshore", "offshore"), ("upv", "dpv")


def capacity_factor(cf, w):
    """Capacity-weighted mean capacity factor, hours x areas; NaN in areas without capacity."""
    with np.errstate(invalid="ignore", divide="ignore"):
        return cf @ w / w.sum(axis=0)


def events(mask, min_days=1):
    """The runs of at least min_days True values in a 1-D mask: the first index and the length of each."""
    edges = np.flatnonzero(np.diff(np.concatenate([[False], mask, [False]]).astype(int)))
    start, length = edges[::2], edges[1::2] - edges[::2]
    return start[length >= min_days], length[length >= min_days]


def event_days(mask, min_days):
    """The days x columns mask of days that belong to an event."""
    out = np.zeros_like(mask)
    for j in range(mask.shape[1]):
        for s, n in zip(*events(mask[:, j], min_days)):
            out[s:s + n, j] = True
    return out


def windows(x, start, length):
    """The sum of the 1-D array x over each event's days."""
    c = np.concatenate([[0.0], np.cumsum(x)])
    return c[start + length] - c[start]


@dataclass
class Fixed:
    """A fixed definition's threshold and spread by area, from the historical climate."""
    sign: int                               # 1 for values above the threshold, -1 for values below it
    months: list
    threshold: np.ndarray
    spread: np.ndarray                      # standard deviation of the daily values

    def excess(self, daily_values, months):
        """Standard deviations beyond the threshold; 0 on other days and out of season."""
        x = np.nan_to_num(self.sign * (daily_values - self.threshold) / self.spread, nan=-1.0)
        return np.where(np.isin(months, self.months)[:, None], np.maximum(x, 0.0), 0.0)


def fit_fixed(spec, daily_values, months):
    sign = 1 if "above" in spec else -1
    season = spec.get("months", list(range(1, 13)))
    x = daily_values[np.isin(months, season)]
    return Fixed(sign, season, np.percentile(x, spec["above" if sign == 1 else "below"], axis=0), x.std(axis=0))


def fixed_excess(definitions, fitted, values, months):
    """Each fixed type's daily excess, days x areas. A compound type's is its parts' mean on days when all exceed."""
    out = {t: fitted[t].excess(values[s["variable"]], months) for t, s in definitions.items() if "variable" in s}
    for t, s in definitions.items():
        if "both" in s:
            parts = np.stack([out[p] for p in s["both"]])
            out[t] = np.where((parts > 0).all(axis=0), parts.mean(axis=0), 0.0)
    return out


def need_levels(spec, net_load, months):
    """The need level (MW) on each day, by the day's season: days x columns, from the historical daily net load."""
    levels = np.full(net_load.shape, np.nan)
    for season in spec["seasons"].values():
        m = np.isin(months, season)
        levels[m] = np.percentile(net_load[m], spec["above"], axis=0)
    return levels


def season_names(spec, months):
    return np.array([next(s for s, ms in spec["seasons"].items() if m in ms) for m in months])


def split_change(spec, net, levels, seasons):
    """Events and event days by need in each season: historical, from load alone, the rest, and warmed.

    net holds four daily net loads (1-D): "historical"; "load", the warmed load less the historical wind, solar and
    hydro, which moves only the threshold that the load sets on their output; "renewables", the historical load less
    the warmed output; and "warmed". The two parts add up to the change exactly. moved_threshold_if_last is the first
    part when the renewable output changes before the load. An event counts in the season of its first day, and a day in
    its own.
    """
    rows = []
    for season in spec["seasons"]:
        n = {}
        for k, x in net.items():
            start, length = events(x > levels, spec["min_days"])
            during = np.concatenate([np.arange(s, s + d) for s, d in zip(start, length)] or [start])
            n[k] = np.array([(seasons[start] == season).sum(), (seasons[during] == season).sum()])
        for j, unit in enumerate(("events", "days")):
            rows.append(dict(season=season, unit=unit, historical=n["historical"][j],
                             moved_threshold=n["load"][j] - n["historical"][j], rest=n["warmed"][j] - n["load"][j],
                             warmed=n["warmed"][j], moved_threshold_if_last=n["warmed"][j] - n["renewables"][j]))
    return rows


def utc(first_year, day, hour):
    """The UTC time, in the original weather year, of an hour (0-23) of a day counted from the first."""
    position = np.asarray(day) * 24 + hour + EST
    return [f"{first_year + p // 8760}-{MONTH_DAY[p % 8760 // 24]} {p % 24:02d}:00:00" for p in position]


class Catalog:
    def __init__(self, series, runs, climates=None, definitions=None, add_reference=True):
        """add_reference: take the reference run's net load too, which the tables of events and the counts need."""
        self.spec = definitions or tomllib.loads((HERE / "definitions.toml").read_text())
        series, reference = Path(series), self.spec["reference_run"]
        capacity = pd.read_csv(series / "capacity.csv.gz")
        capacity["site"] = capacity.kind + "_" + capacity.bus.astype(str)
        sites = sorted(capacity.site.unique())
        self.runs = list(dict.fromkeys([reference, *runs] if add_reference else runs))
        if climates is None:
            climates = sorted(p.name.removesuffix(".csv.gz") for p in series.glob("rcp*.csv.gz"))
        self.warmed = climates
        wind, solar = (site_weights(capacity, reference, sites, k) for k in (WIND, SOLAR))
        fleet = [site_weights(capacity, r, sites, WIND + SOLAR) for r in self.runs]
        load_shares = mean_load_shares(series / "historical.csv.gz")
        self.c, historical = {}, []                     # historical: each block's statewide hourly load and net loads
        for name in ["historical", *self.warmed]:
            parts = []
            for i, block in enumerate(read_blocks(series / f"{name}.csv.gz", sites, load_shares)):
                part, load, net = self._daily(block, wind, solar, fleet)
                if name != "historical":
                    if i >= len(historical) or historical[i][0].shape != load.shape:
                        raise ValueError(f"{name} and historical do not have the same number of years")
                    part |= self._one_at_a_time(*historical[i], load, net)
                elif self.warmed:
                    historical.append((load, net))
                parts.append(part)
            c = {k: np.concatenate([p[k] for p in parts]) for k in parts[0]}
            c["net"] = c["net_" + self.spec["need"]["statistic"]]
            self.c[name] = c
            if name == "historical":
                self.years, self.days = c.pop("year"), c.pop("day")
            elif not np.array_equal(c.pop("year") - SHIFT, self.years) or not np.array_equal(c.pop("day"), self.days):
                raise ValueError(f"{name}'s days are not the historical days {SHIFT} years on")
        self.dates = pd.to_datetime([f"{y}-{MONTH_DAY[d]}" for y, d in zip(self.years, self.days)])
        self.months = self.dates.month.to_numpy()
        self.seasons = season_names(self.spec["need"], self.months)
        h = self.c["historical"]
        self.fitted = {t: fit_fixed(s, h[s["variable"]], self.months)
                       for t, s in self.spec["fixed"].items() if "variable" in s}
        shape = h["net"].shape
        self.levels = need_levels(self.spec["need"], h["net"].reshape(shape[0], -1), self.months).reshape(shape)
        for c in self.c.values():
            c["excess"] = fixed_excess(self.spec["fixed"], self.fitted, c, self.months)
            c["fixed"] = {t: event_days(x > 0, self.spec["fixed"][t]["min_days"]) for t, x in c["excess"].items()}
            over = c["net"] > self.levels
            c["need"] = np.stack([event_days(over[:, :, k], self.spec["need"]["min_days"])
                                  for k in range(shape[2])], axis=2)

    def _daily(self, b, wind, solar, fleet):
        """A block's daily values, days x areas (x runs), and its statewide hourly load and net loads (hours x runs)."""
        net = np.stack([b.load - b.cf @ w - b.hydro for w in fleet], axis=2)
        hour = lambda x: daily(x, "argmax").astype("int8")                  # the hour of the day's highest value
        d = dict(year=b.year, day=b.day, temperature=daily(b.temperature), wind=daily(capacity_factor(b.cf, wind)),
                 solar=daily(capacity_factor(b.cf, solar)), load=daily(b.load),
                 hottest=daily(b.temperature, "max"), hottest_hour=hour(b.temperature),
                 coldest=daily(b.temperature, "min"), coldest_hour=hour(-b.temperature),
                 net_mean=daily(net), net_max=daily(net, "max"), net_max_hour=hour(net))
        return d, b.load[:, 0], net[:, 0].copy()

    def _one_at_a_time(self, load_h, net_h, load_c, net_c):
        """The daily net loads of split_change when only the load, or only the renewable output, is the warmed one."""
        more, how = (load_c - load_h)[:, None], self.spec["need"]["statistic"]
        return dict(net_if_load=daily(net_h + more, how), net_if_renewables=daily(net_c - more, how))

    def thresholds(self):
        units = dict(temperature="C", wind="capacity factor", solar="capacity factor")
        rows = [dict(definition="fixed", type=t, season="", run="", area=a, threshold=f.threshold[j],
                     spread=f.spread[j], unit=units[self.spec["fixed"][t]["variable"]])
                for t, f in self.fitted.items() for j, a in enumerate(AREAS)]
        for season in self.spec["need"]["seasons"]:
            day = np.flatnonzero(self.seasons == season)[0]
            rows += [dict(definition="need", type="high_net_load", season=season, run=r, area=a,
                          threshold=self.levels[day, j, k], unit="MW")
                     for k, r in enumerate(self.runs) for j, a in enumerate(AREAS)]
        return pd.DataFrame(rows).dropna(subset="threshold")

    def rows(self, kind, area, run=None):
        """The events of one type, area and run: the historical ones, then those of each warmed climate that share no
        day with a historical one."""
        j, k = AREAS.index(area), self.runs.index(run or self.spec["reference_run"])
        need = kind == "high_net_load"
        found = {c: d["need"][:, j, k] if need else d["fixed"][kind][:, j] for c, d in self.c.items()}
        parts = []
        for origin, mask in found.items():
            start, length = events(mask)
            if origin != "historical":
                new = windows(found["historical"], start, length) == 0
                start, length = start[new], length[new]
            if len(start):
                parts.append(self._table(kind, area, run, j, k, origin, start, length, found))
        return pd.concat(parts, ignore_index=True) if parts else pd.DataFrame()

    def _table(self, kind, area, run, j, k, origin, start, length, found):
        need = kind == "high_net_load"
        last = start + length - 1
        d = self.c[origin]
        if not need and self.spec["fixed"][kind].get("variable") == "temperature":
            which = "hottest" if self.fitted[kind].sign > 0 else "coldest"
            value, hour = self.fitted[kind].sign * d[which][:, j], d[which + "_hour"][:, j]
        else:
            value, hour = d["net_max"][:, j, k], d["net_max_hour"][:, j, k]
        peak = np.array([s + np.argmax(value[s:s + n]) for s, n in zip(start, length)])
        t = pd.DataFrame(dict(type=kind, definition="need" if need else "fixed", area=area, run=run or "",
                              origin=origin, season=self.seasons[start], start=self.dates[start].strftime("%Y-%m-%d"),
                              end=self.dates[last].strftime("%Y-%m-%d"), days=length,
                              weather_year=self.dates[start].year, start_utc=utc(self.years[0], start, 0),
                              end_utc=utc(self.years[0], last, 23),
                              peak_utc=utc(self.years[0], peak, hour[peak].astype(int))))
        for name, c in self.c.items():
            label = name.split("_")[0]
            in_window = lambda x: windows(x, start, length)
            fixed = {u: in_window(m[:, j]) > 0 for u, m in c["fixed"].items()}
            meets_need = in_window(c["need"][:, j, k]) > 0
            own = in_window(found[name]) > 0
            meets_fixed = np.any(list(fixed.values()), axis=0) if need else own
            t[f"{label}.definitions"] = np.select([meets_fixed & meets_need, meets_fixed, meets_need],
                                                  ["fixed+need", "fixed", "need"], "none")
            t[f"{label}.types"] = ["+".join(u for u in fixed if fixed[u][i]) for i in range(len(start))]
            if need:                                        # GW above the level
                excess = np.maximum(c["net"][:, j, k] - self.levels[:, j, k], 0) / 1000
            else:
                excess = c["excess"][kind][:, j]
            t[f"{label}.days"] = in_window((excess > 0).astype(float)).astype(int)
            t[f"{label}.severity"] = in_window(excess).round(3)
            for column, x, digits in (("temperature_c", c["temperature"][:, j], 2), ("wind_cf", c["wind"][:, j], 4),
                                      ("solar_cf", c["solar"][:, j], 4), ("load_mw", c["load"][:, j], 0),
                                      ("net_load_mw", c["net_mean"][:, j, k], 0)):
                t[f"{label}.{column}"] = (in_window(x) / length).round(digits)
            t[f"{label}.net_load_peak_mw"] = [c["net_max"][s:s + n, j, k].max().round(0)
                                              for s, n in zip(start, length)]
            if not need:
                t[f"{label}.need_share"] = np.mean([in_window(c["need"][:, j, r]) > 0
                                                    for r in range(len(self.runs))], axis=0).round(3)
        t.insert(8, "severity", t[f"{origin.split('_')[0]}.severity"])
        return t

    def change(self):
        """split_change for every run and warmed climate, statewide."""
        h, rows = self.c["historical"], []
        for name in self.warmed:
            c = self.c[name]
            for k, r in enumerate(self.runs):
                net = dict(historical=h["net"][:, 0, k], load=c["net_if_load"][:, k],
                           renewables=c["net_if_renewables"][:, k], warmed=c["net"][:, 0, k])
                for row in split_change(self.spec["need"], net, self.levels[:, 0, k], self.seasons):
                    rows.append(dict(run=r, climate=name, **row))
        return pd.DataFrame(rows)

    def counts(self, zones=False):
        """Events and event days of every type in each climate, by period of weather years and by season.

        An event counts in the period and season of its first day, and a day in its own, so the counts of the periods
        and seasons add up to the climate's.
        """
        span, first, last = self.spec["period_years"], self.years[0], self.years[-1]
        rows = []
        for name, c in self.c.items():
            masks = [("fixed", t, "", a, m[:, j]) for t, m in c["fixed"].items() for j, a in enumerate(AREAS)]
            masks += [("need", "high_net_load", r, a, c["need"][:, j, k]) for k, r in enumerate(self.runs)
                      for j, a in enumerate(AREAS if zones else ["NY"])]
            later = 0 if name == "historical" else SHIFT
            for definition, kind, run, area, mask in masks:
                starts = np.zeros(len(mask), bool)
                starts[events(mask)[0]] = True
                for y in range(first, last + 1, span):
                    z = min(y + span - 1, last)
                    for season in self.spec["need"]["seasons"]:
                        here = (self.years >= y) & (self.years <= z) & (self.seasons == season)
                        rows.append(dict(definition=definition, type=kind, run=run, area=area, climate=name,
                                         weather_years=f"{y}-{z}", climate_years=f"{y + later}-{z + later}",
                                         season=season, days_in_period=here.sum(), events=starts[here].sum(),
                                         days=mask[here].sum()))
        return pd.DataFrame(rows)


def override(spec, settings):
    """Apply settings such as need.above=95 to the definitions, each key once."""
    keys = [s.partition("=")[0] for s in settings]
    if len(set(keys)) < len(keys):
        raise ValueError(f"--set gives {', '.join(sorted({k for k in keys if keys.count(k) > 1}))} more than once")
    for s in settings:
        path, _, value = s.partition("=")
        *folders, key = path.split(".")
        table = spec
        for f in folders:
            table = table.get(f, {})
        if key not in table:
            raise ValueError(f"definitions.toml has no {path}")
        try:
            table[key] = tomllib.loads(f"x = {value}")["x"]
        except tomllib.TOMLDecodeError as e:
            raise ValueError(f"--set {s}: the value must be TOML, with text in double quotes") from e
    return spec


def add_set_argument(parser):
    parser.add_argument("--set", nargs="+", action="extend", default=[], metavar="KEY=VALUE",
                        help="definitions to change, such as need.above=95; can be repeated")


def read_definitions(parser, path, settings):
    try:
        return override(tomllib.loads(path.read_text()), settings)
    except ValueError as e:
        parser.error(str(e))


def write_tables(path, tables):
    """Write tables with the same columns to one CSV file, one at a time, and return the number of rows."""
    rows = 0
    with open(path, "w", newline="") as f:
        for t in tables:
            if len(t):
                t.to_csv(f, index=False, header=rows == 0)
                rows += len(t)
    return rows


def main():
    p = argparse.ArgumentParser(description="the weather-event catalog")
    p.add_argument("series", type=Path)
    p.add_argument("out", type=Path)
    p.add_argument("--runs", default="", help="runs whose net load defines events, besides the reference run")
    p.add_argument("--climates", help="warmed climates (default: every rcp*.csv.gz in the series folder)")
    p.add_argument("--zones", action="store_true", help="also write each zone's need events and their counts")
    p.add_argument("--definitions", type=Path, default=HERE / "definitions.toml")
    add_set_argument(p)
    a = p.parse_args()
    spec = read_definitions(p, a.definitions, a.set)
    cat = Catalog(a.series, [r for r in a.runs.split(",") if r], a.climates.split(",") if a.climates else None, spec)
    a.out.mkdir(parents=True, exist_ok=True)
    cat.thresholds().to_csv(a.out / "thresholds.csv", index=False)
    weather = write_tables(a.out / "weather_events.csv", (cat.rows(t, z) for t in spec["fixed"] for z in AREAS))
    need = write_tables(a.out / "net_load_events.csv", (cat.rows("high_net_load", z, r) for r in cat.runs
                                                        for z in (AREAS if a.zones else ["NY"])))
    cat.counts(a.zones).to_csv(a.out / "counts.csv", index=False)
    cat.change().to_csv(a.out / "change.csv", index=False)
    print(f"{cat.dates[0]:%Y-%m-%d} to {cat.dates[-1]:%Y-%m-%d}: {weather} weather events, {need} net-load events of "
          f"{len(cat.runs)} runs, paired with {', '.join(cat.warmed) or 'no warmed climate'}")


if __name__ == "__main__":
    main()
