"""Wind and solar generators of NYISO, ISO-NE and PJM from EIA-860, as a site table for calibrating capacity factors.

Usage: python workflow/calibration/eia860_sites.py <EIA-860 folder> <out CSV> [--bas NYIS,ISNE,PJM] [--since 2015]

<EIA-860 folder> is one year's EIA-860 release, unzipped (e.g. eia8602019.zip from
https://www.eia.gov/electricity/data/eia860/), holding 2___Plant_Y<year>.xlsx, 3_2_Wind_Y<year>.xlsx and
3_3_Solar_Y<year>.xlsx. Generators are kept if their plant's balancing authority (Balancing Authority Code) is one of
--bas, and if they are operable or were retired in --since or later; canceled generators are dropped.

One row per generator: Name (<plant code>_<generator id>), plant_code, generator_id, plant_name, state, ba, kind
(onshore_wind or utility_pv; offshore wind is not told apart here), latitude and longitude (the plant's), capacity_mw
(nameplate, AC), online (first day of the operating month), retired (first day of the retirement month, empty if
operable), and by technology:
- wind: turbines, manufacturer, model, hub_height_m (from feet), design_wind_speed_ms (from mph);
- solar: dc_capacity_mw, tracking (single_axis, dual_axis, fixed or east_west_fixed, from the first of those the
  generator reports, else empty), tilt and azimuth (degrees, as reported).
Solar generators that are not photovoltaic (prime mover other than PV) are dropped.
"""
import argparse
import re
import sys
from pathlib import Path

import pandas as pd

FEET_TO_M = 0.3048
MPH_TO_MS = 0.44704
TRACKING = {"Single-Axis Tracking?": "single_axis", "Dual-Axis Tracking?": "dual_axis", "Fixed Tilt?": "fixed",
            "East West Fixed Tilt?": "east_west_fixed"}


def sheet(folder, stem):
    """The workbook <stem>_Y<year>.xlsx in folder (the year is read from the file name)."""
    files = sorted(Path(folder).glob(f"{stem}_Y*.xlsx"))
    if len(files) != 1:
        raise SystemExit(f"expected one {stem}_Y<year>.xlsx in {folder}, found {[f.name for f in files]}")
    return files[0]


def read(path, sheet_name):
    """One sheet; EIA-860's workbooks have a title row above the header. Blank cells (often " ") become NaN."""
    t = pd.read_excel(path, sheet_name=sheet_name, header=1)
    return t.replace(r"^\s*$", float("nan"), regex=True)


def month_start(year, month):
    ok = year.notna() & month.notna()
    out = pd.Series(pd.NaT, index=year.index, dtype="datetime64[ns]")
    out[ok] = pd.to_datetime(dict(year=year[ok].astype(int), month=month[ok].astype(int), day=1))
    return out


def generators(path, since):
    """Operable generators and those retired in since or later, from both sheets of a technology workbook."""
    op = read(path, "Operable")
    gone = read(path, "Retired and Canceled")
    gone = gone[(gone.Status == "RE") & (pd.to_numeric(gone["Retirement Year"], errors="coerce") >= since)]
    g = pd.concat([op, gone], ignore_index=True)
    g["online"] = month_start(g["Operating Year"], g["Operating Month"])
    g["retired"] = month_start(g.get("Retirement Year", pd.Series(index=g.index, dtype=float)),
                               g.get("Retirement Month", pd.Series(index=g.index, dtype=float)))
    return g


def common(g, plants, kind):
    g = g.merge(plants, on="Plant Code", how="left", validate="many_to_one")
    return pd.DataFrame(dict(
        Name=g["Plant Code"].astype(int).astype(str) + "_" + g["Generator ID"].astype(str).str.strip(),
        plant_code=g["Plant Code"].astype(int), generator_id=g["Generator ID"].astype(str).str.strip(),
        plant_name=g["Plant Name"], state=g["State"], ba=g["Balancing Authority Code"], kind=kind,
        latitude=g["Latitude"].astype(float), longitude=g["Longitude"].astype(float),
        capacity_mw=g["Nameplate Capacity (MW)"].astype(float), online=g["online"].dt.date,
        retired=g["retired"].dt.date))


def wind(folder, plants, since):
    g = generators(sheet(folder, "3_2_Wind"), since)
    out = common(g, plants, "onshore_wind")
    out["turbines"] = pd.to_numeric(g["Number of Turbines"], errors="coerce")
    out["manufacturer"] = g["Predominant Turbine Manufacturer"]
    out["model"] = g["Predominant Turbine Model Number"]
    out["hub_height_m"] = pd.to_numeric(g["Turbine Hub Height (Feet)"], errors="coerce") * FEET_TO_M
    out["design_wind_speed_ms"] = pd.to_numeric(g["Design Wind Speed (mph)"], errors="coerce") * MPH_TO_MS
    return out


def solar(folder, plants, since):
    g = generators(sheet(folder, "3_3_Solar"), since)
    g = g[g["Prime Mover"] == "PV"]
    out = common(g, plants, "utility_pv")
    out["dc_capacity_mw"] = pd.to_numeric(g["DC Net Capacity (MW)"], errors="coerce").to_numpy()
    tracking = pd.Series(pd.NA, index=g.index, dtype="object")
    for column, label in reversed(TRACKING.items()):   # the first flag in TRACKING's order wins
        tracking[g[column].eq("Y")] = label
    out["tracking"] = tracking.to_numpy()
    out["tilt"] = pd.to_numeric(g["Tilt Angle"], errors="coerce").to_numpy()
    out["azimuth"] = pd.to_numeric(g["Azimuth Angle"], errors="coerce").to_numpy()
    return out


def sites(folder, bas, since):
    plants = read(sheet(folder, "2___Plant"), 0)[["Plant Code", "Latitude", "Longitude", "Balancing Authority Code"]]
    out = pd.concat([wind(folder, plants, since), solar(folder, plants, since)], ignore_index=True)
    out = out[out.ba.isin(bas)]
    if out.latitude.isna().any():
        raise SystemExit(f"no coordinates for the plants {sorted(set(out[out.latitude.isna()].plant_code))}")
    if out.Name.duplicated().any():
        raise SystemExit(f"generators listed twice: {sorted(out.Name[out.Name.duplicated()])}")
    return out.sort_values(["kind", "ba", "plant_code", "generator_id"]).reset_index(drop=True)


def main(argv=None):
    a = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    a.add_argument("folder")
    a.add_argument("out")
    a.add_argument("--bas", default="NYIS,ISNE,PJM", help="balancing authority codes (default NYIS,ISNE,PJM)")
    a.add_argument("--since", type=int, default=2015, help="keep generators retired in this year or later")
    args = a.parse_args(argv)
    s = sites(args.folder, [b.strip() for b in args.bas.split(",")], args.since)
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    s.to_csv(args.out, index=False, float_format="%.6g")
    summary = s.groupby(["kind", "ba"]).agg(generators=("Name", "size"), plants=("plant_code", "nunique"),
                                            mw=("capacity_mw", "sum"), retired=("retired", "count"))
    print(summary.round(1).to_string())
    print(f"wrote {args.out}: {len(s)} generators at {s[['latitude', 'longitude']].drop_duplicates().shape[0]} sites")


if __name__ == "__main__":
    sys.exit(main())
