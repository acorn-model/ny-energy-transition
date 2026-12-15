# data/calibration

This folder holds the calibration of the wind and solar capacity factors that `workflow/weather/cf_runs.jl` and
`cf_neighbors.jl` compute from TGW's hourly weather: the site table, the calibration terms and the tables of their
checks. `workflow/README.md` gives the commands that write these files, and each script's header describes its inputs
and outputs.

| File | Contents | Written by |
| --- | --- | --- |
| `eia860_sites_2019.csv` | the 1,460 EIA-860 wind and solar generators of NYISO, ISO-NE and PJM operable in 2019 or retired from 2015 on (retirements from 2012 on add none) | `workflow/calibration/eia860_sites.jl` |
| `terms_tgw.csv` | the calibration terms by region and kind | `workflow/calibration/calibrate.jl` |
| `checks/` | the tables of the calibration's checks | `workflow/calibration/calibrate.jl` |

The observed generation comes from EIA-923 (monthly, by plant, 2012-2019), NYISO's real-time fuel mix (hourly means,
2016-2019) and EIA-930 (hourly, by balancing authority, from July 2018). The top-level `README.md` lists the sources;
the downloads are not archived (see "Reproducing" below). The weather is TGW's historical experiment (Jones et al.,
2022, https://doi.org/10.57931/1885756) at the extracted cell nearest each generator, 2012-2019.

## Method

For each region (NYIS, ISONE, PJM) and kind, `calibrate.jl` fits the bias epsilon, the observed over the uncalibrated
generation, to EIA-923's annual generation in the plant-years of 2012-2018 in which all of a plant's generators were
online for the whole year:

- Onshore wind follows Staffell and Pfenninger (2016, https://doi.org/10.1016/j.energy.2016.08.068), with RenewableCF's
  `fit_wind` and `calibrate_wind`. Each generator gets the IEC class composite power curve of its design wind speed
  (EIA-860's average annual wind speed at the site). The 100 m wind comes from acorn-julia's shear profile
  (`workflow/weather/tgw.jl`), and RenewableCF's 1/7 power law carries it to the generator's hub height. `fit_wind`
  with `method = :energy` gives epsilon. `calibrate_wind` then gives each wind site the speed scale 0.6 epsilon + 0.2
  (Staffell and Pfenninger's eq. 6) and its own speed offset: the one for which the site's generation over 2012-2019
  is epsilon times its uncalibrated generation.
- Utility PV: RenewableCF's `fit_pv` finds the irradiance scale for which the simulated generation over the fitted
  plant-years equals the observed. Each generator keeps its tracking, tilt, azimuth and DC-to-AC ratio from EIA-860,
  with the replacements that `calibrate.jl`'s header lists (all single-axis trackers, for one, get a north-south
  axis).

2019's observed generation is held out of the fits and compared with EIA-923; its weather is part of the record over
which the offsets are found. The hourly checks compare the simulated generation of each region's wind fleet with
NYISO's statewide wind for NYIS (2016-2019) and with EIA-930's for ISONE and PJM (July 2018 to December 2019). They
keep the NYISO hours with at least twelve five-minute values and drop the EIA-930 hours that EIA imputed.

`cf_runs.jl` and `cf_neighbors.jl` apply the terms with `--terms data/calibration/terms_tgw.csv`. Each wind series gets
its region's speed scale and its own offset, found once over the 2012-2019 historical weather at its cell and held
fixed for every climate and weather year. Each PV series gets its region's irradiance scale.

## Terms

`terms_tgw.csv`, fitted on 2012-2018:

| Region | Kind | epsilon | eq6_speed_scale | ghi_scale | Plants | Plant-years |
| --- | --- | --- | --- | --- | --- | --- |
| NYIS | onshore_wind | 0.629 | 0.577 | | 24 | 148 |
| ISONE | onshore_wind | 0.704 | 0.622 | | 54 | 257 |
| PJM | onshore_wind | 0.754 | 0.652 | | 88 | 505 |
| NYIS | utility_pv | 0.769 | | 0.779 | 56 | 150 |
| ISONE | utility_pv | 0.745 | | 0.765 | 313 | 966 |
| PJM | utility_pv | 0.774 | | 0.793 | 398 | 1,562 |

The other rows copy these (see "Assumptions"). `eq6_speed_scale` is for information: `tgw.jl` ignores it and applies
eq. 6's speed scale only together with each site's own offset.

RenewableCF's wind model has no losses (availability, wakes, curtailment), so epsilon includes them. Its PV model has
PVWatts' 14% system losses, so the PV epsilon of 0.75-0.77 is the bias left after those losses. `fit_pv` assumes that
this bias lies in TGW's surface shortwave; no check here compares TGW's shortwave with measured irradiance.

## Checks

### Verification targets

The calibration plan of 13 December 2026 set these targets:

| Target | Result | Met |
| --- | --- | --- |
| Fitted epsilon within 0.5-1.5 | wind 0.629-0.754, PV 0.745-0.774 | yes |
| 2019 (held out) within about 5% of EIA-923 in each region | wind: NYIS -0.6%, ISONE -2.5%, PJM -3.5%; PV: NYIS +2.8%, ISONE +1.2%, PJM +0.9% | yes |
| Hourly correlation with NYISO's wind no lower than before calibration | 0.884 uncalibrated, 0.890 calibrated (2016-2019, 34,514 hours) | yes; 2019 alone fell, from 0.892 to 0.886 |

Without calibration, the simulated 2019 generation was 27-56% above EIA-923's for wind and 30-35% above for PV.

The yearly epsilon (`annual.csv`) varies around the fitted value: 0.60-0.66 for NYIS wind, 0.57-0.75 for ISONE wind,
0.71-0.79 for PJM wind and 0.70-0.83 for PV. ISONE's wind epsilon rose from 0.57 in 2012 to 0.75 in 2015, and PJM's
from 0.71 in 2012 to 0.79 in 2016.

### Hourly wind

| Region | Observed | Hours | Correlation, uncalibrated | Correlation, calibrated | RMSE, uncalibrated (MW) | RMSE, calibrated (MW) |
| --- | --- | --- | --- | --- | --- | --- |
| NYIS | NYISO, 2016-2019 | 34,514 | 0.884 | 0.890 | 349 | 180 |
| ISONE | EIA-930, 2018-07 to 2019-12 | 13,171 | 0.853 | 0.836 | 225 | 153 |
| PJM | EIA-930, 2018-07 to 2019-12 | 11,464 | 0.812 | 0.815 | 1,389 | 1,040 |

By year, NYIS's correlation rose with calibration in 2016-2018 and fell in 2019. ISONE's fell in both of its years.

Calibration brings the mean capacity factor close to the observed in all three regions, and the seasonal cycle and
the quantiles closer (`wind_shape.png`, `wind_quantiles.png`). In ISONE they remain well apart: the calibrated January
capacity factor is 0.41 against 0.33 observed, and the 99th percentile 0.84 against 0.71. Calibration does not fix
the diurnal cycle. In all three regions the observed wind is lowest in the hour ending 10:00 or 11:00 EST and highest
in the hour ending 22:00 or 23:00. The calibrated wind is highest at 01:00 (NYIS, ISONE) or 09:00 (PJM) and lowest at
13:00 (NYIS) or 20:00 (ISONE, PJM).

### Timing

An hourly mean over the hour ending at t is centered on t - 0.5 h, so a simulation whose timing is right correlates
best with it at a shift k of about -0.5 h, where k compares the observed hour ending at t with TGW at t + k (`lag.csv`,
`solar_lag.csv`, `lag.png`). The peaks below are those of a parabola through the three highest correlations.

- Solar checks the time stamps. ISONE's EIA-930 solar peaks at k = -0.6 h (0.901 at k = -1), so TGW's UTC time stamps
  hold. PJM's peaks at k = +0.5 h (0.947 at k = 0), about an hour later, as if PJM's EIA-930 values were stamped at
  the start of their hour rather than the end.
- Wind peaks at k = +0.7 h for NYIS (0.887 at k = +1, against 0.884 at 0), +0.4 h for ISONE (0.853 at k = 0) and
  +2.4 h for PJM (0.841 at k = +2, against 0.812 at 0). Against the expected -0.5 h, and taking an hour off PJM's for
  its time stamps, TGW's wind runs about 1.2 h late in NYIS, 0.9 h in ISONE and 1.9 h in PJM, or its diurnal cycle is
  out of phase (above). The series are not shifted.

### Least squares against eq. 6

`least_squares.csv` compares two fits to the same hourly generation: one speed scale a and offset b for each region's
fleet by least squares, and eq. 6's a = 0.6 epsilon + 0.2 with an offset for each site. Eq. 6's a here comes from the
epsilon of the hourly series (0.636 NYIS, 0.719 ISONE, 0.767 PJM), not from the annual fit.

| Region | a, least squares | b, least squares (m/s) | a, eq. 6 | RMSE, least squares (MW) | RMSE, eq. 6 (MW) | Correlation, least squares | Correlation, eq. 6 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| NYIS | 0.627 | 1.07 | 0.581 | 178.7 | 179.3 | 0.892 | 0.891 |
| ISONE | 0.475 | 2.56 | 0.632 | 147.4 | 153.6 | 0.832 | 0.837 |
| PJM | 0.596 | 1.82 | 0.660 | 1,034 | 1,039 | 0.815 | 0.816 |

In NYIS and PJM the two fits give nearly the same RMSE. ISONE's least-squares scale is well below eq. 6's (0.475
against 0.632). That may mean eq. 6, which Staffell and Pfenninger derived from European countries' wind fleets, does
not hold for TGW's wind in New England; least squares there lowers the RMSE but not the correlation.

### The series of `cf_runs.jl` and `cf_neighbors.jl`

With the least-cost run's sites and the 2019 weather, the calibrated wind series were 0.63-0.65 times the
uncalibrated ones in New York (0.63 offshore), and the regional means 0.64 (IESO), 0.71 (ISONE) and 0.76 (PJM), close
to each region's epsilon. Utility PV fell below its region's epsilon, to 0.72 times the uncalibrated series in New
York and IESO, 0.71 in ISONE and 0.74 in PJM, while distributed PV stayed near it (0.75-0.78). These series use
RenewableCF's default PV systems (single-axis trackers for utility PV, fixed arrays at 20 degrees for distributed PV,
a DC-to-AC ratio of 1.1). Their generation probably responds to the irradiance scale differently from the fitted
plants' mix of systems.

### Files and figures

In `checks/`, capacity factors are generation over the EIA-860 capacity online, and MWh are annual totals:

- `plant_years.csv`: each fitted (2012-2018) or held-out (2019) plant-year's observed, uncalibrated and calibrated MWh.
- `annual.csv`: the same summed by region, kind and year, with each year's epsilon and calibrated over observed.
- `hourly.csv`: by region and year (year 0 for all years), hours, mean capacity factors, epsilon, correlation and
  root-mean-square error (MW), uncalibrated and calibrated.
- `diurnal.csv`, `seasonal.csv`: mean capacity factor by hour of the day (Eastern Standard Time, hour ending) and by
  month (UTC).
- `quantiles.csv`: quantiles of the hourly capacity factor.
- `lag.csv`, `solar_lag.csv`: correlation of the observed wind or solar at t with the simulated at t + k, for k from
  -6 to 6 hours.
- `least_squares.csv`: the least-squares fit against eq. 6, as above.

`figures/calibration/plot_checks.jl` draws these into `figures/calibration/`: `epsilon_by_year.png` (each year's
epsilon), `holdout.png` (2019, simulated over observed), `wind_shape.png` (by hour and by month),
`wind_quantiles.png` and `lag.png`.

## Assumptions

- IESO takes NYIS's terms for every kind: EIA-860 and EIA-923 cover no Ontario plants.
- Offshore wind takes its region's onshore wind terms, and distributed PV its region's utility PV terms. Block Island
  (30 MW, prime mover WS) is the only offshore plant observed, and RenewableCF does not implement Staffell and
  Pfenninger's separate correction for offshore wind. Block Island is left out of the fits and kept in the hourly
  fleet.
- The fits use IEC class composite power curves at EIA-860's hub heights, while `cf_runs.jl` and `cf_neighbors.jl`
  use RenewableCF's default turbines (NREL's 2020 ATB 5.5 MW reference turbine onshore, 15 MW offshore). We assume
  that the bias fitted with the IEC curves holds for the default turbines; as in Staffell and Pfenninger, each site's
  offset is found so that its generation is epsilon times its uncalibrated generation.
- Each wind generator's IEC class comes from its design wind speed (class III up to 7.5 m/s, II up to 8.5 m/s, I
  above), as the calibration plan specified. EIA-860 also reports a wind quality class, which is not used. Holiday
  Hill Community Wind (ISO-NE, 5 MW) has neither a hub height nor a design wind speed and is left out.
- A plant-year is used only if EIA-923 has all twelve months and every one of the plant's generators was online for
  the whole year by EIA-860's operating and retirement months. EIA-923's months are local; the simulated years are UTC
  years.
- The terms are those fitted on 2012-2018. They were not refitted on 2012-2019 after the hold-out check.

## Reproducing

`calibrate.jl` with its defaults wrote `terms_tgw.csv` and `checks/` in about 19 minutes, with a peak memory of 5.9
GB. Its three observed inputs, written by the downloaders in December 2026, had these SHA-256 sums:

| Input | SHA-256 |
| --- | --- |
| `eia923.jl`'s 2012-2019 table | `6002a915e43dac530619f226dce5fa2aaab022be1d89ef5cc2f2653759915376` |
| `nyiso_fuel_mix.jl`'s 2016-2019 table | `cb0dab0fc5662e57eaa8f4ca1a69a939f0ad245df2f07a7b11ddaa0705ad4152` |
| `eia930.jl`'s July 2018 to December 2019 table | `19be699a5d617b84aab57ff02021ceb75b2a5c5ce6dc00df6eceaa53c4d4f2ec` |

EIA revises its files, so a later download can differ.
