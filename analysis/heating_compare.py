"""How strongly does daily NY demand rise with cold, in GenX's Demand_data and in a sienna_ny run? By GenX zone.

Usage: uv run python analysis/heating_compare.py <GenX case dir> <sienna run dir> <time-series dir> <weather year> <isd dir>

Fits daily mean load (MW) = a + b HDD + c CDD + d weekend, with degree-days from the daily mean temperature (NY
standard time, base 18 C) at one airport per NYISO zone (NOAA ISD-Lite), averaged over a GenX zone's NYISO zones.
GenX's demand uses 2012 weather (EFS profiles); its 8,760 hours are tried with Feb 29 dropped and with Dec 31
dropped, and the better fit is kept. The sienna_ny load is gross (baseline + ResStock + ComStock + EV, each scaled as
FULL_SIMULATION.jl scales it), in the weather year given, and each component is fitted on its own too.
b is MW of daily mean load per degree-day of heating.
"""
import gzip
import io
import json
import sys
from pathlib import Path

import numpy as np
import pandas as pd

genx, run, ts, year, isd = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), int(sys.argv[4]), Path(sys.argv[5])
GENX_ZONES = {2: "A", 3: "B", 4: "C&E", 5: "D", 6: "F", 7: "G-I", 8: "J", 9: "K"}
POOL = {"A": "A", "B": "B", "C": "C&E", "E": "C&E", "D": "D", "F": "F", "G": "G-I", "H": "G-I", "I": "G-I",
        "J": "J", "K": "K"}
STATION = {"A": "725280-14733", "B": "725290-14768", "C": "725190-14771", "D": "726223-94725", "E": "726227-94790",
           "F": "725180-14735", "G": "725036-14757", "H": "725037-94745", "I": "725037-94745", "J": "725030-14732",
           "K": "744865-14719"}
FALLBACK = {"D": "726227-94790"}            # Massena has no 1983 file: Watertown


def daily_temp(y):
    out = {}
    for z, s in STATION.items():
        f = isd / f"{s}-{y}.gz"
        if not f.exists():
            f = isd / f"{FALLBACK[z]}-{y}.gz"
        x = pd.read_csv(io.BytesIO(gzip.decompress(f.read_bytes())), sep=r"\s+", header=None, usecols=range(5),
                        names=["y", "m", "d", "h", "t"])
        t = pd.Series(np.where(x.t == -9999, np.nan, x.t / 10.0),
                      index=pd.to_datetime(dict(year=x.y, month=x.m, day=x.d, hour=x.h)))
        t = t.groupby(level=0).mean().reindex(pd.date_range(f"{y}-01-01", f"{y}-12-31 23:00", freq="h"))
        t = t.interpolate(limit_direction="both")
        out[z] = t.groupby((t.index - pd.Timedelta(hours=5)).normalize()).mean()   # NY standard-time days
    d = pd.DataFrame(out)
    d = d[d.index.year == y]
    return pd.DataFrame({p: d[[z for z in POOL if POOL[z] == p]].mean(axis=1) for p in GENX_ZONES.values()})


def fit(load_daily, temp_daily):
    hdd = (18 - temp_daily).clip(lower=0)
    cdd = (temp_daily - 18).clip(lower=0)
    wk = (load_daily.index.dayofweek >= 5).astype(float)
    X = np.column_stack([np.ones(len(hdd)), hdd, cdd, wk])
    coef, *_ = np.linalg.lstsq(X, load_daily.to_numpy(), rcond=None)
    r2 = 1 - ((load_daily - X @ coef) ** 2).sum() / ((load_daily - load_daily.mean()) ** 2).sum()
    return dict(base_mw=coef[0], heat_mw_per_hdd=coef[1], cool_mw_per_cdd=coef[2], r2=r2)


def to_daily(hourly, start, utc_offset):
    """hourly: (8760, pools) array starting at `start` (local standard time if utc_offset is 0, else UTC)."""
    idx = pd.date_range(start, periods=len(hourly), freq="h") - pd.Timedelta(hours=utc_offset)
    return pd.DataFrame(hourly, index=idx).groupby(idx.normalize()).mean()


# GenX, 2012 weather. Hour 1 is taken as Jan 1 00:00 NY standard time.
d = pd.read_csv(genx / "system" / "Demand_data.csv")
g = pd.DataFrame({p: d[f"Demand_MW_z{k}"].to_numpy(float) for k, p in GENX_ZONES.items()})
t12 = daily_temp(2012)
best = None
for drop in ("2012-02-29", "2012-12-31"):
    days = pd.date_range("2012-01-01", "2012-12-31").drop(pd.Timestamp(drop))
    hours = (days.repeat(24) + pd.to_timedelta(np.tile(np.arange(24), len(days)), unit="h"))
    gd = pd.DataFrame(g.to_numpy(), index=hours).groupby(hours.normalize()).mean()
    gd.columns = g.columns
    r2 = fit(gd.sum(axis=1), (t12.loc[gd.index] * (g.sum() / g.sum().sum())).sum(axis=1))["r2"]
    print(f"GenX alignment with {drop} dropped: NY R2 {r2:.3f}")
    if best is None or r2 > best[0]:
        best = (r2, gd, drop)
_, gd, drop = best
w = g.sum() / g.sum().sum()                     # GenX energy shares weight the NY temperature (same for both models)

# sienna_ny, its weather year; series hour 0 = Jan 1 00:00 UTC of that year
scaling = json.loads((run / "simulation.json").read_text())["load_scaling"]
comp = {}
for key, name in [("base", "baseline"), ("res", "resstock"), ("com", "comstock"), ("ev", "ev")]:
    cfg = pd.read_csv(run / "config" / "load" / f"load_{name}_config.csv")
    s = pd.read_csv(ts / f"load_{name}_{year}.csv", index_col=0)
    pf = cfg.groupby("zone").participation_factor.sum()
    by_pool = {p: np.zeros(len(s)) for p in GENX_ZONES.values()}
    for z in pf.index:
        by_pool[POOL[z]] += scaling[key] * pf[z] * s[z].to_numpy(float)
    comp[name] = to_daily(pd.DataFrame(by_pool).to_numpy(), f"{year}-01-01", 5)
    comp[name].columns = list(GENX_ZONES.values())
comp["gross"] = sum(comp.values())
ty = daily_temp(year)

rows = []
for p in list(GENX_ZONES.values()) + ["NY"]:
    tg = (t12.loc[gd.index] * w).sum(axis=1) if p == "NY" else t12.loc[gd.index, p]
    ta = (ty * w).sum(axis=1) if p == "NY" else ty[p]
    yg = gd.sum(axis=1) if p == "NY" else gd[p]
    rows.append(dict(zone=p, model="GenX (2012 weather)", **fit(yg, tg)))
    for name, c in comp.items():
        c = c.loc[c.index.year == year]
        yc = c.sum(axis=1) if p == "NY" else c[p]
        rows.append(dict(zone=p, model=f"sienna {name} ({year})", **fit(yc, ta.loc[yc.index])))
r = pd.DataFrame(rows)
pd.set_option("display.width", 200)
print(f"\nGenX days aligned with {drop} dropped")
print(r.round(3).to_string(index=False))
print("\nmean daily temperature (C), NY weighted: 2012", round((t12 * w).sum(axis=1).mean(), 2), f"| {year}",
      round((ty * w).sum(axis=1).mean(), 2), "| HDD sum 2012", round((18 - (t12 * w).sum(axis=1)).clip(lower=0).sum()),
      f"| {year}", round((18 - (ty * w).sum(axis=1)).clip(lower=0).sum()))
