# data/weather

- `offshore_sites.csv`: the place whose weather each neighboring region's offshore wind takes.
- `tgw_radiation.csv`: how often TGW's runs computed sunlight, and by how many minutes its sun's position is off, for
  each period.

## Offshore sites

`offshore_sites.csv` gives, for each neighboring region with offshore wind, the place whose TGW weather its offshore
units take (columns `region`, `latitude` and `longitude`, in degrees). `workflow/weather/cf_neighbors.jl` uses the
extracted TGW cell nearest that place, and stops if the cell is more than 5 km away. IESO has no offshore wind. New
York's own offshore units take the cell nearest their coordinates, in the New York Bight.

| Region | Place | Coordinates |
| --- | --- | --- |
| ISONE | Block Island's wind farm, Rhode Island | 41.105 N, 71.523 W |
| PJM_East | the New York Bight, in the cell of New York's own offshore units | 40.337 N, 73.280 W |
| PJM_Rest | off the coast of Maryland | 38.117 N, 75.148 W |

### Choice of the places

Few of the TGW cells extracted for this study are over the ocean, and none are in the lease areas off New Jersey,
Maryland or Massachusetts. ISONE takes the cell of Block Island's wind farm, whose generation the offshore factor is
fitted to, and PJM_Rest the only extracted ocean cell off Maryland. PJM_East takes the cell of New York's own offshore
units, for the reason below.

We compared the 10 m wind of each region's cell with ERA5's at a point in its lease area, in every hour of 2012-2019:

| Region | ERA5's point | Mean wind, TGW over ERA5 | Correlation of daily means |
| --- | --- | --- | --- |
| New York | 40.25 N, 73.25 W | 1.08 | 0.93 |
| ISONE | 41.00 N, 70.50 W | 1.00 | 0.93 |
| PJM_East | 39.25 N, 74.00 W | 1.07 | 0.88 |
| PJM_Rest | 38.25 N, 74.75 W | 0.97 | 0.91 |

At NOAA's buoy 44025, in the New York Bight, TGW's mean 10 m wind in 2012-2019 is within about 10% of the measured mean
at every hour of the day, in summer (June-August) and in winter (December-February). The buoy's wind is raised from 4.1
m to 10 m by a log profile. The wind at the units' 100 m hub height was not compared.

The extracted water cell nearest the New Jersey lease area is at the shore by Atlantic City (39.336 N, 74.485 W). In
June-August, its mean wind from midnight to 06:00 EST is 0.74 times the afternoon's (12:00-17:00). ERA5 has no such drop
in the lease area (1.00), nor does TGW in the New York Bight (1.01). PJM_East therefore takes the New York Bight's cell.
The Maryland cell has a weaker form of this cycle: 0.83, against 1.01 in ERA5.

PJM_East's offshore wind is therefore the same as New York's in every hour. This overstates how closely the two vary
together: in ERA5, the daily mean winds at their two points have a correlation of 0.93.

ERA5 is Copernicus Climate Change Service's hourly data on single levels (https://doi.org/10.24381/cds.adbb2d47), read
through Open-Meteo, and the buoy's record comes from NOAA's National Data Buoy Center (station 44025).

## Timing of TGW's sunlight

TGW's weather model, WRF, computed sunlight at intervals and kept each value until the next computation.
`tgw_radiation.csv` has one row for each period with the same settings and shift, for all nine TGW experiments:

| Column | Meaning |
| --- | --- |
| `experiment` | the experiment's folder |
| `first_hour`, `last_hour` | the hours covered, UTC |
| `time_step` | `adaptive` or `fixed` |
| `radiation_minutes` | the minutes between two computations of sunlight (WRF's `RADT`) |
| `sun_shift` | with a fixed time step, the minutes from each hour to the sun's position used for its sunlight (-5: the sun 5 minutes before the hour); blank with an adaptive time step, where it differs from hour to hour |
| `weeks` | the number of weekly files |

`workflow/weather/tgw_radiation.jl` writes the table from TGW's weekly files (Jones et al., 2022,
https://doi.org/10.57931/1885756). It finds `sun_shift` by matching the line between night and day in TGW's sunlight to
the sun's position, at 12:00 UTC on the first and last day of each week with a fixed time step. In all 938 such weeks,
the two days give the same shift. `workflow/weather/tgw.jl` uses the table to correct the sunlight of these weeks;
`docs/study_design.md` ("Wind and PV series") explains why.
