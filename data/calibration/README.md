# data/calibration

The calibration of the wind and solar capacity factors that `workflow/weather/cf_runs.jl` and `cf_neighbors.jl`
compute from TGW's hourly weather. `workflow/README.md` gives the commands that write these files, and each script's
header describes its inputs and outputs.

| File | Contents | Written by |
| --- | --- | --- |
| `eia860_sites_2019.csv` | the 1,460 EIA-860 wind and solar generators of NYISO, ISO-NE and PJM operable in 2019 or retired from 2015 on | `workflow/calibration/eia860_sites.jl` |
| `terms_tgw.csv` | the calibration terms by region and kind | `workflow/calibration/calibrate.jl` |
| `checks/` | the tables of the calibration's checks | `workflow/calibration/calibrate.jl` |

The observed generation comes from EIA-923 (monthly, by plant, 2012-2019), NYISO's real-time fuel mix (hourly means,
2016-2019) and EIA-930 (hourly, by balancing authority, from July 2018). The top-level `README.md` lists the sources;
the downloads are not archived. The weather is TGW's historical experiment (Jones et al., 2022,
https://doi.org/10.57931/1885756) at the extracted cell nearest each generator, 2012-2019.

## Method

`calibrate.jl` follows Staffell and Pfenninger (2016), with RenewableCF's `fit_wind`, `calibrate_wind` and `fit_pv`.
For each region (NYIS, ISONE, PJM) it fits one bias, epsilon, the observed over the uncalibrated generation, to the
EIA-923 annual generation of the plants whose generators were all online for the whole year, over 2012-2018:

- Onshore wind: each generator gets the IEC class composite power curve of its design wind speed in EIA-860, at its
  own hub height, with the 100 m wind of acorn-julia's shear profile (`workflow/weather/tgw.jl`). `fit_wind` with
  `method = :energy` gives epsilon. `calibrate_wind` then gives each wind site the speed scale 0.6 epsilon + 0.2 (their
  eq. 6) and its own speed offset, the one for which the site's generation over 2012-2019 is epsilon times its
  uncalibrated generation.
- Utility PV: each generator keeps its tracking, tilt, azimuth and DC-to-AC ratio from EIA-860, with the replacements
  that `calibrate.jl`'s header lists. `fit_pv` gives the irradiance scale for which the simulated generation over the
  fitted plant-years equals the observed.

2019 is held out of the fits and compared with EIA-923. The hourly checks compare each region's simulated wind fleet
with NYISO's statewide wind (2016-2019) and EIA-930's wind of ISO-NE and PJM (July 2018 to December 2019), leaving
out the NYISO hours with fewer than twelve five-minute values and the EIA-930 hours that EIA imputed. Both observed
series are hour-ending means in UTC; TGW's values are instantaneous at its UTC time stamps.

`cf_runs.jl` and `cf_neighbors.jl` apply the terms with `--terms data/calibration/terms_tgw.csv`: each wind series gets
its region's speed scale and its own offset, solved once over the 2012-2019 historical weather at its cell and held
fixed for every climate and weather year, and each PV series its region's irradiance scale. In 2019, with the
least-cost run, the calibrated wind series were 0.63-0.65 times the uncalibrated ones in New York and the regional
means 0.64 (IESO), 0.71 (ISONE) and 0.76 (PJM), close to each region's epsilon. The PV series fell by more than the
fitted plants' epsilon: utility PV to 0.71-0.75 times the uncalibrated series and distributed PV to 0.75-0.78. The
production series use RenewableCF's default PV systems (single-axis trackers for utility PV, fixed arrays at 20
degrees for distributed PV, a DC-to-AC ratio of 1.1), whose generation responds differently to the irradiance scale
than the fitted plants' mix of systems.

## Terms

`terms_tgw.csv`, fitted on 2012-2018:

| Region | Kind | epsilon | speed_scale | ghi_scale | Plants | Source |
| --- | --- | --- | --- | --- | --- | --- |
| NYIS | onshore_wind | 0.629 | 0.577 | | 24 | fit (148 plant-years) |
| ISONE | onshore_wind | 0.704 | 0.622 | | 54 | fit (257 plant-years) |
| PJM | onshore_wind | 0.754 | 0.652 | | 88 | fit (505 plant-years) |
| NYIS | utility_pv | 0.769 | | 0.779 | 56 | fit (150 plant-years) |
| ISONE | utility_pv | 0.745 | | 0.765 | 313 | fit (966 plant-years) |
| PJM | utility_pv | 0.778 | | 0.794 | 398 | fit (1,562 plant-years) |

The other rows copy these: offshore wind takes its region's onshore wind terms, distributed PV its region's utility
PV terms, and IESO takes NYIS's terms for every kind.

RenewableCF's wind model has no losses (availability, wakes, curtailment), so epsilon includes them; its PV model has
PVWatts' 14% system losses, so the PV epsilon of about 0.75-0.78 is mostly TGW's surface shortwave being higher than
the plants' irradiance.

## Checks

### Verification targets

| Target | Result | Met |
| --- | --- | --- |
| Fitted epsilon within 0.5-1.5 | wind 0.629-0.754, PV 0.745-0.778 | yes |
| 2019 (held out) within about 5% of EIA-923 in each region | wind: NYIS -0.6%, ISONE -2.5%, PJM -3.5%; PV: NYIS +2.8%, ISONE +1.2%, PJM +0.8% | yes |
| Hourly correlation with NYISO's wind no lower than before calibration | 0.884 uncalibrated, 0.891 calibrated (2016-2019, 32,445 hours) | yes |

Without calibration, the simulated 2019 generation was 27-56% above EIA-923's for wind and 30-35% above for PV.

The yearly epsilon (`annual.csv`) varies around the fitted value: 0.60-0.66 for NYIS wind, 0.57-0.75 for ISONE wind and
0.71-0.79 for PJM wind, and 0.70-0.83 for PV. ISONE's and PJM's wind epsilon rose over 2012-2016.

### Hourly wind

| Region | Observed | Hours | Correlation, uncalibrated | Correlation, calibrated | RMSE uncalibrated (MW) | RMSE calibrated (MW) |
| --- | --- | --- | --- | --- | --- | --- |
| NYIS | NYISO, 2016-2019 | 32,445 | 0.884 | 0.891 | 349 | 179 |
| ISONE | EIA-930, 2018-07 to 2019-12 | 13,171 | 0.853 | 0.836 | 225 | 153 |
| PJM | EIA-930, 2018-07 to 2019-12 | 11,464 | 0.812 | 0.815 | 1,389 | 1,040 |

By year, NYIS's correlation rose with calibration in 2016-2018 and fell in 2019 (0.891 to 0.886). ISONE's fell in both
of its years. Calibration brings the mean capacity factor, the seasonal cycle and the quantiles close to the observed
ones (`wind_shape.png`, `wind_quantiles.png`), but not the diurnal cycle. In all three regions the observed wind is
lowest in the hour ending 10:00 or 11:00 EST and highest in the hour ending 22:00 or 23:00, while the calibrated
simulated wind is highest at 01:00 (NYIS, ISONE) or 09:00 (PJM) and lowest at 13:00 (NYIS) or 20:00 (ISONE, PJM).

Lag: the correlation of the observed wind at hour-ending time t with the uncalibrated simulated wind at t + k peaks at
k = +1 h for NYIS (0.886, against 0.884 at k = 0), k = 0 for ISONE (0.853) and k = +2 h for PJM (0.841, against 0.812
at k = 0). For hour-ending means against instantaneous values, a peak at k = 0 or -1 is expected, so TGW's wind in PJM
(and slightly in New York) runs one to two hours late, or its diurnal cycle is out of phase. The series are not
shifted.

Least squares against eq. 6 (`least_squares.csv`): a single speed scale a and offset b for each region's fleet, fitted
to the hourly generation by least squares, against eq. 6's a = 0.6 epsilon + 0.2 with per-site offsets, fitted to the
same hours. In NYIS they agree (a = 0.627 against 0.581; RMSE 178.0 against 178.7 MW). In ISONE least squares gives a
= 0.475 with b = 2.56 m/s against eq. 6's 0.632 (RMSE 147.4 against 153.6 MW), and in PJM a = 0.596 with b = 1.82 m/s
against 0.660 (RMSE 1,034 against 1,039 MW). ISONE's disagreement may mean that eq. 6, which Staffell and Pfenninger
derived for European wind farms, does not hold for TGW's wind there; the hourly correlation is about the same either way
(0.832 least squares, 0.837 eq. 6).

### Files

In `checks/`, capacity factors are generation over the EIA-860 capacity online; MWh are annual totals.

- `plant_years.csv`: each fitted (2012-2018) or held-out (2019) plant-year's observed, uncalibrated and calibrated MWh.
- `annual.csv`: the same summed by region, kind and year, with each year's epsilon and calibrated over observed.
- `hourly.csv`: by region and year (year 0 for all years): hours, mean capacity factors, epsilon, correlation and
  root-mean-square error (MW), uncalibrated and calibrated.
- `diurnal.csv`, `seasonal.csv`: mean capacity factor by hour of the day (Eastern Standard Time, hour ending) and by
  month (UTC).
- `quantiles.csv`: quantiles of the hourly capacity factor.
- `lag.csv`: correlation of the observed wind at t with the simulated wind at t + k, k from -6 to 6 hours.
- `least_squares.csv`: the least-squares fit against eq. 6, as above.

### Figures

`figures/calibration/plot_checks.jl` draws these from the tables, into `figures/calibration/`:

- `epsilon_by_year.png`: each year's epsilon by region from EIA-923 and, for wind, from the hourly series, with the
  fitted epsilon and the held-out year marked. Panels "Onshore wind" and "Utility PV"; axes "Year" and "Observed /
  uncalibrated generation".
- `holdout.png`: 2019's simulated over observed generation, uncalibrated and calibrated, with a band for 5%. Axis
  "Simulated / observed generation, 2019".
- `wind_shape.png`: mean wind capacity factor by hour and by month. Panels "NYIS (NYISO)", "ISONE (EIA-930)" and "PJM
  (EIA-930)"; axes "Hour (EST)", "Month" and "Mean capacity factor".
- `wind_quantiles.png`: quantiles of the hourly capacity factor, simulated against observed. Same panels; axes
  "Observed capacity factor" and "Simulated capacity factor".
- `wind_lag.png`: the lagged correlation by region. Axes "Shift k (hours): observed hour ending at t against TGW at t +
  k" and "Hourly correlation".

## Assumptions

- IESO takes NYIS's terms: the downloaders cover no Ontario plants.
- Offshore wind takes its region's onshore epsilon. Block Island (30 MW, prime mover WS) is the only offshore plant
  observed, and RenewableCF does not implement Staffell and Pfenninger's offshore factor. Block Island is left out of
  the fits and kept in the hourly fleet.
- The fits use IEC class composite power curves at EIA-860's hub heights, while `cf_runs.jl` and `cf_neighbors.jl`
  use RenewableCF's default turbines (NREL's 2020 ATB 5.5 MW reference turbine onshore, 15 MW offshore). As in
  Staffell and Pfenninger, each production site's offset is solved so that its generation is epsilon times its
  uncalibrated generation.
- Each wind generator's IEC class comes from its design wind speed (class III up to 7.5 m/s, II up to 8.5 m/s, I
  above). EIA-860's wind quality class is not used. Holiday Hill Community Wind (ISO-NE, 5 MW) has neither a hub height
  nor a design wind speed and is left out.
- A plant-year is used only if EIA-923 has all twelve months and every one of the plant's generators was online for
  the whole year by EIA-860's operating and retirement months. EIA-923's months are local; the simulated years are UTC
  years.
- The terms are those fitted on 2012-2018. They were not refitted on 2012-2019 after the hold-out check.
