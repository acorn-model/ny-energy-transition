# /// script
# requires-python = ">=3.11"
# dependencies = ["geopandas>=1.0", "netCDF4>=1.7", "numpy>=1.26", "pandas>=2.2", "shapely>=2.0"]
# ///
"""Write TGW's yearly runoff over the basins that feed Hydro-Québec's large reservoirs, from extract_runoff.jl's files.
hq_schedule.jl adds its change with warming to Québec's water with study.toml's [hq] runoff_change = "tgw".
data/ties/README.md describes the method and gives the download.

Usage, from the repository root:
    uv run --script workflow/ties/tgw_runoff.py <HydroBASINS shapefile> <folder of extract_runoff.jl's files> \\
        data/ties/quebec_runoff.csv

<HydroBASINS shapefile>: hybas_na_lev07_v1c.shp, HydroBASINS' level 7 for North America.

Writes experiment, year and runoff_mm: the calendar year's surface and underground runoff, averaged over the land cells
whose centers lie in the basins. A year runs from 1 January at 01:00 UTC to the next.
"""
import glob
import os
import sys

import geopandas as gpd
import netCDF4
import numpy as np
import pandas as pd
import shapely

# A point (latitude, longitude) on each river, at its mouth or, where water is diverted to La Grande, near the diversion.
# The basin is HydroBASINS' unit at the point with every unit upstream. Churchill Falls lies outside TGW's map, and the
# Saint-Maurice, the Outaouais and the Romaine follow the record of inflows less closely.
RIVERS = {"La Grande": (53.72, -78.3), "Eastmain and Rupert": (52.2, -76.3), "Caniapiscau": (54.6, -69.8),
          "Manicouagan": (49.35, -68.4), "Outardes": (49.4, -68.55), "Betsiamites": (49.25, -69.5)}
WATER = (16, 17, 21)                            # the land-use categories of water, which have no runoff


def basins(shapefile):
    """The union of the rivers' basins, printing the area of each."""
    units = gpd.read_file(shapefile, bbox=(-82, 44, -56, 58))
    upstream = {}
    for unit, down in zip(units.HYBAS_ID, units.NEXT_DOWN):
        upstream.setdefault(down, []).append(unit)
    found = set()
    for river, (lat, lon) in RIVERS.items():
        at = units[units.contains(shapely.Point(lon, lat))]
        if len(at) != 1:
            sys.exit(f"{len(at)} basins at the point of {river}")
        stack, basin = [at.HYBAS_ID.iloc[0]], set()
        while stack:
            unit = stack.pop()
            basin.add(unit)
            stack += upstream.get(unit, [])
        found |= basin
        print(f"{river}: {units[units.HYBAS_ID.isin(basin)].SUB_AREA.sum() / 1000:.1f} thousand km2")
    return shapely.union_all(units[units.HYBAS_ID.isin(found)].geometry.values)


def main(shapefile, folder, out):
    area = basins(shapefile)
    rows = []
    for path in sorted(glob.glob(os.path.join(folder, "*.nc"))):
        experiment = os.path.basename(path)[:-3]
        with netCDF4.Dataset(path) as ds:
            times = netCDF4.num2date(ds["time"][:], ds["time"].units)
            starts = [i for i, t in enumerate(times) if (t.month, t.day) == (1, 1)]
            land = ~np.isin(np.round(np.ma.filled(ds["lu_index"][:], 0)), WATER)
            cells = shapely.contains_xy(area, ds["lon"][:], ds["lat"][:]) & land
            total = sum(np.ma.filled(ds[v][starts].astype("f8"), np.nan)[:, cells].mean(1) for v in ("SFROFF", "UDROFF"))
        first, last = (int(y) for y in experiment.split("_")[-2:])
        years = [times[i].year for i in starts]
        if years != list(range(first, last + 2)):
            sys.exit(f"{path} doesn't hold every 1 January of {first}-{last + 1}")
        runoff = np.diff(total)
        print(f"{experiment}: {cells.sum()} cells, {runoff.mean():.0f} mm a year")
        rows += [(experiment, y, round(r, 1)) for y, r in zip(years, runoff)]
    if not rows:
        sys.exit(f"no files in {folder}")
    pd.DataFrame(rows, columns=["experiment", "year", "runoff_mm"]).to_csv(out, index=False)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
