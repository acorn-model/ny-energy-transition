# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy>=1.26", "pandas>=2.2", "scipy>=1.11"]
# ///
"""Fit the model of Hydro-Québec's tie schedules (data/ties/hq_schedule.toml) to NYISO's scheduled interchange with
Hydro-Québec and Montréal's observed temperature. data/ties/README.md describes the model, the sources and how to
download them; hq_schedule.jl applies the fitted model.

Usage, from the repository root:
    uv run --script workflow/ties/fit_hq_schedule.py <NYISO folder> <ISD folder> <GHCNh folder> <out.toml>

<NYISO folder>: NYISO's monthly ExternalLimitsFlows zips, <yyyymm>01ExternalLimitsFlows_csv.zip, January 2016 on.
<ISD folder>: NOAA ISD's global-hourly files of Montréal-Trudeau airport, 71627094792_<year>.csv, 2016-2024.
<GHCNh folder>: GHCNh's files of the same airport, GHCNh_CAN07025251_<year>.psv, 2025 on.

Zone D is NYISO's interface "SCH - HQ - NY" (every scheduled interchange with Hydro-Québec but CHPE's) and CHPE is
"SCH - HQ_CHPE", both positive into New York. An hour's flow is the mean of its five-minute values, if it has at least
9 of 12. The fit leaves out spells of 24 hours or more whose flow is under 1 MW in magnitude (outages).
"""
import glob
import io
import sys
import zipfile

import numpy as np
import pandas as pd
from scipy.optimize import least_squares

LO, HI = -1000.0, 1500.0                       # zone D's export and import limits, MW
COLD = [10.0, 0.0, -10.0, -20.0]               # hinges of the temperature response, deg C
WARM = [20.0]
TMIN = -24.0                                   # daily means below this count as TMIN in the cold hinges
SEASONS = ["DJF", "MAM", "JJA", "SON"]
SEASON_OF = {12: 0, 1: 0, 2: 0, 3: 1, 4: 1, 5: 1, 6: 2, 7: 2, 8: 2, 9: 3, 10: 3, 11: 3}
REGIMES = {"surplus_2016_2022": list(range(2016, 2023)), "recent_2023_2026": [2023, 2024, 2025, 2026]}
# Zone D's annual net import (TWh) at each named level, and the regime whose shape it takes; README gives the reasons.
LEVELS = {"low": (-5.0, "recent_2023_2026"), "central": (1.0, "recent_2023_2026"),
          "high": (9.9, "surplus_2016_2022")}
BID_QUANTITY_MWH = 10_402_500.0                # CHPE's Tier 4 agreement
CHPE_CAP_MW = 1250.0
FLOOR_SHARE = 0.4                              # minimum delivery, share of the Bid Quantity per capability period
WINTER_MONTHS = [11, 12, 1, 2, 3, 4]
CHPE_SHAPE_START = pd.Timestamp("2026-08-01", tz="UTC")
# cold_ramp's settings: the days it is fitted to, the candidate starts, ends (deg C) and shares left, the bootstrap
# samples, and the temperatures reported
RAMP_YEARS = REGIMES["surplus_2016_2022"]
RAMP_MONTHS = [12, 1, 2]
RAMP_WARMEST = 5.0
RAMP_START = np.arange(-18.0, -7.5, 0.5)
RAMP_END = np.arange(-25.0, -14.5, 0.5)
RAMP_LEFT = np.arange(0, 1.001, 0.02)
RAMP_SAMPLES = 1000
RAMP_REPORT = [-12.0, -15.0, -18.0, -21.0]
INTERFACES = {"SCH - HQ - NY": "zone_d", "SCH - HQ_CHPE": "chpe"}
TZ = "America/New_York"


def read_nyiso(folder):
    """Hourly flows (UTC, hour beginning) of INTERFACES from the monthly zips; NYISO stamps five-minute intervals in
    Eastern prevailing time, and the repeated hour in November is resolved by order within each daily file."""
    frames = []
    for z in sorted(glob.glob(f"{folder}/*ExternalLimitsFlows_csv.zip")):
        with zipfile.ZipFile(z) as zf:
            for name in sorted(n for n in zf.namelist() if n.endswith(".csv")):
                df = pd.read_csv(io.BytesIO(zf.read(name)))
                df.columns = [c.strip().replace("(MW)", "(MWH)") for c in df.columns]
                if "Interface Name" not in df.columns or "Flow (MWH)" not in df.columns:
                    print(f"skipped {name}: unexpected header", file=sys.stderr)
                    continue
                df["iface"] = df["Interface Name"].astype(str).str.strip()
                df = df[df["iface"].isin(INTERFACES)]
                if df.empty:
                    continue
                ts = pd.to_datetime(df["Timestamp"], format="mixed")
                parts = []
                for _, g in df.groupby("iface", sort=False):
                    t = ts.loc[g.index].sort_index()
                    try:
                        u = t.dt.tz_localize(TZ, ambiguous="infer", nonexistent="shift_forward")
                    except Exception:
                        u = t.dt.tz_localize(TZ, ambiguous="NaT", nonexistent="shift_forward")
                    parts.append(u)
                df["utc"] = pd.concat(parts).sort_index().dt.tz_convert("UTC")
                frames.append(df[["utc", "iface", "Flow (MWH)"]])
    f = pd.concat(frames, ignore_index=True).rename(columns={"Flow (MWH)": "flow"})
    f["flow"] = pd.to_numeric(f["flow"], errors="coerce")
    f = f.dropna(subset=["utc"]).drop_duplicates(["utc", "iface"])
    f["hour"] = f["utc"].dt.floor("h")
    h = f.groupby(["hour", "iface"]).agg(flow=("flow", "mean"), n=("flow", "size")).reset_index()
    h = h[h["n"] >= 9]
    return h.pivot_table(index="hour", columns="iface", values="flow").rename(columns=INTERFACES)


def nearest_hour(t, v):
    df = pd.DataFrame({"t": t, "v": v}).dropna()
    df["hour"] = df["t"].dt.round("h")
    df["d"] = (df["t"] - df["hour"]).abs()
    return df.sort_values(["hour", "d"]).drop_duplicates("hour").set_index("hour")["v"]


def read_isd(folder):
    """Hourly 2 m temperature (deg C, UTC) from ISD's files of the airport: each observation goes to its nearest hour,
    the nearest one winning; report types FM-15, SY-MT, FM-12 and SAO with quality codes 0, 1, 4 and 5."""
    isd = []
    for f in sorted(glob.glob(f"{folder}/71627094792_*.csv")):
        d = pd.read_csv(f, usecols=["DATE", "REPORT_TYPE", "TMP"], dtype=str)
        d = d[d["REPORT_TYPE"].str.strip().isin(["FM-15", "SY-MT", "FM-12", "SAO"])]
        tv = d["TMP"].str.split(",", expand=True)
        val = pd.to_numeric(tv[0], errors="coerce")
        ok = (val != 9999) & tv[1].str.strip().isin(["0", "1", "4", "5"])
        isd.append(nearest_hour(pd.to_datetime(d["DATE"], utc=True)[ok], val[ok] / 10.0))
    isd = pd.concat(isd).sort_index()
    return isd[~isd.index.duplicated()]


def read_temperature(isd_folder, ghcnh_folder):
    """Hourly 2 m temperature (deg C, UTC): ISD's before 2025, and from 2025 and where ISD has none, GHCNh's (quality
    code 0, 1, 4, 5 or blank), also taken to the nearest hour; gaps of up to 3 hours interpolated."""
    isd = read_isd(isd_folder)
    gh = []
    for f in sorted(glob.glob(f"{ghcnh_folder}/GHCNh_*.psv")):
        d = pd.read_csv(f, sep="|", usecols=["DATE", "temperature", "temperature_Quality_Code"],
                        dtype={"temperature_Quality_Code": str})
        q = d["temperature_Quality_Code"]
        ok = q.isna() | q.isin(["", "0", "1", "4", "5"])
        gh.append(nearest_hour(pd.to_datetime(d["DATE"], utc=True)[ok],
                               pd.to_numeric(d["temperature"], errors="coerce")[ok]))
    gh = pd.concat(gh).sort_index()
    gh = gh[~gh.index.duplicated()]
    t = isd[isd.index < pd.Timestamp("2025-01-01", tz="UTC")].combine_first(gh)
    full = pd.date_range(t.index.min(), t.index.max(), freq="h")
    return t.reindex(full).interpolate(limit=3, limit_area="inside")


def outage_mask(x):
    z = (x.abs() < 1).astype(int)
    run = z.groupby((z != z.shift()).cumsum()).transform("size")
    return (z == 1) & (run >= 24)


def design(df, years):
    """The level (continuous and piecewise linear in time, with knots at each 1 January), month effects (2-12),
    hour effects by season (1-23) and the temperature hinges."""
    cols, names = [], []
    t = (df.index - pd.Timestamp(f"{min(years)}-01-01", tz="UTC")).total_seconds().values / (365.25 * 86400)
    cols += [np.ones(len(df)), t]
    names += ["L_const", "L_slope"]
    for k in range(1, len(years)):
        cols.append(np.maximum(t - k, 0))
        names.append(f"L_knot{k}")
    for m in range(2, 13):
        cols.append((df["month"] == m).astype(float).values)
        names.append(f"m_{m}")
    s = df["month"].map(SEASON_OF).values
    for k in range(4):
        for h in range(1, 24):
            cols.append(((s == k) & (df["hour"].values == h)).astype(float))
            names.append(f"d_{SEASONS[k]}_{h}")
    td = np.maximum(df["tday"].values, TMIN)
    for c in COLD:
        cols.append(np.maximum(c - td, 0))
        names.append(f"cold_{c:g}")
    for c in WARM:
        cols.append(np.maximum(df["tday"].values - c, 0))
        names.append(f"warm_{c:g}")
    return np.column_stack(cols), names


def fit(df, years):
    """Least squares of the clipped model, from the unclipped least-squares solution."""
    X, names = design(df, years)
    x = df["zone_d"].values
    th0 = np.linalg.lstsq(X, x, rcond=None)[0]

    def jac(th):
        z = X @ th
        return X * ((z > LO) & (z < HI))[:, None]

    sol = least_squares(lambda th: np.clip(X @ th, LO, HI) - x, th0, jac=jac, method="trf", x_scale="jac",
                        max_nfev=200)
    th = pd.Series(sol.x, index=names)
    pred = np.clip(X @ sol.x, LO, HI)
    nlev = len(years) + 1
    level = X[:, :nlev] @ sol.x[:nlev]
    th_level = {y: level[df["year"].values == y].mean() for y in years}
    r2 = 1 - np.sum((x - pred) ** 2) / np.sum((x - x.mean()) ** 2)
    dd = pd.DataFrame({"x": x, "p": pred, "day": df["day"].values}).groupby("day").mean()
    r2d = 1 - ((dd.x - dd.p) ** 2).sum() / ((dd.x - dd.x.mean()) ** 2).sum()
    return th, th_level, r2, r2d


def ramp(t, start, end, left):
    """The share still delivered on a day of mean temperature t: 1 from `start` up, `left` from `end` down, and linear
    between them."""
    return 1 - (1 - left) * np.clip((start - t) / (start - end), 0, 1)


def ramp_sums(z, t, week):
    """Every candidate ramp (start, end, share left), and each week's sums of g z and g^2 over its days, where g is the
    ramp's share on the day: arrays of candidates by weeks."""
    cand = np.array([(a, b, k) for a in RAMP_START for b in RAMP_END if b <= a - 1 for k in RAMP_LEFT])
    member = (week[:, None] == np.unique(week)[None, :]).astype(float)
    gz, gg = np.empty((len(cand), member.shape[1])), np.empty((len(cand), member.shape[1]))
    for i in range(0, len(cand), 2000):
        c = cand[i:i + 2000]
        g = ramp(t[None, :], c[:, [0]], c[:, [1]], c[:, [2]])
        gz[i:i + 2000], gg[i:i + 2000] = (g * z) @ member, (g * g) @ member
    return cand, gz, gg


def best_ramp(gz, gg, winter_of_week, counts):
    """For each column of `counts` (how often each week is drawn), the index of the candidate closest to the daily flows
    in least squares, and the sum of squares it explains. Given a ramp, each winter's best level is
    sum(g z) / sum(g^2), which explains sum(g z)^2 / sum(g^2)."""
    explained = 0
    for w in np.unique(winter_of_week):
        k = winter_of_week == w
        den = gg[:, k] @ counts[k]
        explained = explained + np.divide((gz[:, k] @ counts[k]) ** 2, den, out=np.zeros_like(den), where=den > 0)
    return explained.argmax(0), explained.max(0)


def cold_ramp(p):
    """The TOML lines of the ramp that, times a level for each winter, is closest to zone D's daily mean flows in the
    winters of RAMP_YEARS, with the 95% interval of its share at RAMP_REPORT from a bootstrap that resamples calendar
    weeks, so that a cold spell's days stay together."""
    d = p[p["year"].isin(RAMP_YEARS) & p["month"].isin(RAMP_MONTHS)].dropna(subset=["zone_d", "tday"])
    d = d[~outage_mask(d["zone_d"])]
    d = d.groupby("day").agg(z=("zone_d", "mean"), t=("tday", "first"), n=("zone_d", "size"), year=("year", "first"),
                             month=("month", "first"))
    d = d[(d["n"] >= 20) & (d["t"] < RAMP_WARMEST)]
    z, t, winter = d["z"].values, d["t"].values, (d["year"] + (d["month"] == 12)).values
    week = pd.to_datetime(d.index).to_period("W").start_time.values
    cand, gz, gg = ramp_sums(z, t, week)
    weeks, first = np.unique(week, return_index=True)
    fitted, explained = best_ramp(gz, gg, winter[first], np.ones((len(weeks), 1)))
    start, end, left = cand[fitted[0]]
    within = sum(((z[winter == k] - z[winter == k].mean()) ** 2).sum() for k in np.unique(winter))
    r2 = 1 - ((z ** 2).sum() - explained[0]) / within
    rng = np.random.default_rng(0)
    at, shares = np.array(RAMP_REPORT), []
    for _ in range(RAMP_SAMPLES // 100):
        counts = rng.multinomial(len(weeks), np.full(len(weeks), 1 / len(weeks)), size=100).T.astype(float)
        c = cand[best_ramp(gz, gg, winter[first], counts)[0]]
        shares.append(ramp(at[None, :], c[:, [0]], c[:, [1]], c[:, [2]]))
    lo, hi = np.quantile(np.concatenate(shares), [0.025, 0.975], axis=0)
    mild = z[(t > -15) & (t < 5)]
    print(f"cold ramp: {(mild > 1000).mean():.0%} of the days between -15 and 5 deg C above 1,000 MW; "
          f"{(t < -18).sum()} days below -18 deg C")
    print(f"cold ramp: {len(d)} days, start {start:g}, end {end:g}, share left {left:.2f}, R2 within winters {r2:.2f}")
    return ["", "# The share of CHPE's flow delivered on cold days with [hq] chpe = \"temperature\": 1 on days of mean",
            "# temperature start_c or warmer in Montréal, share_left at end_c or colder, and linear between them.",
            f"# Fitted to zone D's daily flows in December-February of {RAMP_YEARS[0]}-{RAMP_YEARS[-1]}.",
            "[chpe.cold]",
            f"start_c = {start:.1f}",
            f"end_c = {end:.1f}",
            f"share_left = {left:.2f}",
            f"days = {len(d)}",
            f"r2_within_winters = {r2:.2f}",
            "# the share at these temperatures, with its 95% interval",
            f"at_c = {toml_list(RAMP_REPORT, 1)}",
            f"share = {toml_list(ramp(at, start, end, left), 2)}",
            f"share_low = {toml_list(lo, 2)}",
            f"share_high = {toml_list(hi, 2)}"]


def toml_list(v, digits=3):
    return "[" + ", ".join(f"{round(float(x), digits)}" for x in v) + "]"


def toml_ints(v):
    return "[" + ", ".join(str(int(x)) for x in v) + "]"


def main(nyiso_folder, isd_folder, ghcnh_folder, out):
    flows = read_nyiso(nyiso_folder)
    temp = read_temperature(isd_folder, ghcnh_folder)
    p = pd.concat({"zone_d": flows["zone_d"], "chpe": flows.get("chpe"), "t2m": temp}, axis=1, sort=True)
    loc = p.index.tz_convert(TZ)
    p["year"], p["month"], p["hour"], p["day"] = loc.year, loc.month, loc.hour, loc.date
    p["tday"] = p.groupby("day")["t2m"].transform("mean")
    last = flows["zone_d"].dropna().index.max()

    lines = [
        "# The fitted model of Hydro-Québec's tie schedules, written by workflow/ties/fit_hq_schedule.py and read by",
        "# workflow/ties/hq_schedule.jl; data/ties/README.md describes the model and its sources. MW, deg C; hours",
        "# and months in Eastern prevailing time (America/New_York); positive into New York.",
        f"lo_mw = {LO}",
        f"hi_mw = {HI}",
        f"tmin_c = {TMIN}",
        f"cold_hinges_c = {toml_list(COLD, 1)}",
        f"warm_hinges_c = {toml_list(WARM, 1)}",
        "seasons = [" + ", ".join(f'"{s}"' for s in SEASONS) + "]   # Dec-Feb, Mar-May, Jun-Aug, Sep-Nov",
        f'fit_through = "{last:%Y-%m-%d %H:00} UTC"',
        "",
        "# Zone D's annual net import (TWh) at each named level and the fitted shape it takes.",
        "[zone_d.levels]",
    ]
    for k, (twh, shape) in LEVELS.items():
        lines.append(f'{k} = {{ twh = {twh}, shape = "{shape}" }}')
    for r, yrs in REGIMES.items():
        d = p[p["year"].isin(yrs)].dropna(subset=["zone_d", "tday"])
        d = d[~outage_mask(d["zone_d"])]
        th, lev, r2, r2d = fit(d, yrs)
        print(f"{r}: {len(d)} hours, R2 hourly {r2:.3f}, daily {r2d:.3f}")
        lines += ["", f"[zone_d.shapes.{r}]",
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

    c = p.loc[p.index >= CHPE_SHAPE_START].dropna(subset=["chpe"])
    shape = c.groupby("hour")["chpe"].mean()
    print(f"CHPE shape: {len(c)} hours from {c.index.min()} to {c.index.max()}, mean {shape.mean():.0f} MW")
    shape = shape / shape.mean()
    lines += ["", "[chpe]",
              f"bid_quantity_mwh = {BID_QUANTITY_MWH}",
              f"cap_mw = {CHPE_CAP_MW}",
              f"floor_share = {FLOOR_SHARE}",
              f"winter_months = {toml_ints(WINTER_MONTHS)}",
              f'shape_from = "{c.index.min():%Y-%m-%d} to {c.index.max():%Y-%m-%d}"',
              "# mean flow by hour of the day, 0-23, over its mean",
              f"diurnal = {toml_list(shape.reindex(range(24)).values, 4)}"]
    lines += cold_ramp(p)
    with open(out, "w") as f:
        f.write("\n".join(lines) + "\n")
    print("wrote", out)


if __name__ == "__main__":
    if len(sys.argv) != 5:
        sys.exit(__doc__)
    main(*sys.argv[1:5])
