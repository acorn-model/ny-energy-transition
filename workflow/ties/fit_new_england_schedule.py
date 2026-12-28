# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=1.26", "pandas>=2.2", "scipy>=1.11"]
# ///
"""Fit the shape of Québec's exports to New England on the lines in service before 2026 (Phase II and Highgate) to
EIA-930's hourly interchange, with the model and method of fit_hq_schedule.py, and write Québec's yearly generation,
use and flows to New York and New England, from which fit_hq_water.jl sets the schedules' levels. data/ties/README.md
describes both and gives the downloads.

Usage, from the repository root:
    uv run --script workflow/ties/fit_new_england_schedule.py <EIA-930 folder> <Statistics Canada table> \\
        <ISD folder> <GHCNh folder> <out folder>

<EIA-930 folder>: EIA's six-month interchange files, EIA930_INTERCHANGE_<year>_<Jan_Jun or Jul_Dec>.csv, 2016-2025.
<Statistics Canada table>: 25100021.csv, from table 25-10-0021.
<ISD folder> and <GHCNh folder>: Montréal-Trudeau airport's temperature, as for fit_hq_schedule.py.

Writes <out folder>/new_england_schedule.toml and <out folder>/quebec_trade.csv.

EIA stamps each hour at its end in UTC. An hour here is named by its start, as in NYISO's files: with that shift, EIA's
New York-Québec flow follows NYISO's schedules at Châteauguay and Cedars with no lag. EIA counts exports from the
reporting system as positive, so the signs are reversed: flows are positive into the United States. 2026 is left out,
since New England's total seems to include the New England Clean Energy Connect until the middle of that February.
"""
import glob
import sys

import numpy as np
import pandas as pd

from fit_hq_schedule import COLD, SEASONS, TMIN, TZ, WARM, fit, outage_mask, read_temperature, toml_ints, toml_list

LO, HI = -1250.0, 2250.0                       # the range of the flows of 2016-2025, MW
YEARS = range(2016, 2026)
REGIMES = {"surplus_2016_2022": list(range(2016, 2023)), "recent_2023_2025": [2023, 2024, 2025]}


def read_eia(folder):
    """Hourly flows from Québec into New England and New York (MW, columns ISNE and NYIS), by the hour's start in
    UTC."""
    frames = []
    for f in sorted(glob.glob(f"{folder}/*.csv")):
        d = pd.read_csv(f, dtype=str, usecols=["Balancing Authority", "Directly Interconnected Balancing Authority",
                                               "Interchange (MW)", "UTC Time at End of Hour"])
        d.columns = ["ba", "other", "mw", "utc"]
        frames.append(d[(d["other"] == "HQT") & d["ba"].isin(["ISNE", "NYIS"])])
    d = pd.concat(frames, ignore_index=True)
    d["hour"] = pd.to_datetime(d["utc"], format="%m/%d/%Y %I:%M:%S %p", utc=True) - pd.Timedelta(hours=1)
    d["mw"] = -pd.to_numeric(d["mw"].str.replace(",", ""))
    if d.duplicated(["hour", "ba"]).any():
        sys.exit("EIA's files give an hour twice")
    return d.pivot(index="hour", columns="ba", values="mw").sort_index()


def yearly_trade(flows, table):
    """Québec's generation and the electricity available for use there (Statistics Canada), and its net flows into New
    York and New England (EIA), in TWh by calendar year in Eastern Standard Time."""
    s = pd.read_csv(table, encoding="utf-8-sig")
    s = s[(s["GEO"] == "Quebec") & (s["Estimates"] == "Electricity quantity")]
    q = s.pivot(index="REF_DATE", columns="Electric power, components", values="VALUE") / 1e6
    q.index = q.index.astype(int)
    year = flows.index.tz_convert("Etc/GMT+5").year
    twh, hours = flows.groupby(year).sum() / 1e6, flows.groupby(year).count()
    out = pd.DataFrame({
        "generation_twh": q["Total generation of electricity"],
        "use_twh": q["Total electricity available for use within specific geographic border"],
        "new_york_twh": twh["NYIS"], "new_england_twh": twh["ISNE"]}).loc[list(YEARS)]
    short = [y for y in YEARS if hours.loc[y].min() < 8760]
    if short or out.isna().any().any():
        sys.exit(f"the data do not cover every hour or year: {short}")
    return out.rename_axis("year").round(3)


def main(eia_folder, table, isd_folder, ghcnh_folder, out):
    flows = read_eia(eia_folder)
    yearly_trade(flows, table).to_csv(f"{out}/quebec_trade.csv", lineterminator="\n")
    p = pd.concat({"flow": flows["ISNE"], "t2m": read_temperature(isd_folder, ghcnh_folder)}, axis=1, sort=True)
    loc = p.index.tz_convert(TZ)
    p["year"], p["month"], p["hour"], p["day"] = loc.year, loc.month, loc.hour, loc.date
    p["tday"] = p.groupby("day")["t2m"].transform("mean")
    lines = [
        "# The fitted shape of Québec's exports to New England on the lines in service before 2026, written by",
        "# workflow/ties/fit_new_england_schedule.py and read by workflow/ties/hq_schedule.jl; data/ties/README.md",
        "# describes it. MW, deg C; hours and months in Eastern prevailing time; positive into New England.",
        "# the range of the flows fitted",
        f"fit_lo_mw = {LO}",
        f"fit_hi_mw = {HI}",
        f"tmin_c = {TMIN}",
        f"cold_hinges_c = {toml_list(COLD, 1)}",
        f"warm_hinges_c = {toml_list(WARM, 1)}",
        "seasons = [" + ", ".join(f'"{s}"' for s in SEASONS) + "]   # Dec-Feb, Mar-May, Jun-Aug, Sep-Nov",
    ]
    for r, yrs in REGIMES.items():
        d = p[p["year"].isin(yrs)].dropna(subset=["flow", "tday"])
        d = d[~outage_mask(d["flow"])]
        th, lev, r2, r2d = fit(d, yrs, "flow", LO, HI)
        print(f"{r}: {len(d)} hours, R2 hourly {r2:.3f}, daily {r2d:.3f}")
        lines += ["", f"[shapes.{r}]",
                  f"years = {toml_ints(yrs)}",
                  f"hours = {len(d)}",
                  f"r2_hourly = {r2:.3f}",
                  f"r2_daily = {r2d:.3f}",
                  "# mean fitted level by year, MW, for reference (hq_schedule.jl solves its own)",
                  "mean_level_mw = { " + ", ".join(f'"{y}" = {lev[y]:.1f}' for y in yrs) + " }",
                  "# MW per deg C below each cold hinge and above each warm hinge",
                  f"cold = {toml_list([th[f'cold_{c:g}'] for c in COLD])}",
                  f"warm = {toml_list([th[f'warm_{c:g}'] for c in WARM])}",
                  "# January to December; January is 0",
                  f"month = {toml_list([0.0] + [th[f'm_{m}'] for m in range(2, 13)], 2)}"]
        for s in SEASONS:
            lines.append(f"diurnal_{s} = {toml_list([0.0] + [th[f'd_{s}_{h}'] for h in range(1, 24)], 2)}")
    with open(f"{out}/new_england_schedule.toml", "w") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    if len(sys.argv) != 6:
        sys.exit(__doc__)
    main(*sys.argv[1:6])
