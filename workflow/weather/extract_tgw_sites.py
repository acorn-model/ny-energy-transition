"""Hourly TGW weather at the grid cells nearest wind and solar sites, for one TGW experiment.

Usage, from the repository root on Hopper, in an environment installed with `uv sync --extra tgw`:
    .venv/bin/python workflow/weather/extract_tgw_sites.py <TGW directory> <experiment> <out directory> \\
        <site table> [<site table> ...] [--years 1983,2015-2019] [--grid <TGW grid table>] [--max-files N]
extract_tgw_sites.sbatch runs it for every experiment and decade.

<TGW directory> holds one folder per experiment (e.g. historical_1980_2019, rcp85hotter_2060_2099), each with weekly
files hourly/tgw_wrf_<scenario>_hourly_<start>.nc. Each site table is a CSV with a name column (Name or name),
latitude and longitude, such as a run's config/gen/wind_config.csv. --years keeps only those years (by the UTC hour);
without it, every file is read. --max-files reads only the first N files, for a quick test.

Each site gets the cell whose center is nearest by great-circle distance, from the grid's XLAT and XLONG in the first
file, or from --grid if it is given (needed when the files lack XLAT and XLONG): a table of 1-based indices and
coordinates printed by CDO, as for ny-load-model's make_neighbor_weights.py,
    cdo -s -outputtab,xind,yind,lat,lon -seltimestep,1 -selname,T2 <TGW file> > tgw_grid.txt

Writes to <out directory>/<experiment>/:
- cells.csv: one row per site: table (the path given), name, latitude, longitude, x and y (WRF's 1-based west_east and
  south_north indices), cell (x<x>_y<y>), cell_latitude, cell_longitude, cell_km (distance to the cell's center) and
  lu_index (the cell's land-use category, LU_INDEX, in the first file's first hour; NaN if the files lack it).
- variables.csv: the units and description attributes of each extracted variable and of LU_INDEX, from the first
  file.
- attributes.csv: the first file's global attributes (name, value), which in WRF output name the physics options
  (e.g. SF_SFCLAY_PHYSICS, the surface layer scheme that computes UST and ZOL) and the land-use categories (MMINLU,
  ISWATER).
- tgw_<year>.arrow: the year's hours at every distinct cell, as an Arrow IPC file with zstd compression: time (WRF's
  Times, UTC, without a time zone), cell, and one float32 column per variable in VARIABLES, with NaN where a value is
  missing (masked). Rows are in time order, the cells of each hour together.
TGW's weekly files do not overlap (each runs from 01:00 on its start date to 00:00 on the next file's); if an hour
appears in two files, the value from the file whose name sorts first is kept. The run prints, per year, the number of
hours, gaps in the hourly index and missing values per variable.
"""
import argparse
import os
import re
import sys
import time
from datetime import date, timedelta
from pathlib import Path

import numpy as np
import pandas as pd
import pyarrow as pa
import pyarrow.feather as feather
from netCDF4 import Dataset, chartostring

# Hourly 2-D variables of TGW (Jones et al. (2022), https://doi.org/10.57931/1885756) used for wind and solar output:
# wind at 10 m and at the lowest model level, friction velocity, stability (z/L and the bulk Richardson number),
# surface pressure, 2 m temperature and water vapor mixing ratio, and downward shortwave flux at the ground.
VARIABLES = ("U10", "V10", "WSPD", "UST", "ZOL", "BR", "PSFC", "T2", "Q2", "SWDOWN")
EARTH_KM = 6371.0
FILE_START = re.compile(r"_(\d{4})-(\d{2})-(\d{2})")


def parse_years(text):
    """'1983,2015-2019' -> [1983, 2015, 2016, 2017, 2018, 2019]."""
    years = []
    for part in text.split(","):
        a, _, b = part.strip().partition("-")
        years.extend(range(int(a), int(b or a) + 1))
    return sorted(set(years))


def file_start(path):
    m = FILE_START.search(Path(path).name)
    if not m:
        raise ValueError(f"cannot read a start date in the file name {Path(path).name}")
    return date(int(m[1]), int(m[2]), int(m[3]))


def select_files(files, years):
    """Files that can hold hours of the years: those starting in a year, or in the last week of the year before."""
    if years is None:
        return files
    keep = []
    for f in files:
        start = file_start(f)
        if any(date(y - 1, 12, 31) - timedelta(days=7) <= start <= date(y, 12, 31) for y in years):
            keep.append(f)
    return keep


def read_sites(paths):
    tables = []
    for p in paths:
        t = pd.read_csv(p)
        name = "Name" if "Name" in t.columns else "name"
        missing = {name, "latitude", "longitude"} - set(t.columns)
        if missing:
            raise ValueError(f"{p} lacks the columns {sorted(missing)}")
        tables.append(pd.DataFrame(dict(table=str(p), name=t[name].astype(str), latitude=t.latitude.astype(float),
                                        longitude=t.longitude.astype(float))))
    return pd.concat(tables, ignore_index=True)


def read_grid(first_file, grid_table=None):
    """Cell centers as two (south_north, west_east) arrays of latitude and longitude."""
    if grid_table is not None:
        g = pd.read_csv(grid_table, sep=r"\s+", comment="#", names=["x", "y", "lat", "lon"])
        ny, nx = g.y.max(), g.x.max()
        lat, lon = np.full((ny, nx), np.nan), np.full((ny, nx), np.nan)
        lat[g.y - 1, g.x - 1], lon[g.y - 1, g.x - 1] = g.lat, g.lon
        return lat, lon
    with Dataset(first_file) as nc:
        if "XLAT" not in nc.variables or "XLONG" not in nc.variables:
            raise SystemExit(f"{first_file} has no XLAT and XLONG; pass --grid with CDO's grid table (see --help)")
        return tuple(first_hour(nc[v]).astype(float) for v in ("XLAT", "XLONG"))


def first_hour(var):
    """A 2-D field, or the first hour of a (Time, south_north, west_east) one."""
    return np.asarray(var[0] if var.ndim == 3 else var[:])


def nearest_cells(sites, lat, lon):
    """1-based (x, y) of the cell nearest each site, and the distance to its center (km)."""
    glat, glon = np.radians(lat.ravel()), np.radians(lon.ravel())
    xs, ys, km = [], [], []
    for la, lo in zip(np.radians(sites.latitude), np.radians(sites.longitude)):
        h = np.sin((glat - la) / 2) ** 2 + np.cos(la) * np.cos(glat) * np.sin((glon - lo) / 2) ** 2
        k = int(np.nanargmin(h))
        y, x = np.unravel_index(k, lat.shape)
        xs.append(x + 1)
        ys.append(y + 1)
        km.append(2 * EARTH_KM * np.arcsin(np.sqrt(h[k])))
    return np.array(xs), np.array(ys), np.array(km)


def site_cells(sites, first_file, grid_table=None):
    lat, lon = read_grid(first_file, grid_table)
    s = sites.copy()
    s["x"], s["y"], s["cell_km"] = nearest_cells(s, lat, lon)
    s["cell"] = "x" + s.x.astype(str) + "_y" + s.y.astype(str)
    s["cell_latitude"], s["cell_longitude"] = lat[s.y - 1, s.x - 1], lon[s.y - 1, s.x - 1]
    with Dataset(first_file) as nc:
        lu = first_hour(nc["LU_INDEX"]) if "LU_INDEX" in nc.variables else None
    s["lu_index"] = lu[s.y - 1, s.x - 1] if lu is not None else np.nan
    return s[["table", "name", "latitude", "longitude", "x", "y", "cell", "cell_latitude", "cell_longitude",
              "cell_km", "lu_index"]]


def variable_table(first_file):
    with Dataset(first_file) as nc:
        missing = [v for v in VARIABLES if v not in nc.variables]
        if missing:
            raise SystemExit(f"{first_file} lacks {missing}")
        names = [v for v in (*VARIABLES, "LU_INDEX") if v in nc.variables]
        return pd.DataFrame([dict(variable=v, units=getattr(nc[v], "units", ""),
                                  description=getattr(nc[v], "description", "")) for v in names])


def attribute_table(first_file):
    with Dataset(first_file) as nc:
        return pd.DataFrame([dict(name=k, value=str(nc.getncattr(k))) for k in nc.ncattrs()],
                            columns=["name", "value"])


def read_file(path, xi, yi):
    """Times (UTC) and each variable at the cells with 0-based indices xi, yi (float32, NaN where masked)."""
    y0, y1, x0, x1 = yi.min(), yi.max() + 1, xi.min(), xi.max() + 1
    out = {}
    with Dataset(path) as nc:
        tv = nc["Times"]
        tv.set_auto_mask(False)
        times = pd.to_datetime(chartostring(tv[:]), format="%Y-%m-%d_%H:%M:%S")
        for v in VARIABLES:
            box = nc[v][:, y0:y1, x0:x1]
            out[v] = np.ma.filled(np.ma.asarray(box[:, yi - y0, xi - x0], dtype=np.float32), np.nan)
    return times, out


def write_year(year, chunks, cells, folder, log):
    times = pd.DatetimeIndex(np.concatenate([t for t, _ in chunks]))
    values = {v: np.concatenate([d[v] for _, d in chunks]) for v in VARIABLES}
    keep = ~times.duplicated(keep="first")
    order = np.argsort(times[keep], kind="stable")
    times = times[keep][order]
    values = {v: a[keep][order] for v, a in values.items()}
    n, m = len(times), len(cells)
    columns = {"time": pa.array(np.repeat(times.to_numpy(), m), type=pa.timestamp("s")),
               "cell": pa.array(np.tile(cells, n)).dictionary_encode(),
               **{v: pa.array(values[v].ravel()) for v in VARIABLES}}
    # no nulls (a missing value is NaN), so that readers such as Julia's Arrow.jl give plain, not Union{Missing}, types
    schema = pa.schema([pa.field(k, c.type, nullable=False) for k, c in columns.items()])
    table = pa.table(columns, schema=schema)
    path = folder / f"tgw_{year}.arrow"
    feather.write_feather(table, path, compression="zstd")
    steps = times.to_series().diff().dropna()
    gaps = int((steps != pd.Timedelta("1h")).sum())
    nan = {v: int(np.isnan(values[v]).sum()) for v in VARIABLES}
    log(f"{year}: {n} hours, {times.min()} to {times.max()} UTC, {gaps} gaps; missing values "
        f"{ {v: k for v, k in nan.items() if k} or 'none'}; wrote {path}")


def extract(files, cells, folder, years=None, log=print):
    """Read the files in order; write each year once a later year has been read, and the rest at the end."""
    names = cells.cell.drop_duplicates().to_numpy()
    first = cells.drop_duplicates("cell")
    xi, yi = first.x.to_numpy() - 1, first.y.to_numpy() - 1
    buffer, start = {}, time.time()
    for k, f in enumerate(files):
        t, d = read_file(f, xi, yi)
        for y in sorted(set(t.year)):
            if years is not None and y not in years:
                continue
            sel = np.asarray(t.year == y)
            buffer.setdefault(y, []).append((t[sel], {v: a[sel] for v, a in d.items()}))
        for y in [y for y in buffer if y < t.year.max()]:
            write_year(y, buffer.pop(y), names, folder, log)
        if k % 50 == 0 or k == len(files) - 1:
            log(f"  {k + 1}/{len(files)} {Path(f).name} ({time.time() - start:.0f} s)")
    for y in sorted(buffer):
        write_year(y, buffer.pop(y), names, folder, log)


def write_atomic(df, path):
    """Several array tasks write the same cells.csv; each writes a temporary file and renames it."""
    tmp = path.with_name(f".{path.name}.{os.getpid()}")
    df.to_csv(tmp, index=False)
    os.replace(tmp, path)


def main(argv=None):
    a = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    a.add_argument("tgw_dir")
    a.add_argument("experiment")
    a.add_argument("out_dir")
    a.add_argument("site_tables", nargs="+")
    a.add_argument("--years", type=parse_years, help="e.g. 1983,2015-2019 (default: every year in the files)")
    a.add_argument("--grid", help="CDO grid table, for files without XLAT and XLONG")
    a.add_argument("--max-files", type=int)
    args = a.parse_args(argv)
    hourly = Path(args.tgw_dir) / args.experiment / "hourly"
    files = sorted(hourly.glob("tgw_wrf_*_hourly_*.nc"))
    if not files:
        raise SystemExit(f"no tgw_wrf_*_hourly_*.nc files in {hourly}")
    files = select_files(files, args.years)
    files = files[:args.max_files] if args.max_files else files
    if not files:
        raise SystemExit(f"no file in {hourly} holds the years {args.years}")
    folder = Path(args.out_dir) / args.experiment
    folder.mkdir(parents=True, exist_ok=True)
    cells = site_cells(read_sites(args.site_tables), files[0], args.grid)
    write_atomic(cells, folder / "cells.csv")
    write_atomic(variable_table(files[0]), folder / "variables.csv")
    write_atomic(attribute_table(files[0]), folder / "attributes.csv")
    print(f"{args.experiment}: {len(files)} files, {len(cells)} sites in {cells.cell.nunique()} cells (farthest "
          f"{cells.cell_km.max():.1f} km from its cell's center)", flush=True)
    extract(files, cells, folder, set(args.years) if args.years else None, log=lambda m: print(m, flush=True))


if __name__ == "__main__":
    sys.exit(main())
