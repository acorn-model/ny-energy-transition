# Weather-event catalog

These scripts find the historical periods that could stress New York's 2040 power system (cold snaps, heat waves, wind
and solar droughts, and days of high net load) in the study's hourly series, and pair each one with the same dates in
the warmed climates.

The warmed climates are TGW's 2020-2059 experiments, which replay the weather of 1980-2019 with a warming signal
([Jones et al. 2023](https://doi.org/10.1038/s41597-023-02485-5)). Year y of a warmed climate has the weather of y - 40,
hour by hour, including after 29 February in leap years. The catalog can therefore show how an event's severity changes
with warming and whether it still crosses a threshold. It cannot show how often such weather would occur in a warmer
climate, because the sequence of weather patterns is the same in every climate. A larger number of heat waves in a
warmed climate means that more of the same days are hot enough to count.

## Definitions

`definitions.toml` holds the definitions and their sources. Every percentile is taken from the historical climate,
1982-2019, and a day runs from midnight to midnight Eastern Standard Time.

| Type | Definition | An event is consecutive days with | At least |
| --- | --- | --- | --- |
| `cold_snap` | fixed | mean temperature below the 5th percentile of November to March | 2 days |
| `heat_wave` | fixed | mean temperature above the 95th percentile of May to September | 2 days |
| `wind_drought` | fixed | wind capacity factor below the 10th percentile of all days | 1 day |
| `solar_drought` | fixed | solar capacity factor below the 10th percentile of all days | 1 day |
| `wind_solar_drought` | fixed | both of the above | 1 day |
| `high_net_load` | need | net load above the portfolio's 90th percentile for the season | 1 day |

The fixed definitions use temperature and capacity factors, weighted the same way for every portfolio, so every
portfolio has the same fixed events. Statewide temperature is the zones' mean, weighted by their mean historical load.
The capacity factors are weighted by the capacity of `cp_rng/lc`, `study.toml`'s reference run, and solar includes
utility-scale and distributed units.

The need definition depends on the portfolio. Net load is gross load less available wind, solar and hydro, before
curtailment. Imports are not subtracted, and neither are storage or thermal units. A day is a high-net-load day when
wind, solar and hydro produce less than the day's load minus the level. The level is the same number of MW in every
climate, but the output needed to stay under it changes with the load. The same wind and sun can then give a
high-net-load day in one climate and not in another. Winter (October to March) and summer (April to September) have
their own levels, since warming lowers heating demand and raises cooling demand. Each portfolio's level is its own
percentile, so every portfolio has the same number of historical high-net-load days, and that number cannot rank
portfolios.

Zones have the same types with their own thresholds. Zones without wind or solar have no droughts of that kind.

## Running it

`extract.py` copies the series out of the data root and needs only Python's standard library, so it can run on a cluster
over SSH. The other scripts run on Python 3.12 with numpy 2.5.5 and pandas 3.1.2, the versions in `uv.lock`. A climate
takes about 42 MB, compressed. From the repository root:

```
E=work/events; X=analysis/weather_events/extract.py; mkdir -p $E
py() { uv run --no-project --python 3.12 --with numpy==2.5.5 --with pandas==3.1.2 python "$@"; }
for c in historical rcp45cooler_2020_2059 rcp45hotter_2020_2059 rcp85cooler_2020_2059 rcp85hotter_2020_2059; do
    python3 $X series <data root> $c | gzip > $E/$c.csv.gz
done
python3 $X capacity <data root> | gzip > $E/capacity.csv.gz
python3 $X shedding <results root> --runs <runs> | gzip > $E/shedding.csv.gz
python3 $X run-years <results root> --runs <runs> > $E/run_years.csv
py analysis/weather_events/catalog.py $E $E/catalog --runs <runs>
py analysis/weather_events/check_shedding.py $E $E/shedding.csv.gz $E/run_years.csv $E/catalog --runs <runs>
py -m unittest discover analysis/weather_events
```

`--set` changes a definition for one execution of a script, as in `--set need.above=95 fixed.cold_snap.min_days=1`. It
can be given more than once, but each key, such as `need.above`, only once.

`catalog.py` always includes the reference run, `cp_rng/lc`. `check_shedding.py` gives the share of the runs' load
shedding in the historical climate that falls inside each type of event. It counts only the runs that `--runs` names,
for one model variant (`--variant`, by default `base`; extract any other first with `extract.py --variants`). It stops
and names the run and year if a historical year is not finished, or if the year's shed energy in `shedding.csv.gz`
differs from `run_years.csv` by more than 10 MWh and more than 0.1%.

## The catalog's columns

`weather_events.csv` holds the fixed definitions' events, and `net_load_events.csv` the need definition's, for each run.
Each has a row per event:

- `type`, `definition`, `area` (NY or a zone) and `run`.
- `origin`: `historical`, or the warmed climate for an event that shares no day with a historical one of its type. These
  rows are a warmed climate's additional events, not all its events. A warmed climate's event that overlaps a historical
  one has no row of its own, even if it lasts longer. `counts.csv` counts every event and day.
- `season`, `start`, `end` and `days`: dates in the original weather year (`weather_year`), in Eastern Standard Time.
- `start_utc`, `end_utc` and `peak_utc`: the first and last hours and the peak hour in UTC, to match an event with a
  classification of weather patterns. The peak is the coldest or hottest hour for a cold snap or heat wave, and the
  hour of highest net load for the others (`cp_rng/lc`'s for a drought).
- `severity`: the sum over the event's days of the distance beyond the threshold, in standard deviations of the
  historical daily values ([Otero et al. 2022](https://doi.org/10.1016/j.renene.2022.10.091)), and for the compound
  drought the mean of its two parts. For `high_net_load`, it is in GW-days above the level.

Then come the columns of each climate, historical included, all over the event's dates:

- `<climate>.definitions`: which definitions at least one of the dates meets in that climate: `fixed`, `need`,
  `fixed+need` or `none`. In `weather_events.csv`, `fixed` means an event of the row's own type, and `need` a high net
  load of `cp_rng/lc`. In `net_load_events.csv`, `need` is the row's run's, and `fixed` means an event of any fixed
  type.
- `<climate>.types`: the fixed types with an event on those dates, joined by `+`. This is how the catalog records
  combinations such as a cold snap during a solar drought.
- `<climate>.days` and `<climate>.severity`: the days beyond the row's own threshold, and their severity.
- `<climate>.temperature_c`, `wind_cf`, `solar_cf`, `load_mw` and `net_load_mw`: means over the dates, and
  `net_load_peak_mw`, the highest hourly net load on them.
- `<climate>.need_share` (`weather_events.csv` only): the share of the runs with a high net load on those dates.

`counts.csv` gives the number of events and event days of every type in each climate, historical included, by area, by
season and by period of ten weather years (`period_years` in `definitions.toml`; the last period has eight). An event
counts in the season and period of its first day, and a day in its own, so the counts add up to the climate's totals.
The types overlap, so their counts do not add up to a number of days with any event. `high_net_load` is counted for each
run, statewide, and also by zone with `--zones`.

`change.csv` gives, statewide, by run, warmed climate and season, the change from the historical climate in
high-net-load events and days, in two parts. `moved_threshold` is the change when only the load warms: wind, solar and
hydro keep their historical output, and the output needed to stay under the level moves. `rest` is the further change
when their output warms too. The two add up to the whole change. `moved_threshold_if_last` is the first part when the
output changes before the load. Days are the clearer measure, because neighboring events merge as days are added.

## Limits

- The model's year has no 29 February, so 28 February and 1 March are neighbors in leap years, as they are in ACORN.
- The load series use 2019's weekdays in every year, so paired dates share a weekday. The weekday is not the real one.
- The RCP8.5 climates warm over 2020-2059, so an event of the 2010s is paired with more warming than one of the 1980s.
- ACORN moves the large hydro units' output within each quarter-month, but net load here uses the hourly series.
- Percentiles from 38 years say little about events rarer than about one in 38 years.
