"""Hourly wind and solar net generation of balancing authorities from EIA-930, for calibrating capacity factors.

Usage: python workflow/calibration/eia930.py <CSV folder> <out CSV> [--bas NYIS,ISNE,PJM] [--months 2018-07:2019-12]

Downloads the six-month BALANCE files of EIA's Hourly Electric Grid Monitor,
https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/EIA930_BALANCE_<year>_<Jan_Jun or Jul_Dec>.csv, into
<CSV folder>, skipping files already there. EIA lists the files and their update dates in EIA930_File_List_Meta.csv in
the same folder; on 13 December 2026 it gave every file that date, so a file downloaded on another day can differ. Each
file holds one half-year, by the balancing authority's (BA's) local date (Data Date), with one row per BA and hour;
--months selects by that date too. Generation by energy source starts in July 2018, and earlier files have no wind or
solar columns. EIA-930 counts only the generators that a BA manages or can see: in 2019 its solar was 14% of the PV
generation that EIA-923 gives for ISNE's plants in the 2019 site table of eia860_sites.py, 51% for PJM's and none for
NYIS's, while its wind was 97-99% of EIA-923's in all three.

Each quantity comes in three columns: the value the BA reported, "(Imputed)" and "(Adjusted)". EIA's notes on the data
(https://www.eia.gov/electricity/930-content/about.html, under Imputation) say that EIA imputes net generation by
energy source when the reported value is missing or anomalous (negative, zero, or at least 1.5 times the BA's past
maximum total net generation, with exceptions such as small negative and zero values at generation-only BAs), using the
previous hour's value, else that of the same hour of the previous day, and otherwise none. The (Imputed) column holds a
value only in the hours EIA imputed. EIA rarely did so for wind and solar: in the files for July 2018 to December 2019,
it imputed none of the reported zeros and 119 of the 24,252 negative values of all BAs. Catalyst Cooperative's PUDL
data dictionary (https://docs.catalyst.coop/pudl/) describes the (Adjusted) values as reported values that EIA adjusted
for pseudo-ties and dynamic scheduling. In the files for July 2018 to December 2019, though, the (Adjusted) value of
every quantity, BA and hour equals the reported value where EIA did not impute and the imputed value where it did. A fit
should drop the imputed hours, because each repeats the generation of an earlier hour.

Writes one row per hour, BA and fuel: time (UTC, the end of the hour, without a time zone), ba, fuel (wind or solar),
mw (the reported value, or EIA's imputed value where there is one; from July 2024, the sum of the columns "without
Integrated Battery Storage" and "with Integrated Battery Storage") and imputed (True in the hours EIA imputed). The
script also prints, by BA and fuel, the hours in which (Adjusted) differs from mw. Hours with neither a reported nor an
imputed value are left out: PJM, for example, reported no generation by energy source from 10 July to 18 September
2018, and EIA imputed only the 24 hours of 10 July. NYIS reported 0 MW of solar in every hour of July 2018 to December
2019, and those rows are kept.
"""
import argparse
import re
import sys
import urllib.request
from pathlib import Path

import pandas as pd

URL = "https://www.eia.gov/electricity/gridmonitor/sixMonthFiles/{name}"
FIRST_MONTH = pd.Period("2018-07", "M")        # first month with net generation by energy source
BASE = ["Balancing Authority", "Data Date", "UTC Time at End of Hour"]
# "Net Generation (MW) from Wind", "... from Wind (Imputed)", and from July 2024 "... from Wind without Integrated
# Battery Storage (Adjusted)" and the like; one adjusted column is spelled "Solar witho Integrated Battery Storage".
COLUMN = re.compile(r"Net Generation \(MW\) from (Wind|Solar)(?: with\w* Integrated Battery Storage)?\s*"
                    r"(?:\((Imputed|Adjusted)\))?$")


def parse_months(text):
    a, _, b = text.partition(":")
    return pd.period_range(pd.Period(a, "M"), pd.Period(b or a, "M"), freq="M")


def half_years(months):
    """File names of the half-years that hold the months."""
    halves = sorted({(m.year, "Jan_Jun" if m.month <= 6 else "Jul_Dec") for m in months})
    return [f"EIA930_BALANCE_{year}_{half}.csv" for year, half in halves]


def download(name, folder):
    path = Path(folder) / name
    if not path.exists():
        with urllib.request.urlopen(URL.format(name=name), timeout=300) as r:
            data = r.read()
        if b"Balancing Authority" not in data[:100]:    # eia.gov redirects a missing file to an HTML page
            raise SystemExit(f"{URL.format(name=name)} is not an EIA-930 BALANCE file")
        tmp = path.with_suffix(".part")
        tmp.write_bytes(data)
        tmp.replace(path)
    return path


def read_file(path, bas, months):
    """Wind and solar of the BAs in one six-month file, by hour: mw, imputed and the (Adjusted) value."""
    d = pd.read_csv(path, usecols=lambda c: c in BASE or COLUMN.match(c) is not None, thousands=",",
                    low_memory=False)
    columns = {}                                  # (fuel, variant) -> the columns to add up
    for c in d.columns:
        if m := COLUMN.match(c):
            columns.setdefault((m.group(1).lower(), m.group(2) or "Reported"), []).append(c)
    if not columns:
        raise SystemExit(f"{path.name} has no wind or solar columns (EIA-930 has them from July 2018)")
    d = d[d["Balancing Authority"].isin(bas)]
    d = d[pd.to_datetime(d["Data Date"], format="%m/%d/%Y").dt.to_period("M").isin(months)]
    time = pd.to_datetime(d["UTC Time at End of Hour"], format="%m/%d/%Y %I:%M:%S %p")
    frames = []
    for fuel in ("wind", "solar"):
        reported, imputed, adjusted = (columns.get((fuel, v), []) for v in ("Reported", "Imputed", "Adjusted"))
        if not reported or sorted(imputed) != sorted(f"{r} (Imputed)" for r in reported) or \
                len(adjusted) != len(reported):
            raise SystemExit(f"{path.name}: unexpected {fuel} columns {reported + imputed + adjusted}")
        parts = [d[f"{r} (Imputed)"].combine_first(d[r]) for r in reported]
        frames.append(pd.DataFrame(dict(
            time=time, ba=d["Balancing Authority"], fuel=fuel,
            mw=pd.concat(parts, axis=1).sum(axis=1, min_count=1),
            imputed=d[imputed].notna().any(axis=1),
            adjusted=d[adjusted].sum(axis=1, min_count=1))))
    return pd.concat(frames, ignore_index=True)


def main(argv=None):
    a = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    a.add_argument("csv_dir")
    a.add_argument("out")
    a.add_argument("--bas", default="NYIS,ISNE,PJM", help="balancing authority codes (default NYIS,ISNE,PJM)")
    a.add_argument("--months", type=parse_months, default=parse_months("2018-07:2019-12"),
                   help="first:last month, by the BAs' local dates, e.g. 2018-07:2019-12 (the default)")
    args = a.parse_args(argv)
    if args.months[0] < FIRST_MONTH:
        raise SystemExit(f"EIA-930 has generation by energy source from {FIRST_MONTH} on")
    bas = [b.strip() for b in args.bas.split(",")]
    Path(args.csv_dir).mkdir(parents=True, exist_ok=True)
    d = pd.concat([read_file(download(name, args.csv_dir), bas, args.months) for name in half_years(args.months)],
                  ignore_index=True)
    missing = sorted(set(bas) - set(d.ba))
    if missing:
        raise SystemExit(f"no rows for the BAs {missing}")
    if d.duplicated(["time", "ba", "fuel"]).any():
        raise SystemExit(f"hours listed twice:\n{d[d.duplicated(['time', 'ba', 'fuel'], keep=False)].to_string()}")
    differs = ~((d.adjusted == d.mw) | (d.adjusted.isna() & d.mw.isna()))
    out = d[d.mw.notna()].sort_values(["ba", "fuel", "time"])[["time", "ba", "fuel", "mw", "imputed"]]
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    out.to_csv(args.out, index=False, float_format="%.6g")
    summary = d.assign(no_value=d.mw.isna(), adjusted_differs=differs).groupby(["ba", "fuel"]).agg(
        hours=("mw", "count"), imputed=("imputed", "sum"), no_value=("no_value", "sum"), mean_mw=("mw", "mean"),
        max_mw=("mw", "max"), adjusted_differs=("adjusted_differs", "sum"))
    print(summary.round(0).to_string())
    print(f"wrote {args.out}: {len(out)} rows, {out.time.min()} to {out.time.max()} UTC")


if __name__ == "__main__":
    sys.exit(main())
