"""Copy the hourly series that the weather-event catalog reads out of a data root or a results folder.

Usage, each command writing CSV to standard output:
  python3 extract.py series <data root> <climate> [--years 1982-2019] [--run cp_rng/lc]
  python3 extract.py capacity <data root> [--runs cp_rng/lc,cp_hh/min10]
  python3 extract.py shedding <results root> [--runs ...] [--climates historical] [--years ...] [--variants base]
  python3 extract.py run-years <results root> [the same options]

The script uses only Python's standard library (3.6 or later), so it runs on a cluster without numpy or pandas, and
over SSH without copying anything there:
  ssh <cluster> 'nice -n 19 python3 - series <data root> historical | gzip' < extract.py > historical.csv.gz

- series: one row per hour of each weather year, by position (year, and hour 0-8759 of the model's year without
  29 February, starting at 00:00 UTC): T_<zone>, the zone's 2 m temperature (C); L_<zone>, its gross load (MW), the
  four load series times the run's load_scaling; H_<zone>, its available hydro (MW), large and small; and <kind>_<bus>,
  the capacity factor times 1,000 of each wind and solar site, where kind is onshore, offshore, upv or dpv. Every run
  has the same hydro units. The sites are those of --run. A capacity factor depends only on the kind and the bus, so one
  run whose units cover every site gives the series of every portfolio; the script stops if two of the run's units of
  one kind at one bus differ by 0.0005 or more in any hour.
- capacity: one row per run, kind and bus: its zone and capacity (MW).
- shedding: one row per hour with at least 0.1 MW of load shed in New York, for the run-years that hold a DONE file: MW
  by zone.
- run-years: every run-year with a DONE file, and the load it shed in New York (MWh), from DONE.
"""
import argparse
import csv
import json
import operator
import os
import sys

ZONES = "ABCDEFGHIJK"
HOURS = 8760
LOADS = (("base", "baseline"), ("res", "resstock"), ("com", "comstock"), ("ev", "ev"))
TABLES = (("wind", "wind"), ("upv", "solar_upv"), ("dpv", "solar_dpv"))


def year_list(text):
    first, _, last = text.partition("-")
    return list(range(int(first), int(last or first) + 1))


def units(root, run):
    """The run's wind and solar units: (series name, kind, bus, zone, MW)."""
    out = []
    for kind, table in TABLES:
        with open(os.path.join(root, "runs", run, "config", "gen", table + "_config.csv")) as f:
            for row in csv.DictReader(f):
                k = kind
                if kind == "wind":
                    k = "offshore" if row["Name"].startswith("offshore") else "onshore"
                out.append((row["Name"], k, int(row["bus_id"]), row["zone"], float(row["Pmax"])))
    return out


def reader(path, columns, hours=(HOURS,)):
    """The rows of `columns` in an hourly file, as strings, checked to hold one of the numbers of `hours`."""
    with open(path) as f:
        header = f.readline().rstrip("\r\n").split(",")
        at = [header.index(c) for c in columns]
        n = 0
        for line in f:
            cells = line.rstrip("\r\n").split(",")
            n += 1
            yield [cells[i] for i in at]
    if n not in hours:
        raise SystemExit("{}: {} hours, not {}".format(path, n, " or ".join(map(str, hours))))


def same_at_each_site(path, names, pairs):
    """The rows of `names`, after checking that the two units of each of `pairs`, (first, other), agree."""
    n = len(names)
    first, other = (operator.itemgetter(*range(n + k * len(pairs), n + (k + 1) * len(pairs))) for k in (0, 1)) \
        if pairs else (lambda x: None, lambda x: None)
    for h, x in enumerate(reader(path, names + [p[0] for p in pairs] + [p[1] for p in pairs])):
        if first(x) != other(x):                            # as text, which is fast; then as numbers
            for i, p in enumerate(pairs):
                u, v = x[n + i], x[n + len(pairs) + i]
                if abs(float(u) - float(v)) >= 0.0005:
                    raise SystemExit("{}: {} and {} are at one site but have {} and {} in hour {}".format(
                        path, p[0], p[1], u, v, h))
        yield x[:n]


def series(a):
    root = os.path.join(a.root, "time_series", a.climate)
    shared = os.path.join(root, "shared")
    run = a.runs or "cp_rng/lc"
    years = year_list(a.years) if a.years else sorted(
        int(f[12:16]) for f in os.listdir(shared) if f.startswith("temperature_"))
    with open(os.path.join(a.root, "runs", run, "simulation.json")) as f:
        scaling = json.load(f)["load_scaling"]
    sites = {}                                              # (kind, bus): the units there
    for name, kind, bus, _, _ in units(a.root, run):
        sites.setdefault((kind, bus), []).append(name)
    wind = [s for s in sorted(sites) if s[0] in ("onshore", "offshore")]
    solar = [s for s in sorted(sites) if s[0] in ("upv", "dpv")]
    zones = list(ZONES)
    with open(os.path.join(a.root, "runs", run, "config", "gen", "hydro_config.csv")) as f:
        hydro = [(r["Name"], zones.index(r["zone"]), float(r["Pmax"])) for r in csv.DictReader(f)]
    print(",".join(["year", "hour"] + ["T_" + z for z in zones] + ["L_" + z for z in zones]
                   + ["H_" + z for z in zones] + ["{}_{}".format(*s) for s in wind + solar]))
    for y in years:
        files = [reader(os.path.join(shared, "temperature_{}.csv".format(y)), zones)]
        files += [reader(os.path.join(shared, "load_{}_{}.csv".format(name, y)), zones) for _, name in LOADS]
        files.append(reader(os.path.join(shared, "hydro_{}.csv".format(y)), [name for name, _, _ in hydro]))
        files += [same_at_each_site(os.path.join(root, "runs", run, "{}_{}.csv".format(f, y)),
                                    [sites[s][0] for s in group],
                                    [(sites[s][0], u) for s in group for u in sites[s][1:]])
                  for f, group in (("wind", wind), ("solar", solar))]
        k = [float(scaling[key]) for key, _ in LOADS]
        for h, (t, base, res, com, ev, water, w, s) in enumerate(zip(*files)):
            row = ["%.1f" % float(x) for x in t]
            row += ["%.0f" % (k[0] * float(b) + k[1] * float(r) + k[2] * float(c) + k[3] * float(e))
                    for b, r, c, e in zip(base, res, com, ev)]
            mw = [0.0] * len(zones)
            for (_, z, pmax), x in zip(hydro, water):
                mw[z] += pmax * float(x)
            row += ["%.0f" % x for x in mw]
            row += ["%.0f" % (1000 * float(x)) for x in w + s]
            print("{},{},{}".format(y, h, ",".join(row)))
        for f in files:                                     # zip stops at the first file to end: finish the others
            for _ in f:
                pass


def capacity(a):
    root = os.path.join(a.root, "runs")
    runs = a.runs.split(",") if a.runs else sorted(
        p + "/" + r for p in os.listdir(root) if os.path.isdir(os.path.join(root, p))
        for r in os.listdir(os.path.join(root, p)))
    print("run,kind,bus,zone,mw")
    for run in runs:
        total = {}
        for _, kind, bus, zone, mw in units(a.root, run):
            total[kind, bus, zone] = total.get((kind, bus, zone), 0.0) + mw
        for (kind, bus, zone), mw in sorted(total.items()):
            print("{},{},{},{},{:.4f}".format(run, kind, bus, zone, mw))


def finished(a):
    """Every run-year with a DONE file: (run, variant, climate, year, folder)."""
    years = set(year_list(a.years)) if a.years else None
    runs = a.runs.split(",") if a.runs else sorted(
        p + "/" + r for p in os.listdir(a.root) for r in os.listdir(os.path.join(a.root, p)))
    for run in runs:
        for variant in a.variants.split(","):
            for climate in a.climates.split(","):
                top = os.path.join(a.root, run, variant, climate)
                for y in sorted(os.listdir(top)) if os.path.isdir(top) else []:
                    folder = os.path.join(top, y)
                    if y.isdigit() and (years is None or int(y) in years) and os.path.isfile(
                            os.path.join(folder, "DONE")):
                        yield run, variant, climate, y, folder


def run_years(a):
    print("run,variant,climate,year,unserved_mwh")
    for run, variant, climate, y, folder in finished(a):
        with open(os.path.join(folder, "DONE")) as f:
            shed = json.load(f)["unserved_mwh"]
        print("{},{},{},{},{}".format(run, variant, climate, y, sum(shed.get(z, 0.0) for z in ZONES)))


def shedding(a):
    print("run,variant,climate,year,hour," + ",".join(ZONES))
    for run, variant, climate, y, folder in finished(a):
        # ACORN leaves out the last day of a climate's last year, which has no next day to look ahead to
        path = os.path.join(folder, "unserved_by_zone.csv")
        for h, cells in enumerate(reader(path, list(ZONES), (HOURS, HOURS - 24))):
            mw = [float(x) for x in cells]
            if sum(mw) >= 0.1:                              # ACORN's hourly balance is checked to 0.1 MW
                print("{},{},{},{},{},{}".format(run, variant, climate, y, h, ",".join("%.1f" % x for x in mw)))


COMMANDS = {"series": series, "capacity": capacity, "shedding": shedding, "run-years": run_years}

if __name__ == "__main__":
    p = argparse.ArgumentParser(description="hourly series for the weather-event catalog")
    p.add_argument("command", choices=sorted(COMMANDS))
    p.add_argument("root", help="the data root, or the results folder that holds <policy>/<portfolio>/")
    p.add_argument("climate", nargs="?", default="historical")
    p.add_argument("--years", help="the climate's own years, e.g. 1982-2019, or 2022-2059 if warmed (default: all)")
    p.add_argument("--runs", "--run", help="runs, e.g. cp_rng/lc,cp_hh/min10 (default: all; for series, cp_rng/lc)")
    p.add_argument("--climates", default="historical")
    p.add_argument("--variants", default="base")
    a = p.parse_args()
    try:
        COMMANDS[a.command](a)
    except BrokenPipeError:
        sys.stderr.close()
