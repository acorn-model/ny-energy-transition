# data/hydro

`workflow/hydro/hydro.jl` writes the hourly capacity factors of ACORN's six New York hydro units, and of the hydro in
New England and PJM, from two hydropower data sets. It does so for the historical climate and for TGW's future
experiments. The data sets' files are not in this repository; the script takes their paths as arguments. This folder
holds one table the script reads, `tgw_great_lakes_warming.csv` (below).

The section "New England and PJM" describes those regions' series. The section "Ontario (IESO)" describes the IESO hydro
units' series, which `workflow/weather/cf_neighbors.jl` makes from two tables that `workflow/hydro/ieso.jl` derives from
IESO's reports.

- Liu et al. (2025), Energy, https://doi.org/10.1016/j.energy.2025.137937: hourly output of the Robert Moses Niagara
  and Robert Moses - St. Lawrence plants. `hydro.jl` reads one file per plant and year from one folder (`--liu-dir`):
  `RMN_<year>.csv` for Niagara and `STL_<year>.csv` for St. Lawrence, each with 8,760 rows and the output in MW in a
  column named HydroPower. It takes the rows as hours ending in local standard time and shifts them 5 hours to UTC.
  The output is constant within each quarter-month (days 1-8, 9-15, 16-23 and 24 to the month's end; in February 1-7,
  8-14, 15-21 and 22-28), and `hydro.jl` also writes the quarter-month of each hour, so that ACORN can hold the plants
  to each quarter-month's energy rather than to its hourly mean (ACORN's `hydro_energy_periods` option). The files
  stamp the hour ending at midnight with the next day's date, and that hour belongs to the next day's quarter-month.

  Liu et al.'s series are simulations with the Great Lakes Regulation and Routing Model (GLRRM). They are to be
  replaced by series built from LOCA2 projections: monthly Lake Erie levels and Niagara River outflows for Robert Moses
  Niagara, and monthly Lake Ontario levels and outflows for Robert Moses - St. Lawrence.
- Bracken et al. (2025), Scientific Data, https://doi.org/10.1038/s41597-025-05097-3 (GODEEEP-hydro): weekly output of
  US hydropower plants, 1982-2019, and projections for TGW's four future scenarios, 2021-2099. The study uses version
  1.2.0, https://doi.org/10.5281/zenodo.17873037 (CC0 1.0; the record holds one zip file, and the concept DOI
  https://doi.org/10.5281/zenodo.13776944 resolves to the latest version). `hydro.jl` reads two of its tables:
  - `--godeeep-plants`: `godeeep_hydro_plants.csv`, one row per plant, with the columns eia_id, plant (its name), state,
    lat, lon, ba (its balancing authority) and nameplate_capacity (MW);
  - `--godeeep-weekly`: `hist_weekly.parquet` for the historical climate, or a future scenario's
    `<scenario>_weekly.parquet`, with one row per plant and week and the columns datetime (the week's first day),
    eia_id, plant (its name), p_avg (the week's mean output, MW) and scenario. A CSV file with these columns, gzipped
    or not, will also do;
  - `--godeeep-hist`: `hist_weekly.parquet` again, for a future climate whose Niagara and St. Lawrence series follow
    GODEEEP's change (below).

  Version 1.2.0 drops two predictors (year and month) that version 1.1's plant regressions used by mistake. The
  historical and future series come from this one version: `hydro.jl` stops if the historical file's scenario is not
  named `hist`, which earlier versions name `historical`. The files that acorn-julia's `src/python/hydro_utils.py`
  reads, `godeeep-hydro-plants.csv` and `godeeep-hydro-historical-weekly.csv`, are from an earlier version, and
  version 1.2.0 gives the small plants different historical series. Their mean output over 1982-2019 in `hydro.jl`'s
  series is 12.0 MW at Rochester 5 (19.1 MW from acorn-julia's files), 3.9 MW at Neversink (6.0 MW), 10.3 MW at Bennetts
  Bridge (9.7 MW) and 26.0 MW at Spier Falls (25.5 MW).

  For New York, `hydro.jl` keeps the plants whose state is NY and looks up, by the weekly table's plant name, the four
  other units that the least-cost run's `config/gen/hydro_config.csv` names (from ACORN's `test_run`: Rochester 5,
  Bennetts Bridge, Spier Falls and Neversink).

  GODEEEP counts weeks from January 1, so the last week of a year has only one day (two in a leap year), and most plants
  run at their maximum in it. `hydro.jl` leaves that week out for every series and for the ratios at Niagara and
  St. Lawrence (below): its days take the output of the week before.

## New England and PJM

`hydro_regions_<year>.csv` holds one capacity factor for each of ISONE, PJM_East and PJM_Rest: GODEEEP's weekly output
of the region's plants, summed, divided by their summed nameplate capacity. `cf_neighbors.jl` gives it to every hydro
unit of the region. The units' capacity is GenX's.

A region's plants are those that GODEEEP's plant table assigns to ISO-NE or PJM. PJM's go to PJM_East or PJM_Rest by
state and coordinates (`workflow/pjm.jl`).

| Region | GODEEEP plants | Their capacity (MW) | GenX's capacity (MW) | Mean capacity factor, 1982-2019 |
|---|---|---|---|---|
| ISONE | 170 | 1,707 | 1,465 | 0.41 |
| PJM_East | 3 | 546 | 574 | 0.38 |
| PJM_Rest | 76 | 2,762 | 2,505 | 0.30 |

Conowingo is 531 MW of PJM_East's capacity.

EIA's hourly data (Form EIA-930) count pumped storage with hydro and typically leave out plants on the distribution
system, so they are only a rough check. In 2019 they have 8.0 TWh in ISO-NE and 16.5 TWh in PJM, against 6.5 TWh and
10.4 TWh from GODEEEP's plants. In both data sets, the month with the lowest output in 2019 is August or September in
New England and September or October in PJM.

## Future climates

For a future climate (`--climate`, a key of `study.toml`'s `[climates]`, such as `rcp45cooler_2020_2059`), the
weather year y is TGW's historical weather of year 1980 + (y - <first year of the experiment>) with the experiment's
warming, since each TGW future experiment repeats 1980-2019 (Jones et al. 2023, Scientific Data,
https://doi.org/10.1038/s41597-023-02485-5). Year 2040 of rcp45cooler_2020_2059 is the weather of 2000, for example.

- The four small units, and the hydro in New England and PJM: GODEEEP's projections for the experiment's scenario
  (Bracken et al. 2025, above), in year y itself, since GODEEEP runs on TGW's weather. `--godeeep-weekly` is then that
  scenario's weekly file (`rcp45cooler_weekly.parquet`, ...); the plant table is the same.
- Niagara and St. Lawrence: the historical year's hourly output from Liu et al. (above), with each quarter-month's
  output multiplied by a ratio. `study.toml`'s `[hydro] future_large` chooses the ratio's source: GODEEEP's change at
  the two plants (`"godeeep"`, the default) or Liu et al.'s climate scenarios (`"liu"`). The study uses GODEEEP because
  it is driven by TGW's own weather, as the study's load, wind and solar are. Either way the ratio is
  constant within each quarter-month, so each quarter-month's energy is the historical year's times the ratio. Liu et
  al.'s output is constant within each quarter-month too, so the scaled output is, and `hydro_periods_<year>.csv` is
  the historical year's. `hydro_delta.csv`, in each folder of series, gives the method, its source and each plant's
  energy ratio for each experiment. `hydro.jl` stops if `shared/` holds series written by the other method, unless
  `--force` is given.

### Cap on the output of Niagara and St. Lawrence

A multiplied output can exceed what the plant can produce. `hydro.jl` therefore caps it at the plant's highest output in
Liu et al.'s files of 1980-2019, 2,392 MW at Niagara and 1,008 MW at St. Lawrence. For this it needs both plants' files
for all of those years, whichever years it writes.

At Niagara this looks like the plant's own limit, since its five highest years all peak between 2,385 and 2,392 MW. At
St. Lawrence, using the highest output on record as the limit is an assumption.

Without the cap, the highest output over 2022-2059 would be 2,887-3,437 MW at Niagara and 1,234-1,269 MW at St.
Lawrence in the four scenarios, with GODEEEP's ratios. The cap limits 4-7% of the quarter-months and lowers each
plant's energy by less than 1%. The ratios in `hydro_delta.csv` are before the cap.

### GODEEEP's change (`future_large = "godeeep"`)

The ratio for a quarter-month of year y is GODEEEP's energy at the plant in the quarter-month's calendar month of
year y, from the scenario's weekly file, divided by its energy in the same month of the historical year, from
`hist_weekly.parquet` (`--godeeep-hist`). Each week's mean output is spread over the week's days. GODEEEP's future
years follow its historical years as TGW pairs them: the weekly correlation between year y and year y - 40, over
2022-2059, is 0.73-0.80 at Niagara and 0.53-0.61 at St. Lawrence in the four scenarios, well above the correlation
for offsets of 38, 39, 41 and 42 years.

The ratio is monthly. GODEEEP's weekly output at Niagara runs from 0 MW to its 2,429 MW nameplate capacity (1% of
the historical weeks are below 170 MW), so weekly and quarter-month ratios are zero or infinite in some periods.
Monthly ratios are finite and keep GODEEEP's seasonal change: averaged over 2022-2059, Niagara's ratio is about 1
from January to June and 0.78-0.97 from July to December. They still vary from year to year: over 2022-2059,
Niagara's monthly ratios run from 0.08 to 1.74 (below 0.5 in 3 of 456 months in rcp45cooler and 14 in rcp85hotter,
in months when GODEEEP's Niagara output nears 0 MW) and St. Lawrence's from 0.69 to 1.51. GODEEEP's monthly files,
which come from separate monthly regressions, vary as much (Niagara's ratios reach 3.9), so they give no steadier
ratio, and the weekly files keep the large plants on the small units' source. Over 2022-2059, across the four
scenarios, GODEEEP's energy is 0.95-0.98 of its 1982-2019 energy at Niagara and 1.00-1.01 at St. Lawrence.

### Liu et al.'s scenarios (`future_large = "liu"`)

The scenario runs are in the paper's data repository, https://github.com/AndersonEnergyLab-Cornell/ny-clcpa2050 (MIT
License; commit ee6ff93), stored with Git LFS. `hydro.jl` reads three of its files from one folder
(`--liu-scenarios`), and the warming of each TGW experiment from `tgw_great_lakes_warming.csv` (`--warming`, below):
- `Data/hydrodata/nypaNiagaraEnergy.climate.change.csv` and `nypaMosesSaundersEnergy.climate.change.csv`: each
  plant's energy in each quarter-month (columns Year, Month and QM, 1953-2019 and quarter-months 1-48), from the
  historical weather (the column named for the plant, scenario 0) and from each of 159 scenarios (the columns
  `<plant>.1` to `<plant>.159`);
- `Data/temperature.changes.csv`: each scenario's temperature change (`scenario`, `temperature_change_deg_C`,
  0.95-5.64 C).

Without git-lfs, the files can be downloaded from
`https://media.githubusercontent.com/media/AndersonEnergyLab-Cornell/ny-clcpa2050/main/<path>`; their SHA-256
checksums are in the repository's LFS pointer files. Liu et al. built the scenarios by applying monthly change factors
from 46 CMIP6 models under four SSPs to 1952-2019 temperature and precipitation over the Great Lakes basin (section
2.3), so they differ in precipitation change (-3% to +14%) as well as in temperature change. The repository gives
only each scenario's temperature change, so `"liu"` matches TGW's experiments to the scenarios on temperature alone.

The ratio for a year and quarter-month is a scenario run's energy divided by the historical run's, for the same
historical year and quarter-month. `hydro.jl` uses the scenarios whose temperature change is within
`[hydro] liu_window` (0.25 C) of the experiment's warming. The series in `shared/` take the median of their ratios.
Those in `hydro_low/` and `hydro_high/` take the ratios of a single scenario, the one whose energy over 1980-2019
(both plants together) is the lowest or the highest. When no scenario is within the window, as for
rcp85hotter_2060_2099 (6.17 C, above the warmest scenario's 5.64 C), `hydro.jl` takes the scenarios within the window
of the warmest (or coolest) scenario, warns, and sets `extrapolation` in `hydro_delta.csv`. The series then hold the
warming at about the warmest scenario's, and probably understate the change in output.

`tgw_great_lakes_warming.csv` gives each TGW future experiment's warming: the mean 2-m temperature of NYLoadModel.jl's
Ontario (`ON`), ATSI and ComEd (`COMED`) zones over the experiment, less their mean over historical_1980_2019, and
the mean of the three (`warming_c`, degrees C). We assume the warming of these three zones is the warming over the
Great Lakes basin, which none of the TGW extractions covers; the zones' population centers (Toronto, Cleveland and
Chicago) lie on Lakes Ontario, Erie and Michigan. `workflow/hydro/warming.jl` wrote it from NYLoadModel.jl's
`T2_zones_<experiment>.parquet` files:

```
julia +1.12 --project=workflow workflow/hydro/warming.jl <T2_zones folder> data/hydro/tgw_great_lakes_warming.csv
```

Liu et al.'s temperature changes are relative to their historical weather (1952-2019) and TGW's to 1980-2019; the
difference between the two baselines is not corrected for.

## Ontario (IESO)

`workflow/hydro/ieso.jl` downloads IESO's hourly reports and writes two tables derived from them to the data root's
`ieso/` folder. From those tables, `cf_neighbors.jl` gives every IESO hydro unit the capacity factor

```
cf(t) = w GL(t) + (1 - w) R(month, hour)
```

where:

- `w` is the share of Sir Adam Beck (I, II and the pump-generating station) and Saunders in the hydro capacity of
  IESO's reports, over 2023-2025. These two plants are on the Niagara and St. Lawrence rivers, opposite New York's
  Niagara and St. Lawrence plants.
- `GL(t)` is the weighted mean of New York's Niagara (`hydro_00`) and St. Lawrence (`hydro_03`) series, with Beck's
  and Saunders's capacities as the weights, after each series is multiplied by a fixed factor and capped at 1. Each
  factor makes its series' mean over 2010-2019 equal the observed mean capacity factor of the Ontario plant on the
  same river over those years. Because the factors are the same in every year, the rescaled series keep the relative
  differences between years in New York's series, and the change in output that `hydro.jl` gives a future climate,
  up to the cap. The cap at 1 never binds in the historical weather years, 1982-2019.
- `R(month, hour)` is the mean capacity factor of the other hydro generators in IESO's reports over 2010-2025, by
  month and hour of day. It is the same in every weather year and every climate: we assume that the rest of Ontario's
  hydro varies only with the month and the hour of day. Its months and hours are on Eastern Standard Time: hour h is
  IESO's delivery hour h, which ends at h:00 EST. `cf_neighbors.jl` stamps each hour with the UTC time at which it
  begins; it moves the stamp back 5 hours and takes R at the delivery hour that begins then.

The two tables are:

- `ieso_hydro_parameters.csv` (name, value, description): `w` (`great_lakes_share`), Beck's, Saunders's and the total
  hydro capacity, Beck's and Saunders's mean capacity factors, the means of New York's two series over 2010-2019, and
  the two factors;
- `ieso_hydro_rest_cf.csv` (month, hour, cf): R's 288 values.

The IESO units have the capacity that `study.toml`'s `[neighbors.fleet.IESO]` gives, 11,308 MW: 9,308 MW of existing
hydro and 2,000 MW of the new hydro in the reference scenario of IESO's 2026 Annual Planning Outlook. That is larger
than the hydro capacity in IESO's reports, so their output exceeds the hydro output in IESO's reports by about the ratio
of the two capacities.

### Sources and method

IESO's Generator Output and Capability reports give the hourly output and capability of each transmission-connected
generator of 20 MW or more; embedded generation is not reported. `ieso.jl` downloads them (about 250 MB) into the
folder given by `--downloads`, skipping files already there:

- the yearly workbooks `GOC-<year>.xlsx` for 2010-2018 and `GOC-2019-Jan-April.xlsx`, listed in IESO's data directory
  (https://www.ieso.ca/power-data/data-directory), from
  `https://www.ieso.ca/-/media/Files/IESO/Power-Data/data-directory/<file>`;
- the monthly reports for May 2019 to December 2025, which also give each generator's fuel type, from
  `https://reports-public.ieso.ca/public/GenOutputCapabilityMonth/PUB_GenOutputCapabilityMonth_<yyyymm>.csv`.

The hydro generators are those whose fuel type is HYDRO in the monthly reports, and SMOKY (Smoky Falls, reported until
2015). A generator's capacity in a year is the 99th percentile of its hourly capabilities above 0 MW. Over 2023-2025
it is the median of its yearly values, so that a reporting error in one year does not count. BECK1's capability in
March-June 2024, for example, was well above both its capability in other years and its highest output. Hours with no
hydro output at all are taken as reporting gaps and left out. The header of `ieso.jl` gives the details, and the
script prints each year's capacities, energy and mean capacity factors along with the terms.

Run `ieso.jl` after `hydro.jl`, and again whenever the Niagara and St. Lawrence series in the data root's
`time_series/historical/shared/` change, because the factors depend on those series:

```
julia +1.12 --project=workflow workflow/hydro/ieso.jl --data-root <data root> --downloads <folder>
```

IESO's Terms of Use (https://www.ieso.ca/Terms-of-Use, last updated 25 July 2022) grant "a limited,
non-exclusive, non-sublicensable, non-transferrable licence to use and reproduce the Content". `ieso.jl` therefore
downloads the reports and derives the tables on the machine that runs it, under those terms; neither the reports nor
the tables are in this repository or distributed with it.
