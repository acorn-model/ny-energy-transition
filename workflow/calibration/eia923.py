"""Monthly net generation of wind and solar plants from EIA-923, for calibrating capacity factors.

Usage: python workflow/calibration/eia923.py <zip folder> <site table> <out CSV> [--years 2012:2019]

Downloads EIA-923's annual archives f923_<year>.zip (https://www.eia.gov/electricity/data/eia923/) into <zip folder>,
skipping archives already there. In December 2026 the archives of 2008-2024 were in
https://www.eia.gov/electricity/data/eia923/archive/xls/ and those of 2025 and 2026 in
https://www.eia.gov/electricity/data/eia923/xls/; the script tries both. Each archive holds the workbook
EIA923_Schedules_2_3_4_5_..._<year>_Final_Revision.xlsx (the name varies by year).

From its sheet Page 1 Generation and Fuel Data, the script keeps the rows with prime mover WT (onshore wind), WS
(offshore wind) or PV (photovoltaic) of the plants in <site table>, a site table from eia860_sites.py. The sheet has
title rows above its header, which is the sixth row in 2012-2019. Netgen January to Netgen December (Netgen_Jan and so
on in 2013) are net generation in MWh; a plant with more than one row for a prime mover gets their sum. Months shown as
"." (before a plant came online or after it stopped) are left out, and so are EIA's State-Fuel Level Increment rows.

The respondent frequency of each plant comes from the sheet Page 6 Plant Frame (Reporting Frequency in 2012-2017,
Respondent Frequency from 2018): M for a plant that reports monthly and A for one that reports annually, as the
workbooks' Page 7 File Layout defines them. Form EIA-923's instructions
(https://www.eia.gov/survey/form/eia_923/instructions.pdf) did not ask annual respondents for monthly wind or solar
generation in the three versions whose approval expired in December 2015, May 2017 and March 2020, read from the
Internet Archive. The first asked for monthly data only on Schedules 3A, 5A and 8D, for steam-electric plants, and the
other two did not require monthly data on Schedule 3D, which collects wind and solar generation. The version at that
address in December 2026, whose approval expires in July 2029, does ask for it. In the files of 2012-2019, EIA filled
in the monthly values of annual respondents: within a state, year and prime mover, nearly every annual respondent's
monthly values are the same fractions of its annual total (to within 0.0001 for 552 of 553 wind and 3,598 of 3,618 PV
plant-years, among the plants of NYIS, ISNE and PJM in states with three or more annual respondents of one prime
mover), while those of monthly respondents differ from plant to plant. A fit to monthly generation should drop the
plants with frequency A. In 2019 they were most of the plants of the 2019 site table: 147 of 190 wind plants and 1,107
of 1,138 PV plants. In NYIS, 21 of 24 wind plants reported annually in 2017, against 4 of 23 in 2016, so a monthly fit
of NYIS wind has few plants after 2016.

Writes one row per plant, prime mover, year and month: plant_code, prime_mover, year, month, mwh and
respondent_frequency.
"""
import argparse
import io
import re
import sys
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

import pandas as pd

URLS = ["https://www.eia.gov/electricity/data/eia923/archive/xls/f923_{year}.zip",
        "https://www.eia.gov/electricity/data/eia923/xls/f923_{year}.zip"]
PAGE1 = "Page 1 Generation and Fuel Data"
PAGE6 = "Page 6 Plant Frame"
PRIME_MOVERS = ["WT", "WS", "PV"]
MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
NETGEN = re.compile(r"netgen[ _]([a-z]+)$")    # "Netgen\nJanuary", and "Netgen_Jan" in 2013


def parse_years(text):
    a, _, b = text.partition(":")
    return list(range(int(a), int(b or a) + 1))


def download(year, folder):
    path = Path(folder) / f"f923_{year}.zip"
    if not path.exists():
        for url in URLS:
            try:
                with urllib.request.urlopen(url.format(year=year), timeout=300) as r:
                    data = r.read()
            except urllib.error.HTTPError:
                continue
            if data[:2] == b"PK":                 # eia.gov redirects a missing file to an HTML page
                break
        else:
            raise SystemExit(f"no f923_{year}.zip at {[u.format(year=year) for u in URLS]}")
        tmp = path.with_suffix(".part")
        tmp.write_bytes(data)
        tmp.replace(path)
    return path


def with_header(sheet, names):
    """The sheet below its header row, the first row with a cell in names; column names lowercased, spaces joined."""
    for i in range(min(10, len(sheet))):
        columns = [" ".join(str(c).split()).lower() for c in sheet.iloc[i]]
        if any(c in names for c in columns):
            out = sheet.iloc[i + 1:].copy()
            out.columns = columns
            return out
    raise SystemExit(f"no header row with any of {names}")


def read_year(path, year, plants):
    with zipfile.ZipFile(path) as z:
        names = [n for n in z.namelist() if "Schedules_2_3_4_5" in n and n.endswith(".xlsx")]
        if len(names) != 1:
            raise SystemExit(f"expected one Schedules_2_3_4_5 workbook in {path.name}, found {names}")
        sheets = pd.read_excel(io.BytesIO(z.read(names[0])), sheet_name=[PAGE1, PAGE6], header=None, dtype=object)
    g = with_header(sheets[PAGE1], {"plant id"})
    g = g[g["reported prime mover"].isin(PRIME_MOVERS)]
    g = g.assign(plant_code=g["plant id"].astype(int))
    g = g[g.plant_code.isin(plants)]              # also drops EIA's State-Fuel Level Increment rows (plant 99999)
    if (pd.to_numeric(g["year"]) != year).any():
        raise SystemExit(f"{names[0]} holds years {sorted(g['year'].unique())}, not {year}")
    netgen = {c: MONTHS.index(m.group(1)[:3]) + 1 for c in g.columns if (m := NETGEN.match(c))}
    if sorted(netgen.values()) != list(range(1, 13)):
        raise SystemExit(f"{names[0]}: expected twelve Netgen columns, found {list(netgen)}")
    long = g.melt(id_vars=["plant_code", "reported prime mover"], value_vars=list(netgen), var_name="month",
                  value_name="mwh")
    long["mwh"] = pd.to_numeric(long.mwh, errors="coerce")       # "." where a plant was not operating
    long["month"] = long.month.map(netgen)
    out = (long.groupby(["plant_code", "reported prime mover", "month"]).mwh.sum(min_count=1).dropna().reset_index()
           .rename(columns={"reported prime mover": "prime_mover"}))

    frame = with_header(sheets[PAGE6], {"plant id", "eia plant id"})
    plant = "plant id" if "plant id" in frame.columns else "eia plant id"
    frequency = next(c for c in frame.columns if c.startswith(("reporting frequency", "respondent frequency")))
    frame = frame[pd.to_numeric(frame[plant], errors="coerce").notna()]
    frame = pd.DataFrame(dict(plant_code=frame[plant].astype(int),
                              respondent_frequency=frame[frequency].astype(str).str.strip()))
    if frame.plant_code.duplicated().any():
        raise SystemExit(f"{names[0]}: plants listed twice in {PAGE6}")
    out = out.merge(frame[["plant_code", "respondent_frequency"]], on="plant_code", how="left", validate="many_to_one")
    out.insert(2, "year", year)
    return out[["plant_code", "prime_mover", "year", "month", "mwh", "respondent_frequency"]]


def main(argv=None):
    a = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    a.add_argument("zip_dir")
    a.add_argument("sites", help="site table from eia860_sites.py (its plant_code column is used)")
    a.add_argument("out")
    a.add_argument("--years", type=parse_years, default=parse_years("2012:2019"),
                   help="first:last year, e.g. 2012:2019 (the default)")
    args = a.parse_args(argv)
    plants = set(pd.read_csv(args.sites, usecols=["plant_code"]).plant_code)
    Path(args.zip_dir).mkdir(parents=True, exist_ok=True)
    out = pd.concat([read_year(download(y, args.zip_dir), y, plants) for y in args.years], ignore_index=True)
    unknown = sorted(set(out.plant_code[out.respondent_frequency.isna()]))
    if unknown:
        raise SystemExit(f"no respondent frequency for the plants {unknown}")
    Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    out.to_csv(args.out, index=False, float_format="%.6g")
    keys = ["year", "prime_mover"]
    summary = pd.DataFrame(dict(
        plants=out.groupby(keys).plant_code.nunique(),
        annual_respondents=out[out.respondent_frequency == "A"].groupby(keys).plant_code.nunique(),
        gwh=out.groupby(keys).mwh.sum() / 1e3)).fillna(0)
    print(summary.round(1).to_string())
    print(f"wrote {args.out}: {len(out)} plant-months of {out.plant_code.nunique()} of the {len(plants)} plants "
          f"in {args.sites}")


if __name__ == "__main__":
    sys.exit(main())
