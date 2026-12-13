"""NYISO's real-time fuel mix, as hourly statewide generation by fuel category, for calibrating capacity factors.

Usage: python workflow/calibration/nyiso_fuel_mix.py <zip folder> <out CSV> [--months 2016-01:2019-12]

Downloads NYISO's monthly archives of the real-time fuel mix,
http://mis.nyiso.com/public/csv/rtfuelmix/<YYYYMM>01rtfuelmix_csv.zip, into <zip folder>, skipping archives already
there. Each archive holds one CSV per day with columns Time Stamp, Time Zone (EST or EDT), Fuel Category (Dual Fuel,
Hydro, Natural Gas, Nuclear, Other Fossil Fuels, Other Renewables, Wind) and the generation, about every five
minutes. The generation column is Gen MWh until October 2017 and Gen MW from November 2017; both are read as MW at
the time stamp. Some days give the time stamps with seconds.

Writes one row per hour and fuel category: time (UTC, the end of the hour, without a time zone, as in EIA-930), fuel,
mw (the mean of the values whose time stamps fall in the hour: after its start, up to and including its end) and
samples (how many values were averaged; 12 for a complete hour of five-minute values).
"""
import argparse
import io
import sys
import urllib.request
import zipfile
from pathlib import Path

import pandas as pd

URL = "http://mis.nyiso.com/public/csv/rtfuelmix/{month}01rtfuelmix_csv.zip"
UTC_OFFSET = {"EST": pd.Timedelta(hours=5), "EDT": pd.Timedelta(hours=4)}


def parse_months(text):
    a, _, b = text.partition(":")
    return pd.period_range(pd.Period(a, "M"), pd.Period(b or a, "M"), freq="M")


def download(month, folder):
    path = Path(folder) / f"{month.strftime('%Y%m')}01rtfuelmix_csv.zip"
    if not path.exists():
        url = URL.format(month=month.strftime("%Y%m"))
        with urllib.request.urlopen(url, timeout=120) as r:
            data = r.read()
        tmp = path.with_suffix(".part")
        tmp.write_bytes(data)
        tmp.replace(path)
    return path


def read_archive(path):
    """Every daily CSV of one monthly archive, with UTC time stamps."""
    frames = []
    with zipfile.ZipFile(path) as z:
        for name in sorted(z.namelist()):
            if name.endswith(".csv"):
                frames.append(pd.read_csv(io.BytesIO(z.read(name))))
    d = pd.concat(frames, ignore_index=True)
    value = next((c for c in ("Gen MW", "Gen MWh") if c in d.columns), None)
    if value is None:
        raise ValueError(f"{path.name}: no Gen MW or Gen MWh column in {list(d.columns)}")
    zones = set(d["Time Zone"].unique()) - set(UTC_OFFSET)
    if zones:
        raise ValueError(f"{path.name}: unknown time zones {sorted(zones)}")
    stamp = d["Time Stamp"].astype(str).str.strip()
    seconds = stamp.str.count(":") == 2          # some days' files give seconds, others not
    local = pd.Series(pd.NaT, index=d.index, dtype="datetime64[ns]")
    local[seconds] = pd.to_datetime(stamp[seconds], format="%m/%d/%Y %H:%M:%S")
    local[~seconds] = pd.to_datetime(stamp[~seconds], format="%m/%d/%Y %H:%M")
    return pd.DataFrame(dict(utc=local + d["Time Zone"].map(UTC_OFFSET), fuel=d["Fuel Category"].str.strip(),
                             mw=pd.to_numeric(d[value], errors="coerce")))


def hourly(d):
    """Hour-ending means: a value at 00:05 to 01:00 UTC goes to the hour ending 01:00."""
    d = d.drop_duplicates(["utc", "fuel"])
    d = d.assign(time=d.utc.dt.ceil("h"))
    return d.groupby(["time", "fuel"]).mw.agg(mw="mean", samples="count").reset_index()


def main(argv=None):
    a = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    a.add_argument("zip_dir")
    a.add_argument("out")
    a.add_argument("--months", type=parse_months, default=parse_months("2016-01:2019-12"),
                   help="first:last month, e.g. 2016-01:2019-12 (the default)")
    args = a.parse_args(argv)
    Path(args.zip_dir).mkdir(parents=True, exist_ok=True)
    raw = pd.concat([read_archive(download(m, args.zip_dir)) for m in args.months], ignore_index=True)
    out = hourly(raw)
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    out.to_csv(args.out, index=False, float_format="%.1f")
    wind = out[out.fuel == "Wind"].set_index("time")
    print(f"wrote {args.out}: {out.time.min()} to {out.time.max()} UTC, fuels {sorted(out.fuel.unique())}")
    print(f"wind: {len(wind)} hours, {(wind.samples < 12).sum()} with fewer than 12 values; mean "
          f"{wind.mw.mean():.0f} MW, by year:\n{wind.mw.groupby(wind.index.year).mean().round(0).to_string()}")


if __name__ == "__main__":
    sys.exit(main())
