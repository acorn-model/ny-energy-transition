"""Tests on small made-up series: see README.md for the command"""
import io
import json
import re
import subprocess
import sys
import tempfile
import tomllib
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

import numpy as np
import pandas as pd

import catalog
import check_shedding
from catalog import EST, ZONES, Catalog, events, split_change

YEARS = 3                                   # 1983-1985, with the leap year 1984
SITES = [("onshore", 1, "A"), ("offshore", 2, "J"), ("upv", 3, "C")]
COLD = 365 + 58                             # the days from 28 February to 2 March 1984 in the model's calendar
HOT = 365 + 200


def series(first_year, warming=0.0, load_per_degree=0.0):
    """Three years of hourly series with a cold snap, a heat wave and a two-day wind drought planted in them."""
    n = YEARS * 8760
    rng = np.random.default_rng(1)
    noise = np.repeat(rng.normal(size=n // 24 + 1), 24)[:n]
    day = (np.arange(n) - EST) // 24
    t = 10 - 12 * np.cos(2 * np.pi * (np.arange(n) % 8760) / 8760) + noise
    t[(day >= COLD) & (day < COLD + 3)] = -30.0
    t[day == COLD + 1] -= (np.arange(n)[day == COLD + 1] % 24 == 12)      # the coldest hour, at 12:00 UTC
    t[(day >= HOT) & (day < HOT + 4)] = 35.0
    t += warming
    d = pd.DataFrame(dict(year=np.repeat(np.arange(first_year, first_year + YEARS), 8760),
                          hour=np.tile(np.arange(8760), YEARS)))
    for z in ZONES:
        d[f"T_{z}"] = t.round(1)
    for z in ZONES:
        d[f"L_{z}"] = 1000 + 20 * np.abs(t - warming - 15).round() + load_per_degree * warming
    for z in ZONES:
        d[f"H_{z}"] = 10
    wind = np.where((day >= 40) & (day < 42), 5, 300 + 50 * noise).round()
    d["onshore_1"], d["offshore_2"], d["upv_3"] = wind, wind, 150 + (20 * noise).round()
    return d


def write(folder, name, d):
    d.to_csv(folder / f"{name}.csv.gz", index=False)


def capacity(folder, runs=("cp_rng/lc", "cp_hh/min10")):
    rows = [dict(run=r, kind=k, bus=b, zone=z, mw=1000 * (1 + i)) for i, r in enumerate(runs) for k, b, z in SITES]
    pd.DataFrame(rows).to_csv(folder / "capacity.csv.gz", index=False)


class CatalogTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.folder = Path(cls.tmp.name)
        write(cls.folder, "historical", series(1983))
        write(cls.folder, "rcp85hotter_2020_2059", series(2023, warming=6.0, load_per_degree=50.0))
        capacity(cls.folder)
        cls.cat = Catalog(cls.folder, ["cp_hh/min10"])

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_events_are_unbroken_runs_of_at_least_min_days(self):
        mask = np.array([1, 1, 0, 1, 0, 1, 1, 1], bool)
        self.assertEqual([x.tolist() for x in events(mask)], [[0, 3, 5], [2, 1, 3]])
        self.assertEqual([x.tolist() for x in events(mask, 3)], [[5], [3]])
        self.assertEqual(len(events(np.zeros(5, bool))[0]), 0)

    def test_cold_snap_across_the_leap_day(self):
        e = self.cat.rows("cold_snap", "NY")
        e = e[e.severity == e.severity.max()].iloc[0]
        self.assertEqual((e.start, e.end, e.days, e.weather_year), ("1984-02-28", "1984-03-02", 3, 1984))
        self.assertEqual(str(e.start_utc), "1984-02-28 05:00:00")
        self.assertEqual(str(e.end_utc), "1984-03-03 04:00:00")
        self.assertEqual(str(e.peak_utc), "1984-03-01 12:00:00")
        self.assertEqual(e.season, "winter")

    def test_heat_wave_is_paired_by_date(self):
        e = self.cat.rows("heat_wave", "NY")
        planted = e[e.origin == "historical"].sort_values("severity").iloc[-1]
        self.assertEqual(planted.days, 4)
        self.assertAlmostEqual(planted["rcp85hotter.temperature_c"] - planted["historical.temperature_c"], 6.0, 2)
        self.assertEqual(planted["rcp85hotter.days"], 4)
        self.assertGreater(planted["rcp85hotter.severity"], planted["historical.severity"])
        new = e[e.origin != "historical"]                       # events only in the warmed climate
        self.assertGreater(len(new), 0)
        self.assertFalse(new["historical.definitions"].str.contains("fixed").any())
        self.assertTrue((new["rcp85hotter.days"] == new.days).all())
        self.assertTrue(new.weather_year.between(1983, 1985).all())

    def test_thresholds_come_from_the_historical_climate(self):
        h = self.cat.c["historical"]["temperature"][:, 0]
        warm = np.isin(self.cat.months, [5, 6, 7, 8, 9])
        self.assertAlmostEqual(self.cat.fitted["heat_wave"].threshold[0], np.percentile(h[warm], 95))
        alone = Catalog(self.folder, [], [])
        self.assertEqual(alone.fitted["cold_snap"].threshold[0], self.cat.fitted["cold_snap"].threshold[0])

    def test_a_uniform_load_rise_only_moves_the_threshold(self):
        change = self.cat.change()
        self.assertTrue((change["rest"] == 0).all())
        self.assertTrue((change.historical + change.moved_threshold + change["rest"] == change.warmed).all())
        self.assertGreater(change[change.unit == "days"].moved_threshold.min(), 0)

    def test_split_separates_load_from_renewable_output(self):
        spec = dict(seasons=dict(all=[]), min_days=1)
        net = dict(historical=[0, 0, 2], load=[2, 2, 2], renewables=[0, 0, 0], warmed=[2, 0, 0])
        rows = split_change(spec, {k: np.array(v) for k, v in net.items()}, np.ones(3), np.array(["all"] * 3))
        days = next(r for r in rows if r["unit"] == "days")
        self.assertEqual([days[k] for k in ("historical", "moved_threshold", "rest", "warmed")], [1, 2, -2, 1])
        self.assertEqual(days["moved_threshold_if_last"], 1)

    def test_compound_drought_needs_both(self):
        parts = self.cat.c["historical"]["excess"]
        both = (parts["wind_drought"] > 0) & (parts["solar_drought"] > 0)
        np.testing.assert_array_equal(parts["wind_solar_drought"] > 0, both)

    def test_zones_without_capacity_have_no_droughts(self):
        self.assertTrue(self.cat.rows("wind_drought", "K").empty)
        self.assertFalse(self.cat.rows("wind_drought", "A").empty)

    def test_net_load_is_load_less_wind_solar_and_hydro(self):
        d = series(1983).iloc[EST:EST + 24]
        load = sum(d[f"L_{z}"] - d[f"H_{z}"] for z in ZONES)
        output = 2000 * (d.onshore_1 + d.offshore_2 + d.upv_3) / 1000
        self.assertAlmostEqual(self.cat.c["historical"]["net_mean"][0, 0, 1], (load - output).mean(), 2)

    def test_definitions_met_in_each_climate(self):
        e = self.cat.rows("cold_snap", "NY")
        self.assertTrue(e["historical.definitions"].str.startswith("fixed").all())
        lost = e[e["rcp85hotter.days"] == 0]
        self.assertFalse(lost["rcp85hotter.definitions"].str.contains("fixed").any())

    def test_gaps_in_the_series_are_refused(self):
        d = series(1983)
        swapped = d.assign(hour=d.hour.replace({100: 101, 101: 100}))
        for name, wrong in (("an hour", d.drop(index=100)), ("two hours swapped", swapped),
                            ("a year", d[d.year != 1984]), ("the last day", d.iloc[:-24]),
                            ("a value", d.assign(T_A=d.T_A.where(d.index != 100)))):
            with self.subTest(name), tempfile.TemporaryDirectory() as t:
                write(Path(t), "historical", wrong)
                capacity(Path(t))
                with self.assertRaisesRegex(ValueError, "whole consecutive years"):
                    Catalog(t, [], [])

    def test_climates_must_replay_the_same_years(self):
        with tempfile.TemporaryDirectory() as t:
            write(Path(t), "historical", series(1983))
            write(Path(t), "rcp45cooler_2020_2059", series(2024))
            capacity(Path(t))
            with self.assertRaises(ValueError):
                Catalog(t, [])

    def test_shedding_shares(self):
        hour = (COLD - 365) * 24 + EST                          # the first hour of the planted cold snap
        rows = [("cp_rng/lc", 1984, hour, 30.0), ("cp_rng/lc", 1984, hour - 1, 10.0), ("cp_hh/min10", 1983, 0, 5.0)]
        shed = pd.DataFrame([dict(run=r, climate="historical", year=y, hour=h, **{z: 0.0 for z in ZONES} | {"C": mw})
                             for r, y, h, mw in rows])
        table, left, outside = check_shedding.shares(self.cat, shed)
        table = table.set_index("type")
        self.assertEqual(outside, 1)    # 00:00 UTC on 1 January 1983 is in 1982 in New York
        self.assertAlmostEqual(table.mwh_share["cold_snap"], 0.75)
        self.assertAlmostEqual(table.hours_share["cold_snap"], 0.5)
        self.assertTrue((left.zones == "C").all())
        by_level = check_shedding.by_level(self.cat, shed)
        self.assertEqual(by_level.run_days_with_shedding.sum(), 2)
        self.assertEqual(by_level.run_days.sum(), 2 * len(self.cat.dates))

    def test_overrides(self):
        spec = catalog.override({"need": {"above": 90}}, ["need.above=95"])
        self.assertEqual(spec["need"]["above"], 95)
        for wrong in (["need.abve=95"], ["ned.above=95"], ["need.above"], ["need.statistic=max"],
                      ["need.above=95", "need.above=80"]):
            with self.subTest(wrong), self.assertRaises(ValueError):
                catalog.override({"need": {"above": 90, "statistic": "mean"}}, wrong)

    def test_an_event_counts_in_the_season_of_its_first_day_and_a_day_in_its_own(self):
        spec = dict(seasons=dict(winter=[], summer=[]), min_days=1)
        x = np.array([0, 2, 2, 2])
        rows = split_change(spec, dict(historical=x, load=x, renewables=x, warmed=x), np.ones(4),
                            np.array(["winter", "winter", "summer", "summer"]))
        self.assertEqual({(r["season"], r["unit"]): r["warmed"] for r in rows},
                         {("winter", "events"): 1, ("winter", "days"): 1,
                          ("summer", "events"): 0, ("summer", "days"): 2})

    def test_events_shorter_than_min_days_are_left_out(self):
        specs = [catalog.override(tomllib.loads((catalog.HERE / "definitions.toml").read_text()), s)
                 for s in (["fixed.heat_wave.min_days=1", "need.min_days=1"], ["need.min_days=3"])]
        one, more = (Catalog(self.folder, [], [], s).c["historical"] for s in specs)
        for mask, longer, least in ((one["fixed"]["heat_wave"][:, 0], more["fixed"]["heat_wave"][:, 0], 2),
                                    (one["need"][:, 0, 0], more["need"][:, 0, 0], 3)):
            padded = "".join("x" if d else " " for d in mask)
            want = "".join(w if len(w) >= least else " " * len(w) for w in re.findall("x+| +", padded))
            self.assertNotEqual(padded, want)
            self.assertEqual("".join("x" if d else " " for d in longer), want)

    def test_counts_by_period_add_up_to_the_events(self):
        spec = catalog.override(tomllib.loads((catalog.HERE / "definitions.toml").read_text()), ["period_years=2"])
        cat = Catalog(self.folder, [], definitions=spec)
        n = cat.counts()
        self.assertEqual(list(zip(n.climate, n.weather_years, n.climate_years))[:3:2],
                         [("historical", "1983-1984", "1983-1984"), ("historical", "1985-1985", "1985-1985")])
        self.assertEqual(set(n[n.climate != "historical"].climate_years), {"2023-2024", "2025-2025"})
        for name, c in cat.c.items():
            dark = n[(n.climate == name) & (n.type == "solar_drought") & (n.area == "NY")]
            mask = c["fixed"]["solar_drought"][:, 0]
            self.assertEqual((dark.events.sum(), dark.days.sum(), dark.days_in_period.sum()),
                             (len(events(mask)[0]), mask.sum(), len(mask)))
            here = mask & (cat.dates.year == 1985)
            self.assertEqual(dark[dark.weather_years == "1985-1985"].days.sum(), here.sum())
            self.assertGreater(here.sum(), 0)

    def test_series_must_have_the_sites_of_every_run(self):
        with tempfile.TemporaryDirectory() as t:
            write(Path(t), "historical", series(1983).drop(columns="upv_3"))
            capacity(Path(t))
            with self.assertRaisesRegex(ValueError, "upv_3"):
                Catalog(t, [], [])


def command(module, *args):
    """Run a script's main() with these arguments."""
    with mock.patch.object(sys, "argv", [module.__name__, *map(str, args)]), redirect_stdout(io.StringIO()):
        module.main()


class CommandTest(unittest.TestCase):
    """The scripts from the command line, on the historical series of three years and two runs."""
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder, self.out = Path(tmp.name), Path(tmp.name) / "out"
        write(self.folder, "historical", series(1983))
        capacity(self.folder)
        shed = dict(variant="base", climate="historical", year=1984, hour=(COLD - 365) * 24 + EST)
        shed |= {z: 0.0 for z in ZONES}
        self.shed = pd.DataFrame([shed | dict(run="cp_hh/min10", C=30.0), shed | dict(run="cp_rng/lc", A=10.0),
                                  shed | dict(run="cp_hh/min10", variant="rng_gas", hour=7000, C=500.0)])
        self.years = pd.DataFrame([dict(run=r, variant=v, climate="historical", year=y, unserved_mwh=0.0)
                                   for r in ("cp_hh/min10", "cp_rng/lc") for v in ("base", "rng_gas")
                                   for y in (1983, 1984, 1985)])
        for x in self.shed.itertuples():
            here = (self.years.run == x.run) & (self.years.variant == x.variant) & (self.years.year == x.year)
            self.years.loc[here, "unserved_mwh"] = x.A + x.C

    def check(self, *args, runs="cp_hh/min10"):
        write(self.folder, "shedding", self.shed)
        self.years.to_csv(self.folder / "run_years.csv", index=False)
        command(check_shedding, self.folder, self.folder / "shedding.csv.gz", self.folder / "run_years.csv", self.out,
                "--runs", runs, *args)
        return (pd.read_csv(self.out / f"shedding_by_{x}.csv") for x in ("type", "level"))

    def test_set_can_be_repeated(self):
        for settings in (["--set", "need.above=50", "--set", "fixed.cold_snap.min_days=9"],
                         ["--set", "need.above=50", "fixed.cold_snap.min_days=9"]):
            with self.subTest(settings):
                command(catalog, self.folder, self.out, *settings)
                n = pd.read_csv(self.out / "counts.csv").groupby("type").days.sum()
                self.assertAlmostEqual(n["high_net_load"] / (3 * 365 - 1), 0.5, 2)
                self.assertEqual(n["cold_snap"], 0)
                by_type, _ = self.check(*settings)
                by_type = by_type.set_index("type").days_share
                self.assertAlmostEqual(by_type["high_net_load"], 0.5, 2)
                self.assertEqual(by_type["cold_snap"], 0)

    def test_one_key_set_twice_is_refused(self):
        with redirect_stderr(io.StringIO()) as message, self.assertRaises(SystemExit):
            command(catalog, self.folder, self.out, "--set", "need.above=50", "--set", "need.above=95")
        self.assertIn("need.above more than once", message.getvalue())

    def test_catalog_writes_every_table(self):
        command(catalog, self.folder, self.out, "--runs", "cp_hh/min10", "--zones")
        counts = pd.read_csv(self.out / "counts.csv")
        for name in ("weather_events", "net_load_events"):
            rows = pd.read_csv(self.out / f"{name}.csv", keep_default_na=False)
            kinds = counts[counts.type.isin(rows.type)]
            self.assertEqual(len(rows), kinds.events.sum())             # with the historical climate alone
            self.assertEqual(rows.days.astype(int).sum(), kinds.days.sum())
            self.assertEqual(set(rows.area), set(kinds[kinds.events > 0].area))

    def test_only_the_runs_asked_for_count(self):
        n = 3 * 365 - 1
        by_type, by_level = self.check()
        self.assertEqual((by_type.mwh[0], by_level.run_days.sum()), (30.0, n))
        by_type, by_level = self.check(runs="cp_hh/min10,cp_rng/lc")
        self.assertEqual((by_type.mwh[0], by_level.run_days.sum()), (40.0, 2 * n))

    def test_one_variant_at_a_time(self):
        by_type, by_level = self.check("--variant", "rng_gas")
        by_type = by_type.set_index("type")
        self.assertEqual((by_type.mwh["cold_snap"], by_level.run_days_with_shedding.sum()), (0.0, 1))

    def test_missing_run_years_are_named(self):
        self.years = self.years.drop(index=self.years.index[(self.years.year == 1985) & (self.years.variant == "base")])
        with self.assertRaisesRegex(SystemExit, "cp_hh/min10 1985, cp_rng/lc 1985"):
            self.check(runs="cp_hh/min10,cp_rng/lc")
        with self.assertRaisesRegex(SystemExit, "3 run-years.*cp_hh/min20 1983"):
            self.check("--variant", "rng_gas", runs="cp_hh/min10,cp_hh/min20")

    def test_the_shedding_file_must_hold_the_energy_of_each_run_year(self):
        self.shed = self.shed[self.shed.run != "cp_hh/min10"]
        with self.assertRaisesRegex(SystemExit, "cp_hh/min10 1984"):
            self.check()
        self.shed = pd.concat([self.shed, self.shed])
        with self.assertRaisesRegex(SystemExit, "twice"):
            self.check(runs="cp_rng/lc")


class ExtractTest(unittest.TestCase):
    def run_script(self, *args):
        script = Path(__file__).with_name("extract.py")
        return subprocess.run([sys.executable, str(script), *map(str, args)], capture_output=True, text=True)

    def test_series_capacity_and_shedding(self):
        with tempfile.TemporaryDirectory() as t:
            root, stamps = Path(t), pd.date_range("2019-01-01", periods=8760, freq="h")
            shared, run = root / "time_series/historical/shared", root / "time_series/historical/runs/cp_rng/lc"
            gen = root / "runs/cp_rng/lc/config/gen"
            for f in (shared, run, gen):
                f.mkdir(parents=True)
            frame = lambda columns, x: pd.DataFrame(
                {"datetime": stamps, **{c: x * (i + 1) for i, c in enumerate(columns)}})
            frame(ZONES, 1.0).to_csv(shared / "temperature_1983.csv", index=False)
            for k, name in enumerate(("baseline", "resstock", "comstock", "ev")):
                frame(ZONES, 10.0 ** k).to_csv(shared / f"load_{name}_1983.csv", index=False)
            frame(["hydro_00", "hydro_01"], 0.25).to_csv(shared / "hydro_1983.csv", index=False)
            wind = frame(["onshore_a", "offshorewind_b"], 0.2).assign(onshore_c=0.20004)
            wind.to_csv(run / "wind_1983.csv", index=False)
            frame(["pv_c", "dpv_d"], 0.1).to_csv(run / "solar_1983.csv", index=False)
            unit = lambda name, bus, zone, mw: dict(Name=name, bus_id=bus, zone=zone, Pmax=mw)
            for table, units in (("wind", [unit("onshore_a", 54, "A", 5), unit("offshorewind_b", 81, "J", 7),
                                           unit("onshore_c", 54, "A", 4)]),
                                 ("solar_upv", [unit("pv_c", 51, "C", 3)]), ("solar_dpv", [unit("dpv_d", 80, "K", 2)]),
                                 ("hydro", [unit("hydro_00", 55, "A", 100), unit("hydro_01", 53, "A", 10)])):
                pd.DataFrame(units).to_csv(gen / f"{table}_config.csv", index=False)
            (root / "runs/cp_rng/lc/simulation.json").write_text(
                json.dumps(dict(load_scaling=dict(base=1, res=2, com=3, ev=4))))
            out = self.run_script("series", root, "historical")
            self.assertEqual(out.returncode, 0, out.stderr)
            lines = out.stdout.splitlines()
            self.assertEqual(len(lines), 8761)
            last = dict(zip(lines[0].split(","), lines[-1].split(",")))
            self.assertEqual((last["year"], last["hour"], last["T_B"], last["L_B"]), ("1983", "8759", "2.0", "8642"))
            self.assertEqual((last["H_A"], last["onshore_54"], last["offshore_81"], last["upv_51"], last["dpv_80"]),
                             ("30", "200", "400", "100", "200"))
            rows = self.run_script("capacity", root).stdout.splitlines()
            self.assertIn("cp_rng/lc,offshore,81,J,7.0000", rows)
            self.assertIn("cp_rng/lc,onshore,54,A,9.0000", rows)
            wind.loc[8000, "onshore_c"] = 0.3                   # the two units at bus 54 no longer agree
            wind.to_csv(run / "wind_1983.csv", index=False)
            out = self.run_script("series", root, "historical")
            self.assertNotEqual(out.returncode, 0)
            self.assertIn("onshore_a and onshore_c are at one site but have 0.2 and 0.3 in hour 8000", out.stderr)

            year = root / "results/cp_rng/lc/base/historical/1983"
            year.mkdir(parents=True)
            shed = pd.DataFrame(0.0, index=range(8760), columns=["DateTime", *ZONES, "IESO"])
            shed.loc[17, ["C", "IESO"]] = [12.5, 99.0]
            shed.loc[18, "IESO"] = 99.0
            shed.to_csv(year / "unserved_by_zone.csv", index=False)
            self.assertEqual(len(self.run_script("shedding", root / "results").stdout.splitlines()), 1)  # no DONE
            (year / "DONE").write_text(json.dumps(dict(unserved_mwh=dict(C=12.5))))
            rows = self.run_script("shedding", root / "results").stdout.splitlines()
            self.assertEqual(rows[1:], ["cp_rng/lc,base,historical,1983,17,0.0,0.0,12.5" + ",0.0" * 8])
            self.assertEqual(self.run_script("run-years", root / "results").stdout.splitlines()[1],
                             "cp_rng/lc,base,historical,1983,12.5")
            shed.iloc[:100].to_csv(year / "unserved_by_zone.csv", index=False)
            self.assertNotEqual(self.run_script("shedding", root / "results").returncode, 0)    # cut short


if __name__ == "__main__":
    unittest.main()
