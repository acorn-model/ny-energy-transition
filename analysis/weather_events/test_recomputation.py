"""Recompute the catalog and the shedding shares of made-up series by a second method, and compare the results

The zones differ in temperature and load, and the sites in capacity factor and capacity. The recomputation works on
calendar time stamps and lists of days, and shares no code with catalog.py or check_shedding.py.
"""
import itertools
import tempfile
import unittest
from pathlib import Path

import numpy as np
import pandas as pd

import check_shedding
from catalog import Catalog

FIRST, YEARS = 1982, 6                      # catalog.py reads four years at a time, so this takes two blocks
ZONES = list("ABCDEFGHIJK")
AREAS = ["NY", *ZONES]
SITES = [("onshore", 1, "A"), ("onshore", 2, "D"), ("offshore", 3, "J"), ("upv", 4, "C"), ("dpv", 5, "K"),
         ("dpv", 6, "A")]
RUNS = {"cp_rng/lc": [4000, 2500, 9000, 5000, 6000, 900], "cp_hh/min10": [9000, 500, 3000, 12000, 2000, 2500]}
REFERENCE = "cp_rng/lc"
CLIMATES = ["historical", "rcp85hotter_2020_2059"]
# type: variable, sign, percentile, months, least days
FIXED = dict(cold_snap=("temperature", -1, 5, [11, 12, 1, 2, 3], 2),
             heat_wave=("temperature", 1, 95, [5, 6, 7, 8, 9], 2),
             wind_drought=("wind", -1, 10, range(1, 13), 1), solar_drought=("solar", -1, 10, range(1, 13), 1))
WINTER = [10, 11, 12, 1, 2, 3]


def persistent(n, memory, rng):
    """A daily series in which each day remembers part of the day before, repeated over the hours of EST days."""
    x, out = 0.0, []
    for e in rng.normal(size=n // 24 + 1):
        x = memory * x + e * np.sqrt(1 - memory ** 2)
        out.append(x)
    return np.repeat(out, 24)[19:n + 19]


def make(first, warming):
    """Hourly series; the warmed climate has the same weather, plus warming and some change in the capacity factors."""
    n = YEARS * 8760
    same, extra = np.random.default_rng(3), np.random.default_rng(4)
    season, hour = np.arange(n) % 8760 / 8760, np.arange(n) % 24
    d = dict(year=np.repeat(np.arange(first, first + YEARS), 8760), hour=np.tile(np.arange(8760), YEARS))
    weather = persistent(n, 0.7, same)
    weather[8760 + 24 * 278 + 5:8760 + 24 * 281 + 5] = 7        # heat in October and cold in April, which are out of
    weather[2 * 8760 + 24 * 98 + 5:2 * 8760 + 24 * 101 + 5] = -8    # season for heat waves and cold snaps
    for i, z in enumerate(ZONES):
        d[f"T_{z}"] = (9 - 0.3 * i - 13 * np.cos(2 * np.pi * (season - 0.05)) + (4 + 0.2 * i) * weather
                       + 3 * np.cos(2 * np.pi * (hour - 20) / 24) + 0.5 * same.normal(size=n)
                       + warming * (1 + 0.05 * i)).round(1)
    for i, z in enumerate(ZONES):
        t = d[f"T_{z}"]
        d[f"L_{z}"] = ((500 + 300 * i) * (1 + 0.03 * np.maximum(16 - t, 0) + 0.04 * np.maximum(t - 20, 0))).round()
    for z in ZONES:
        d[f"H_{z}"] = np.full(n, 2000 if z in "AD" else 5)
    for kind, bus, _ in SITES:
        w = persistent(n, 0.4, same) + (0.15 * persistent(n, 0.0, extra) if warming else 0)
        if kind in ("onshore", "offshore"):
            cf = 0.4 + 0.2 * w
        else:
            cf = np.maximum(np.cos(2 * np.pi * (hour - 17) / 24), 0) * (0.5 - 0.3 * np.cos(2 * np.pi * season)) \
                * (1 + 0.3 * w)
        d[f"{kind}_{bus}"] = (1000 * np.clip(cf, 0, 1)).round()
    return pd.DataFrame(d)


def groups(flags, least=1):
    """The unbroken runs of at least `least` true days, each a list of day numbers."""
    runs = [[i for i, _ in g] for flag, g in itertools.groupby(enumerate(flags), key=lambda x: bool(x[1])) if flag]
    return [g for g in runs if len(g) >= least]


class Recomputation:
    def __init__(self, series):
        stamps = pd.date_range(f"{FIRST}-01-01", f"{FIRST + YEARS - 1}-12-31 23:00", freq="h")
        self.stamps = stamps[~((stamps.month == 2) & (stamps.day == 29))]
        dates = (self.stamps - pd.Timedelta(hours=5)).normalize()
        # the hours before 05:00 UTC on 1 March belong to 28 February, since the series have no 29 February
        dates = dates.where(~((dates.month == 2) & (dates.day == 29)), dates - pd.Timedelta(days=1))
        size = pd.Series(1, dates).groupby(level=0).sum()
        self.dates = size.index[size == 24]
        self.hours = pd.Series(range(len(dates)), dates).groupby(level=0).agg(list)[self.dates].tolist()
        whole = sorted(itertools.chain(*self.hours))
        self.season = ["winter" if m in WINTER else "summer" for m in self.dates.month]
        load = series["historical"][[f"L_{z}" for z in ZONES]].iloc[whole].mean()
        weight = {z: load[f"L_{z}"] / load.sum() for z in ZONES}

        self.hourly, self.daily = {}, {}
        for c, d in series.items():
            x = {("temperature", "NY"): sum(weight[z] * d[f"T_{z}"] for z in ZONES)}
            x[("load", "NY")] = sum(d[f"L_{z}"] for z in ZONES)
            for z in ZONES:
                x["temperature", z], x["load", z] = d[f"T_{z}"], d[f"L_{z}"]
            for a in AREAS:
                for v, kinds in (("wind", ("onshore", "offshore")), ("solar", ("upv", "dpv"))):
                    x[v, a] = self.output(d, REFERENCE, a, kinds) / self.capacity(REFERENCE, a, kinds)
                for r in RUNS:
                    water = sum(d[f"H_{z}"] for z in (ZONES if a == "NY" else [a]))
                    x[r, a] = x["load", a] - self.output(d, r, a) - water
            self.hourly[c] = {k: np.asarray(v, float) for k, v in x.items()}
            self.daily[c] = {k: np.array([v[h].mean() for h in self.hours]) for k, v in self.hourly[c].items()}
        for r in RUNS:                          # the net load if only the load, or only the output, is the warmed one
            h, w = (self.hourly[c] for c in CLIMATES)
            more = w["load", "NY"] - h["load", "NY"]
            for name, v in (("load", h[r, "NY"] + more), ("renewables", w[r, "NY"] - more)):
                self.daily[name] = self.daily.get(name, {}) | {(r, "NY"): np.array([v[i].mean() for i in self.hours])}

        self.excess, self.threshold = {}, {}    # (climate, type, area[, run]): each day's distance beyond the threshold
        for a in AREAS:
            for t, (v, sign, p, months, _) in FIXED.items():
                own = [m in months for m in self.dates.month]
                h = self.daily["historical"][v, a]
                self.threshold[t, a] = np.percentile(h[own], p)
                for c in CLIMATES:
                    x = sign * (self.daily[c][v, a] - self.threshold[t, a]) / h[own].std()
                    self.excess[c, t, a] = np.where(own & (x > 0), x, 0)
            for c in CLIMATES:
                x, y = self.excess[c, "wind_drought", a], self.excess[c, "solar_drought", a]
                self.excess[c, "wind_solar_drought", a] = np.array(
                    [(i + j) / 2 if i > 0 and j > 0 else 0 for i, j in zip(x, y)])
            for r in RUNS:
                h = self.daily["historical"][r, a]
                for s in ("winter", "summer"):
                    self.threshold["high_net_load", a, r, s] = np.percentile(h[[x == s for x in self.season]], 90)
                level = np.array([self.threshold["high_net_load", a, r, s] for s in self.season])
                for c in (*CLIMATES, "load", "renewables") if a == "NY" else CLIMATES:
                    self.excess[c, "high_net_load", a, r] = np.maximum(self.daily[c][r, a] - level, 0) / 1000

    @staticmethod
    def output(d, run, area, kinds=("onshore", "offshore", "upv", "dpv")):
        return sum((mw * d[f"{k}_{b}"] / 1000 for (k, b, z), mw in zip(SITES, RUNS[run])
                    if k in kinds and area in ("NY", z)), start=0 * d.hour)

    @staticmethod
    def capacity(run, area, kinds):
        return sum(mw for (k, _, z), mw in zip(SITES, RUNS[run]) if k in kinds and area in ("NY", z)) or np.nan

    def events(self, climate, kind, area, run=None):
        key = (climate, kind, area) + ((run,) if run else ())
        return groups(self.excess[key] > 0, FIXED[kind][4] if kind in FIXED else 1)

    def types(self, climate, area, days):
        """The fixed types that have an event on any of the days."""
        return [t for t in (*FIXED, "wind_solar_drought")
                if any(set(days) & set(e) for e in self.events(climate, t, area))]

    def meets_need(self, climate, area, run, days):
        return any(self.excess[climate, "high_net_load", area, run][i] > 0 for i in days)

    def rows(self, kind, area, run=None):
        """The catalog's rows for a type, area and run."""
        seen, out = set(), []
        for origin in CLIMATES:
            for e in self.events(origin, kind, area, run):
                if origin == "historical":
                    seen |= set(e)
                elif seen & set(e):
                    continue
                hours = list(itertools.chain(*(self.hours[i] for i in e)))
                v, sign = (FIXED[kind][0], FIXED[kind][1]) if kind in ("cold_snap", "heat_wave") else (
                    run or REFERENCE, 1)
                peak = max(hours, key=lambda i: sign * self.hourly[origin][v, area][i])
                row = dict(type=kind, area=area, run=run or "", origin=origin, season=self.season[e[0]],
                           start=str(self.dates[e[0]].date()), end=str(self.dates[e[-1]].date()), days=len(e),
                           weather_year=self.dates[e[0]].year, start_utc=str(self.stamps[hours[0]]),
                           end_utc=str(self.stamps[hours[-1]]), peak_utc=str(self.stamps[peak]))
                for c in CLIMATES:
                    label, d = c.split("_")[0], self.daily[c]
                    types, need = self.types(c, area, e), self.meets_need(c, area, run or REFERENCE, e)
                    fixed = bool(types) if run else kind in types
                    x = self.excess[(c, kind, area) + ((run,) if run else ())][e]
                    row |= {f"{label}.definitions": "+".join(["fixed"] * fixed + ["need"] * need) or "none",
                            f"{label}.types": "+".join(types), f"{label}.days": int((x > 0).sum()),
                            f"{label}.severity": x.sum(), f"{label}.temperature_c": d["temperature", area][e].mean(),
                            f"{label}.wind_cf": d["wind", area][e].mean(),
                            f"{label}.solar_cf": d["solar", area][e].mean(),
                            f"{label}.load_mw": d["load", area][e].mean(),
                            f"{label}.net_load_mw": d[run or REFERENCE, area][e].mean(),
                            f"{label}.net_load_peak_mw": self.hourly[c][run or REFERENCE, area][hours].max()}
                    if not run:
                        row[f"{label}.need_share"] = np.mean([self.meets_need(c, area, r, e) for r in RUNS])
                    if c == origin:
                        row["severity"] = x.sum()
                out.append(row)
        return out


class RecomputationTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        folder = Path(cls.tmp.name)
        series = {"historical": make(FIRST, 0.0), "rcp85hotter_2020_2059": make(FIRST + 40, 3.0)}
        for name, d in series.items():
            d.to_csv(folder / f"{name}.csv.gz", index=False)
        pd.DataFrame([dict(run=r, kind=k, bus=b, zone=z, mw=mw) for r, c in RUNS.items()
                      for (k, b, z), mw in zip(SITES, c)]).to_csv(folder / "capacity.csv.gz", index=False)
        cls.cat, cls.other = Catalog(folder, ["cp_hh/min10"]), Recomputation(series)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def compare_rows(self, kind, area, run=None):
        got, want = self.cat.rows(kind, area, run), self.other.rows(kind, area, run)
        self.assertEqual(len(got), len(want))
        for g, w in zip(got.to_dict("records"), want):
            self.assertEqual(set(w) | {"definition"}, set(g))
            for k, x in w.items():
                if isinstance(x, (float, np.floating)):     # the catalog rounds
                    near = 0.51 if k.endswith("_mw") else 0.0051 if k.endswith("temperature_c") else 0.00051
                    self.assertTrue(abs(g[k] - x) < near or (np.isnan(x) and np.isnan(g[k])), (k, g[k], x))
                else:
                    self.assertEqual(g[k], x, k)

    def test_rows(self):
        for kind in (*FIXED, "wind_solar_drought"):
            for area in ("NY", "A", "K"):
                with self.subTest(kind=kind, area=area):
                    self.compare_rows(kind, area)
        for run in RUNS:
            for area in ("NY", "J"):
                with self.subTest(run=run, area=area):
                    self.compare_rows("high_net_load", area, run)

    def test_thresholds(self):
        table = self.cat.thresholds()
        want = {k: v for k, v in self.other.threshold.items() if not np.isnan(v)}
        self.assertEqual(len(table), len(want))
        for x in table.itertuples():
            key = (x.type, x.area) + ((x.run, x.season) if x.run else ())
            self.assertAlmostEqual(x.threshold, want[key], 2 if x.unit == "MW" else 6)

    def test_change(self):
        table = self.cat.change()
        self.assertEqual(len(table), len(RUNS) * 2 * 2)
        for x in table.itertuples():
            n = {}
            for c in (*CLIMATES, "load", "renewables"):
                e = self.other.events(c, "high_net_load", "NY", x.run)
                days = [g[0] for g in e] if x.unit == "events" else list(itertools.chain(*e))
                n[c] = sum(self.other.season[i] == x.season for i in days)
            historical, warmed = (n[c] for c in CLIMATES)
            self.assertEqual((x.historical, x.moved_threshold, x.rest, x.warmed, x.moved_threshold_if_last),
                             (historical, n["load"] - historical, warmed - n["load"], warmed, warmed - n["renewables"]))

    def test_counts(self):
        table = self.cat.counts(zones=True)
        self.assertEqual(len(table), 2 * (5 + len(RUNS)) * len(AREAS) * 2)
        for x in table.itertuples():                        # six years are one period
            e = self.other.events(x.climate, x.type, x.area, x.run or None)
            here = [s == x.season for s in self.other.season]
            self.assertEqual((x.events, x.days, x.days_in_period),
                             (sum(here[g[0]] for g in e), sum(here[i] for i in itertools.chain(*e)), sum(here)), x)

    def test_shedding(self):
        """Shares of random shedding, by type; and how often days shed, by the percentile of their net load."""
        rng, o, historical = np.random.default_rng(5), self.other, CLIMATES[0]
        at = rng.choice(YEARS * 8760, 600, replace=False)
        shed = pd.DataFrame(dict(run=rng.choice(list(RUNS), 600), year=FIRST + at // 8760, hour=at % 8760))
        for z in ZONES:
            shed[z] = np.where(rng.random(600) < 0.2, rng.exponential(100, 600).round(1), 0.0)
        shed = shed[shed[ZONES].sum(axis=1) > 0]
        day_of = {h: i for i, hours in enumerate(o.hours) for h in hours}
        flags, mwh = [], []                                 # for each hour, the types that it is inside
        member = {(t, a): {i for e in o.events(historical, t, a) for i in e}
                  for t in (*FIXED, "wind_solar_drought") for a in AREAS}
        need = {(r, a): {i for e in o.events(historical, "high_net_load", a, r) for i in e}
                for r in RUNS for a in AREAS}
        any_fixed = {a: set().union(*(member[t, a] for t in (*FIXED, "wind_solar_drought"))) for a in AREAS}
        for x in shed.to_dict("records"):
            i, zones = day_of.get((x["year"] - FIRST) * 8760 + x["hour"]), [z for z in ZONES if x[z] > 0]
            if i is None:
                continue
            f = {t for t in (*FIXED, "wind_solar_drought") if i in member[t, "NY"]}
            f |= {"any fixed"} if f else set()
            if i in need[x["run"], "NY"]:
                f |= {"high_net_load"} | (set() if f else {"high_net_load, no fixed"})
            f |= set() if f else {"none"}
            f |= {"cold_snap, in a shedding zone"} if any(i in member["cold_snap", z] for z in zones) else set()
            f |= {"any fixed, in a shedding zone"} if any(i in any_fixed[z] for z in zones) else set()
            f |= {"high_net_load, in a shedding zone"} if any(i in need[x["run"], z] for z in zones) else set()
            flags.append(f)
            mwh.append(sum(x[z] for z in ZONES))
        table, left, outside = check_shedding.shares(self.cat, shed)
        self.assertEqual(outside, len(shed) - len(flags))
        self.assertEqual(len(left), sum("none" in f for f in flags))
        self.assertEqual(len(table), 12)
        n = len(o.dates)
        days = {t: len(member[t, "NY"]) / n for t in (*FIXED, "wind_solar_drought")}
        days |= {"any fixed": len(any_fixed["NY"]) / n,
                 "high_net_load": np.mean([len(need[r, "NY"]) for r in RUNS]) / n,
                 "high_net_load, no fixed": np.mean([len(need[r, "NY"] - any_fixed["NY"]) for r in RUNS]) / n,
                 "none": 1 - np.mean([len(need[r, "NY"] | any_fixed["NY"]) for r in RUNS]) / n,
                 "cold_snap, in a shedding zone": np.mean([len(member["cold_snap", z]) for z in ZONES]) / n,
                 "any fixed, in a shedding zone": np.mean([len(any_fixed[z]) for z in ZONES]) / n,
                 "high_net_load, in a shedding zone": np.mean([len(need[r, z]) for r in RUNS for z in ZONES]) / n}
        for x in table.itertuples():
            inside = [x.type in f for f in flags]
            self.assertEqual(x.hours, sum(inside), x.type)
            self.assertAlmostEqual(x.hours_share, np.mean(inside), 9, x.type)
            self.assertAlmostEqual(x.mwh_share, sum(m for m, i in zip(mwh, inside) if i) / sum(mwh), 9, x.type)
            self.assertAlmostEqual(x.days_share, days[x.type], 9, x.type)

        sheds = {(x.run, day_of.get((x.year - FIRST) * 8760 + x.hour)) for x in shed.itertuples()}
        for x in check_shedding.by_level(self.cat, shed).itertuples():
            here = [i for i, s in enumerate(o.season) if s == x.season]
            band = []
            for r in RUNS:
                net = o.daily[historical][r, "NY"]
                order = np.sort(net[here])
                band += [(r, i) for i in here
                         if x.percentile_above < 100 * np.searchsorted(order, net[i], "right") / len(here)
                         <= x.percentile_to]
            self.assertEqual((x.run_days, x.run_days_with_shedding), (len(band), len(sheds & set(band))))


if __name__ == "__main__":
    unittest.main()
