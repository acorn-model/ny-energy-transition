# data/hydro

`workflow/hydro/hydro.jl` writes the hourly capacity factors of ACORN's six New York hydro units from two historical
hydropower data sets. Their files are not in this repository; the script takes their paths as arguments.

- Liu et al. (2025), Energy, https://doi.org/10.1016/j.energy.2025.137937: hourly output of the Robert Moses Niagara
  and Robert Moses - St. Lawrence plants. `hydro.jl` reads one file per plant and year from one folder (`--liu-dir`):
  `RMN_<year>.csv` for Niagara and `STL_<year>.csv` for St. Lawrence, each with 8,760 rows and the output in MW in a
  column named HydroPower. It takes the rows as hours ending in local standard time and shifts them 5 hours to UTC.
  The output is constant within each quarter-month (days 1-8, 9-15, 16-23 and 24 to the month's end; in February 1-7,
  8-14, 15-21 and 22-28), and `hydro.jl` also writes the quarter-month of each hour, so that ACORN can hold the plants
  to each quarter-month's energy rather than to its hourly mean (ACORN's `hydro_energy_periods` option). The files
  stamp the hour ending at midnight with the next day's date, and that hour belongs to the next day's quarter-month.
- Bracken et al. (2025), Scientific Data, https://doi.org/10.1038/s41597-025-05097-3 (GODEEEP-hydro): weekly output of
  US hydropower plants, 1982-2019. `hydro.jl` reads two of its tables, which acorn-julia's `src/python/hydro_utils.py`
  reads as `godeeep-hydro-plants.csv` and `godeeep-hydro-historical-weekly.csv`:
  - `--godeeep-plants`: one row per plant, with the columns eia_id, plant (its name), state and nameplate_capacity
    (MW);
  - `--godeeep-weekly`: one row per plant and week, with the columns datetime (the week's first day), eia_id, plant
    (its name) and p_avg (the week's mean output, MW). The file may be gzipped.

  The whole tables or only their New York rows will do: `hydro.jl` keeps the plants whose state is NY and looks up,
  by the weekly table's plant name, the four other units that the least-cost run's `config/gen/hydro_config.csv`
  names (from ACORN's `test_run`: Rochester 5, Bennetts Bridge, Spier Falls and Neversink).
