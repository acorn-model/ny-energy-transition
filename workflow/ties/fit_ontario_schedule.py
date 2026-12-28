# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=1.26", "pandas>=2.2", "scipy>=1.11"]
# ///
"""Fit Ontario's trade with Québec to IESO's hourly intertie flows: its shape, with the model and method of
fit_hq_schedule.py, and its yearly level at normal water, with the release rule of fit_hq_water.jl. data/ties/README.md
describes both and gives the downloads.

Usage, from the repository root:
    uv run --script workflow/ties/fit_ontario_schedule.py <IESO folder> <ISD folder> <GHCNh folder> data/ties

<IESO folder>: IESO's yearly intertie reports, PUB_IntertieScheduleFlowYear_<year>.csv, 2018 on.
<ISD folder> and <GHCNh folder>: Montréal-Trudeau airport's temperature, as for fit_hq_schedule.py.
The last folder holds quebec_water.csv, quebec_storage.csv, quebec_trade.csv and hq_water.toml, and gets the result,
ontario_schedule.toml.

IESO stamps each hour at its end, in Eastern Standard Time all year. An hour here is named by its start: with that
shift, IESO's flow to New York follows NYISO's schedules with Ontario with no lag, in winter and in summer. IESO counts
exports from Ontario as positive, so the signs are reversed: flows are positive into Ontario.

Nothing is deducted from Ontario's level for the two export contracts that started in 2026, unlike the levels of
fit_hq_water.jl (the README gives the evidence). IESO's hourly and yearly flows are not written, because its terms do
not allow passing them on.
"""
import glob
import os
import sys
import tomllib

import numpy as np
import pandas as pd

from fit_hq_schedule import COLD, SEASONS, TMIN, TZ, WARM, fit, outage_mask, read_temperature, toml_ints, toml_list

LO, HI = -1930.0, 1930.0                       # the line's capacity in the GenX case, MW
REGIMES = {"surplus_2018_2022": list(range(2018, 2023)), "recent_2023_2026": [2023, 2024, 2025, 2026]}
BASE_YEARS = list(range(2018, 2023))           # the years whose mean flow sets the level
SHARE_YEARS = list(range(2018, 2026))          # the years with both IESO's flows and Québec's generation and use


def read_ieso(folder):
    """Hourly flow from Québec into Ontario (MW), the sum of IESO's ties named PQ, by the hour's start in UTC."""
    out = []
    for f in sorted(glob.glob(f"{folder}/PUB_IntertieScheduleFlowYear_*.csv")):
        d = pd.read_csv(f, skiprows=3, header=[0, 1], dtype=str)
        tie = pd.Series([None if a.startswith("Unnamed") else a for a, _ in d.columns]).ffill()
        ties = [i for i, (t, (_, b)) in enumerate(zip(tie, d.columns)) if str(t).startswith("PQ.") and b == "Flow"]
        if len(ties) != 9:
            sys.exit(f"{os.path.basename(f)} has {len(ties)} ties with Québec, not 9")
        mw = d.iloc[:, ties].apply(lambda s: pd.to_numeric(s.str.replace(",", "")))
        start = pd.to_datetime(d.iloc[:, 0]) + pd.to_timedelta(d.iloc[:, 1].astype(int) - 1, unit="h")
        out.append(pd.Series(-mw.sum(axis=1, skipna=False).values, index=start.dt.tz_localize("Etc/GMT+5")))
    x = pd.concat(out).sort_index()
    if x.index.duplicated().any():
        sys.exit("IESO's files give an hour twice")
    return x.tz_convert("UTC")


def ols(X, y):
    """Least squares: the coefficients, their covariance and R2."""
    b = np.linalg.lstsq(X, y, rcond=None)[0]
    e = y - X @ b
    return b, e @ e / (len(y) - X.shape[1]) * np.linalg.inv(X.T @ X), 1 - e @ e / ((y - y.mean()) ** 2).sum()


def level(flow, ties):
    """The TOML lines of Ontario's share of a change in Québec's release and of its yearly flow at normal water: the
    mean of BASE_YEARS less the share times those years' mean release anomaly."""
    table = {n: pd.read_csv(f"{ties}/quebec_{n}.csv", index_col="year") for n in ("water", "storage", "trade")}
    with open(f"{ties}/hq_water.toml", "rb") as f:
        rule = tomllib.load(f)["rule"]
    water, stored = table["water"]["deviation_twh"], table["storage"]["january_twh"]
    normal = rule["normal_storage_twh"]
    anomaly = rule["inflow"] * water + rule["storage"] * (stored - normal)       # with the storage on record
    # the rule's covariance, for the standard error of the base years' mean anomaly
    y = [t for t in stored.index if t + 1 in stored.index]
    X = np.column_stack([np.ones(len(y)), water[y], stored[y]])
    _, cov, _ = ols(X, water[y].values - (stored[[t + 1 for t in y]].values - stored[y].values))
    x = np.array([1, water[BASE_YEARS].mean(), stored[BASE_YEARS].mean()])
    base, base_se = anomaly[BASE_YEARS].mean(), np.sqrt(x @ cov @ x)

    twh = flow.groupby(flow.index.tz_convert("Etc/GMT+5").year).agg(["sum", "size"])
    if (twh["size"][SHARE_YEARS] < 8760).any():
        sys.exit("IESO's files do not cover every hour")
    twh = twh["sum"] / 1e6
    net = (table["trade"]["generation_twh"] - table["trade"]["use_twh"])[SHARE_YEARS]
    b, c, r2 = ols(np.column_stack([np.ones(len(net)), net]), twh[SHARE_YEARS].values)
    share, share_se, mean = b[1], np.sqrt(c[1, 1]), twh[BASE_YEARS].mean()
    check = [t for t in SHARE_YEARS if t not in BASE_YEARS]
    error = mean + share * (anomaly[check] - base) - twh[check]
    print("yearly flow into Ontario, TWh:", twh.round(1).to_dict())
    print("predicted from the water and storage:", (mean + share * (anomaly[check] - base)).round(1).to_dict())
    print(f"share {share:.3f} (se {share_se:.3f}, R2 {r2:.2f}); base {mean:.2f} TWh, "
          f"anomaly {base:.1f} (se {base_se:.1f})")
    return [
        "# Ontario's share of a change in Québec's release, and its yearly net flow at normal water: base_twh less",
        "# the share times base_anomaly_twh, the mean release anomaly of base_years. TWh; se is a standard error.",
        "[level]",
        f"base_years = [{BASE_YEARS[0]}, {BASE_YEARS[-1]}]",
        f"base_anomaly_twh = {base:.1f}",
        f"base_anomaly_se = {base_se:.1f}",
        f"share = {share:.3f}",
        f"share_se = {share_se:.3f}",
        f"share_r2 = {r2:.2f}",
        f"base_twh = {mean:.2f}",
        f"normal_twh = {mean - share * base:.2f}",
        f"normal_se = {np.hypot(base * share_se, share * base_se):.1f}",
        f"# root-mean-square error of the yearly flow predicted from the water and storage in {check[0]}-{check[-1]}",
        f"check_rmse_twh = {np.sqrt((error ** 2).mean()):.1f}",
    ]


def main(ieso_folder, isd_folder, ghcnh_folder, ties):
    flow = read_ieso(ieso_folder)
    p = pd.concat({"flow": flow, "t2m": read_temperature(isd_folder, ghcnh_folder)}, axis=1, sort=True)
    loc = p.index.tz_convert(TZ)
    p["year"], p["month"], p["hour"], p["day"] = loc.year, loc.month, loc.hour, loc.date
    p["tday"] = p.groupby("day")["t2m"].transform("mean")
    lines = [
        "# Ontario's trade with Québec, fitted by workflow/ties/fit_ontario_schedule.py and read by",
        "# workflow/ties/hq_schedule.jl; data/ties/README.md describes it. MW, deg C; hours and months in Eastern",
        "# prevailing time; positive into Ontario. Fitted to data that are Copyright 2004-2026 Independent Electricity",
        "# System Operator, all rights reserved, and subject to the Terms of Use on www.ieso.ca.",
        f'fit_through = "{flow.last_valid_index():%Y-%m-%d %H:%M} UTC"',
        f"lo_mw = {LO}",
        f"hi_mw = {HI}",
        f"tmin_c = {TMIN}",
        f"cold_hinges_c = {toml_list(COLD, 1)}",
        f"warm_hinges_c = {toml_list(WARM, 1)}",
        "seasons = [" + ", ".join(f'"{s}"' for s in SEASONS) + "]   # Dec-Feb, Mar-May, Jun-Aug, Sep-Nov",
        "",
        *level(flow, ties),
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
    with open(f"{ties}/ontario_schedule.toml", "w") as f:
        f.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(*sys.argv[1:5])
