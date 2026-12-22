# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=1.26", "pandas>=2.2", "pyarrow>=16", "scipy>=1.11"]
# ///
"""Measure the bias of TGW's 2 m temperature at Montréal-Trudeau airport, by calendar month, against the airport's
observations (data/ties/montreal_bias.csv). hq_schedule.jl subtracts it from TGW's daily means, since the model of
Hydro-Québec's schedules is fitted to observed temperature. data/ties/README.md gives the sources and the results.

Usage, from the repository root:
    uv run --script workflow/ties/montreal_bias.py <extraction> <ISD folder> <out.csv>

<extraction>: extract_tgw_sites.jl's folder of the historical experiment (tgw_<year>.arrow, cells.csv), of which the
    cell nearest the airport is used.
<ISD folder>: NOAA ISD's global-hourly files of the airport, 71627094792_<year>.csv, for any years of the experiment.

A day is a local day (Eastern prevailing time) with at least 20 hours of both. A month's bias is the mean over its days
of TGW's daily mean minus the observed one.
"""
import glob
import re
import sys

import numpy as np
import pandas as pd

from fit_hq_schedule import TZ, read_isd

AIRPORT = (45.467, -73.75)     # latitude, longitude, as in study.toml's [hq] site


def read_tgw(folder, years):
    """Hourly 2 m temperature (deg C, UTC) of the cell nearest the airport."""
    cells = pd.read_csv(f"{folder}/cells.csv")
    d = np.hypot(cells["latitude"] - AIRPORT[0], (cells["longitude"] - AIRPORT[1]) * np.cos(np.radians(AIRPORT[0])))
    cell = cells.loc[d.idxmin(), "cell"]
    out = []
    for y in years:
        t = pd.read_feather(f"{folder}/tgw_{y}.arrow", columns=["time", "cell", "T2"])
        t = t[t["cell"] == cell]
        out.append(pd.Series(t["T2"].values - 273.15, index=pd.to_datetime(t["time"].values).tz_localize("UTC")))
    out = pd.concat(out).sort_index()
    return out[~out.index.duplicated()]


def main(extraction, isd_folder, out):
    in_tgw = {int(re.search(r"tgw_(\d{4})", f)[1]) for f in glob.glob(f"{extraction}/tgw_*.arrow")}
    obs = read_isd(isd_folder)
    years = sorted(in_tgw & set(obs.index.year))
    h = pd.concat({"tgw": read_tgw(extraction, years), "obs": obs}, axis=1).dropna()
    h.index = h.index.tz_convert(TZ)
    day = h.groupby(h.index.date)
    d = day.mean()[day.size() >= 20]
    d.index = pd.to_datetime(d.index)
    m = d.groupby(d.index.month)
    table = pd.DataFrame({"tgw_c": m["tgw"].mean(), "observed_c": m["obs"].mean(), "days": m.size()})
    table.insert(2, "bias_c", table["tgw_c"] - table["observed_c"])
    table.index.name = "month"
    table.round(2).to_csv(out, lineterminator="\n")
    print(f"{len(d)} days in {len(years)} years, {years[0]}-{years[-1]}")
    print(table.round(2).to_string())
    w = d[d.index.month.isin([12, 1, 2])]
    fixed = w["tgw"] - w.index.month.map(table["bias_c"])
    n = len(w) / 90.25
    print("days a winter (December-February) at or below -12, -15, -18 and -21 deg C:")
    for name, x in (("observed", w["obs"]), ("TGW", w["tgw"]), ("TGW less the bias", fixed)):
        print(f"  {name}: " + ", ".join(f"{(x <= k).sum() / n:.1f}" for k in (-12, -15, -18, -21)))
    print(f"winter bias by decade: {(w['tgw'] - w['obs']).groupby(w.index.year // 10 * 10).mean().round(1).to_dict()}")


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
