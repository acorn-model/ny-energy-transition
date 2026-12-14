# data/hydro

`workflow/hydro/hydro.jl` writes the hourly capacity factors of ACORN's six New York hydro units from two hydropower
data sets, for the historical climate and for TGW's future experiments. Their files are not in this repository; the
script takes their paths as arguments. This folder holds one table the script reads, `tgw_great_lakes_warming.csv`
(below).

- Liu et al. (2025), Energy, https://doi.org/10.1016/j.energy.2025.137937: hourly output of the Robert Moses Niagara
  and Robert Moses - St. Lawrence plants. `hydro.jl` reads one file per plant and year from one folder (`--liu-dir`):
  `RMN_<year>.csv` for Niagara and `STL_<year>.csv` for St. Lawrence, each with 8,760 rows and the output in MW in a
  column named HydroPower. It takes the rows as hours ending in local standard time and shifts them 5 hours to UTC.
  The output is constant within each quarter-month (days 1-8, 9-15, 16-23 and 24 to the month's end; in February 1-7,
  8-14, 15-21 and 22-28), and `hydro.jl` also writes the quarter-month of each hour, so that ACORN can hold the plants
  to each quarter-month's energy rather than to its hourly mean (ACORN's `hydro_energy_periods` option). The files
  stamp the hour ending at midnight with the next day's date, and that hour belongs to the next day's quarter-month.
- Bracken et al. (2025), Scientific Data, https://doi.org/10.1038/s41597-025-05097-3 (GODEEEP-hydro): weekly output of
  US hydropower plants, 1982-2019, and projections for TGW's four future scenarios, 2021-2099. The study uses version
  1.2.0, https://doi.org/10.5281/zenodo.17873037 (CC0 1.0; the record holds one zip file, and the concept DOI
  https://doi.org/10.5281/zenodo.13776944 resolves to the latest version). `hydro.jl` reads two of its tables:
  - `--godeeep-plants`: `godeeep_hydro_plants.csv`, one row per plant, with the columns eia_id, plant (its name), state
    and nameplate_capacity (MW);
  - `--godeeep-weekly`: `hist_weekly.parquet` for the historical climate, or a future scenario's
    `<scenario>_weekly.parquet`, with one row per plant and week and the columns datetime (the week's first day),
    eia_id, plant (its name), p_avg (the week's mean output, MW) and scenario. A CSV file with these columns, gzipped
    or not, will also do.

  Version 1.2.0 drops two predictors (year and month) that version 1.1's plant regressions used by mistake. The files
  that acorn-julia's `src/python/hydro_utils.py` reads, `godeeep-hydro-plants.csv` and
  `godeeep-hydro-historical-weekly.csv`, are from an earlier version, and their historical output of the small New York
  plants differs: Rochester 5's 1982-2019 mean is 19.4 MW in them and 12.5 MW in version 1.2.0, and Neversink's 6.2 and
  4.1 MW. The historical and future series should come from the same version.

  The whole tables or only their New York rows will do: `hydro.jl` keeps the plants whose state is NY and looks up,
  by the weekly table's plant name, the four other units that the least-cost run's `config/gen/hydro_config.csv`
  names (from ACORN's `test_run`: Rochester 5, Bennetts Bridge, Spier Falls and Neversink).

## Future climates

For a future climate (`--climate`, a key of `study.toml`'s `[climates]`, such as `rcp45cooler_2020_2059`), the
weather year y is TGW's historical weather of year 1980 + (y - <first year of the experiment>) with the experiment's
warming, since each TGW future experiment repeats 1980-2019 (Jones et al. 2023, Scientific Data,
https://doi.org/10.1038/s41597-023-02485-5). Year 2040 of rcp45cooler_2020_2059 is the weather of 2000, for example.

- Niagara and St. Lawrence: the historical year's hourly output from Liu et al. (above), with each quarter-month's
  output multiplied by a ratio from Liu et al.'s climate scenarios. The scenario runs are in the paper's data
  repository, https://github.com/AndersonEnergyLab-Cornell/ny-clcpa2050 (MIT License; commit ee6ff93), stored with
  Git LFS. `hydro.jl` reads three of its files from one folder (`--liu-scenarios`):
  - `Data/hydrodata/nypaNiagaraEnergy.climate.change.csv` and `nypaMosesSaundersEnergy.climate.change.csv`: each
    plant's energy in each quarter-month (columns Year, Month and QM, 1953-2019 and quarter-months 1-48), from the
    historical weather (the column named for the plant, scenario 0) and from each of 159 scenarios (the columns
    `<plant>.1` to `<plant>.159`);
  - `Data/temperature.changes.csv`: each scenario's temperature change (`scenario`, `temperature_change_deg_C`,
    0.95-5.64 C).

  Without git-lfs, the files can be downloaded from
  `https://media.githubusercontent.com/media/AndersonEnergyLab-Cornell/ny-clcpa2050/main/<path>`; their SHA-256
  checksums are in the repository's LFS pointer files. Liu et al. built the scenarios by applying monthly change
  factors from 46 CMIP6 models under four SSPs to 1952-2019 temperature and precipitation over the Great Lakes basin
  (section 2.3), so they differ in precipitation change (-3% to +14%) as well as in temperature change. The
  repository gives only the temperature change, and `hydro.jl` matches TGW's experiments to the scenarios on it.

  The ratio for a year and quarter-month is a scenario run's energy divided by the historical run's, for the same
  historical year and quarter-month. `hydro.jl` uses the scenarios whose temperature change is within `--window`
  (0.25 C) of the experiment's warming. The series in `shared/` take the median of their ratios. Those in `hydro_low/`
  and `hydro_high/` take the ratios of a single scenario, the one whose energy over 1980-2019 (both plants together)
  is the lowest or the highest. When no scenario is within the window, as for rcp85hotter_2060_2099 (6.17 C,
  above the warmest scenario's 5.64 C), `hydro.jl` takes the scenarios within the window of the warmest (or coolest)
  scenario, warns, and sets `extrapolation` in `hydro_delta.csv`. The series then hold the warming at about the
  warmest scenario's, and probably understate the change in output.
- The four small units: GODEEEP's projections for the experiment's scenario (Bracken et al. 2025, above), in year y
  itself, since GODEEEP runs on TGW's weather. `--godeeep-weekly` is then that scenario's weekly file
  (`rcp45cooler_weekly.parquet`, ...); the plant table is the same.

`tgw_great_lakes_warming.csv` gives each TGW future experiment's warming: the mean 2-m temperature of ny-load-model's
Ontario (`ON`), ATSI and ComEd (`COMED`) zones over the experiment, less their mean over historical_1980_2019, and
the mean of the three (`warming_c`, degrees C). We assume the warming of these three zones is the warming over the
Great Lakes basin, which none of the TGW extractions covers; the zones' population centers (Toronto, Cleveland and
Chicago) lie on Lakes Ontario, Erie and Michigan. `workflow/hydro/warming.jl` wrote it from ny-load-model's
`T2_zones_<experiment>.parquet` files:

```
julia +1.12 --project=workflow workflow/hydro/warming.jl <T2_zones folder> data/hydro/tgw_great_lakes_warming.csv
```

Liu et al.'s temperature changes are relative to their historical weather (1952-2019) and TGW's to 1980-2019; the
difference between the two baselines is not corrected for.
