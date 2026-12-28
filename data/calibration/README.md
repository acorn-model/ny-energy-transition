# data/calibration

This folder holds the inputs and results of the calibration of the wind and solar capacity factors that
`workflow/weather/cf_runs.jl` and `cf_neighbors.jl` compute from TGW's hourly weather: the site table, the ground
stations, the calibration terms, the clear-sky index mapping of TGW's GHI and the tables of their checks.
`workflow/README.md` gives the commands that write these files, and each script's header describes its inputs and
outputs.

| File | Contents | Written by |
| --- | --- | --- |
| `eia860_sites_2019.csv` | the 1,460 EIA-860 wind and solar generators of NYISO, ISO-NE and PJM operable in 2019 or retired from 2015 on (retirements from 2012 on add none) | `workflow/calibration/eia860_sites.jl` |
| `uscrn_stations.csv` | the twelve USCRN ground stations (eleven sites) of the clear-sky index mapping, with their region | chosen by hand |
| `terms_tgw.csv` | the calibration terms by region and kind | `workflow/calibration/calibrate.jl` |
| `kc_mapping_tgw.csv` | the clear-sky index mapping of TGW's GHI: for each month and quantile level (1-99%), the stations' and TGW's clear-sky index, with the month's cap and low-sun factor | `workflow/calibration/calibrate.jl` |
| `checks/` | the tables of the calibration's checks | `workflow/calibration/calibrate.jl` |

The observed generation comes from EIA-923 (monthly, by plant, 2012-2019), NYISO's real-time fuel mix (hourly means,
2016-2019) and EIA-930 (hourly, by balancing authority, from July 2018), and the measured GHI from USCRN's hourly
files (2012-2018). The top-level `README.md` lists the sources; the downloads are not archived (see "Reproducing"
below). The weather is TGW's historical experiment (Jones et al., 2022, https://doi.org/10.57931/1885756) at the
extracted cell nearest each generator, 2012-2019.

## Method

For each region (NYIS, ISONE, PJM) and kind, `calibrate.jl` fits its terms to EIA-923's annual generation in the
plant-years of 2012-2018 in which all of a plant's generators were online for the whole year and EIA-923's twelve months
are not all zero. The bias is the observed over the uncalibrated generation in those plant-years.

- Onshore wind gets one factor on the wind speed at hub height for each region (`speed_scale`): the one for which the
  generation simulated over the plant-years equals EIA-923's. Each generator gets the IEC class composite power curve of
  its design wind speed (EIA-860's average annual wind speed at the site) and the wind at its own hub height, from TGW's
  10 m and lowest-level winds (`docs/study_design.md`, "Wind and PV series"). No constant is added to the speed.
  Staffell and Pfenninger (2016, https://doi.org/10.1016/j.energy.2016.08.068) pair the factor with a constant, which
  keeps turbines running in calm hours, when the simulated output is already too high.
- Offshore wind gets a factor of its own, fitted in the same way to Block Island's wind farm (30 MW, in ISONE), the only
  offshore plant in EIA-923 in these years. Every region's offshore wind takes this factor (see "Offshore wind" below).
- Utility PV is calibrated in two steps, on hour means of TGW's weather (the mean of each hour's two instantaneous
  values) with the sun's position taken at the middle of the hour. First, a clear-sky index mapping corrects TGW's GHI.
  The clear-sky index kc is GHI over Haurwitz's clear-sky GHI, in hours with the sun at least 8.6° up (cos z ≥ 0.15) at
  their middle. For each month, `calibrate.jl` stores the 1-99% quantiles of kc over a centered three-month window of
  2012-2018, pooled once over the twelve stations of `uscrn_stations.csv` and once over TGW's cells of the EIA-860 PV
  generators in all three regions. `cf_runs.jl` corrects each cell's GHI one year at a time by quantile delta mapping in
  its ratio form (Cannon et al. 2015, https://doi.org/10.1175/JCLI-D-14-00754.1): an hour's kc x, at quantile level τ
  within its cell's year, becomes Q_stations(τ) x / Q_TGW(τ), capped at the largest station kc in the month's window.
  Hours with the sun lower are scaled by the month's low-sun factor: the ratio of corrected to uncorrected GHI over
  TGW's hours with cos z from 0.15 to 0.30. Second, RenewableCF's `fit_pv_losses` fits each region's DC losses, one
  value in place of PVWatts' 0.1408, so that the generation simulated from the corrected weather matches EIA-923's over
  the fitted plant-years. The remaining bias goes into the losses rather than into an irradiance scale, which would
  again lower the irradiance of the clear hours that the mapping corrects. Each generator keeps its tracking, tilt,
  azimuth and DC-to-AC ratio from EIA-860, with the replacements that `calibrate.jl`'s header lists (for example, every
  single-axis tracker gets a north-south axis).

2019 is held out: the fits use none of its observed generation, and its simulated generation is compared with EIA-923's.
The hourly checks compare the simulated generation of each region's wind fleet with NYISO's statewide wind for NYIS
(2016-2019) and with EIA-930's for ISONE and PJM (July 2018 to December 2019). They keep the NYISO hours with at least
twelve values and drop the EIA-930 hours that EIA imputed. In 2,069 of the 35,059 NYISO hours there are 13-23 values:
the extra ones fall between the five-minute marks (for example at 04:53 and 04:54) and are not repeated time stamps. In
87 of these hours only eleven values fall on the marks. Leaving the extra values out would change those hours' means by
a median of 2 MW (at most 54 MW), against NYISO's mean wind of 474 MW over 2016-2019, so they are kept.

`cf_runs.jl` and `cf_neighbors.jl` apply the terms with `--terms data/calibration/terms_tgw.csv` and `--kc-mapping
data/calibration/kc_mapping_tgw.csv`. Each wind series gets its region's speed scale, in every climate and weather year.
Each PV series, utility or distributed, takes the mapped GHI of its cell and its region's losses. Every PV series,
calibrated or not, is computed from hour means. Both scripts skip a year whose files exist; `--force` writes it again
after a change in the terms or the wind model.

## Terms

`terms_tgw.csv`, fitted on 2012-2018 (offshore wind on 2017-2018):

| Region | Kind | bias | speed_scale | losses | Plants | Plant-years |
| --- | --- | --- | --- | --- | --- | --- |
| NYIS | onshore_wind | 0.553 | 0.703 | | 24 | 148 |
| ISONE | onshore_wind | 0.714 | 0.820 | | 54 | 257 |
| PJM | onshore_wind | 0.706 | 0.806 | | 88 | 502 |
| ISONE | offshore_wind | 0.805 | 0.837 | | 1 | 2 |
| NYIS | utility_pv | | | 0.185 | 56 | 150 |
| ISONE | utility_pv | | | 0.199 | 313 | 956 |
| PJM | utility_pv | | | 0.166 | 398 | 1,555 |

The file's other rows (offshore wind outside ISONE, distributed PV and IESO) copy these (see "Assumptions"). `bias` is
for information: `tgw.jl` reads only `speed_scale` and `losses`.

RenewableCF's default wind sites have no losses (`losses = 0`: no availability, wake or curtailment losses), so the
speed scale includes their effect. For PV, the fitted losses of 0.17-0.20 replace PVWatts' 0.1408. With the mapping and
PVWatts' losses, the simulated generation over 2012-2018 is 3% (PJM), 5% (NYIS) and 7% (ISONE) above EIA-923's, against
29-33% above without the mapping; the extra 3-6 points of loss take up that remainder, whatever its cause (availability,
snow, soiling, or GHI at the plants that differs from the stations').

## Checks

### Verification targets

These targets were set before the first fits. The 2019 hold-out is not fully independent, because the choice of both
methods drew on 2019's data: EIA-930's solar and an earlier hold-out for PV, and NYISO's and EIA-930's hourly wind for
wind.

| Target | Result | Met |
| --- | --- | --- |
| Fitted bias within 0.5-1.5 | onshore wind 0.553-0.714 (PV has fitted losses instead) | yes |
| 2019 (held out) within about 5% of EIA-923 in each region | onshore wind: NYIS +1.6%, ISONE -0.8%, PJM -4.0%; PV: NYIS +3.1%, ISONE +2.3%, PJM +1.3% | yes |
| Hourly correlation with NYISO's wind no lower than before calibration | 0.888 uncalibrated, 0.913 calibrated (2016-2019, 34,514 hours) | yes |

Without calibration, the simulated 2019 generation was 35-78% above EIA-923's for onshore wind and 30-35% above for PV.
The targets were not set for offshore wind, whose 2019 generation comes out 10% low (see "Offshore wind").

The yearly bias of onshore wind (`annual.csv`) varies around the fitted value: 0.53-0.57 for NYIS, 0.62-0.77 for ISONE
and 0.66-0.74 for PJM. ISONE's rose from 0.62 in 2012 to 0.77 in 2015, and PJM's from 0.66 in 2012 to 0.73 in 2016.
PJM's yearly bias since 2016 (0.726-0.738) is above the fitted 0.706, so its 2019 wind comes out 4.0% low. For PV,
observed over uncalibrated generation is 0.73-0.84 by year. Calibrated PV is 0.91-1.03 times EIA-923's by year in NYIS
(0.91-0.96 in 2012-2015, 1.02-1.03 in 2016-2019; 2012's 0.91 rests on one plant), 0.96-1.03 in ISONE and 0.97-1.04 in
PJM.

### Hourly wind

| Region | Observed | Hours | Correlation, uncalibrated | Correlation, calibrated | RMSE, uncalibrated (MW) | RMSE, calibrated (MW) |
| --- | --- | --- | --- | --- | --- | --- |
| NYIS | NYISO, 2016-2019 | 34,514 | 0.888 | 0.913 | 435 | 163 |
| ISONE | EIA-930, 2018-07 to 2019-12 | 13,171 | 0.866 | 0.853 | 221 | 152 |
| PJM | EIA-930, 2018-07 to 2019-12 | 11,464 | 0.854 | 0.856 | 1,409 | 934 |

NYIS's correlation rises with calibration in each of the four years, and PJM's in both of its years. ISONE's falls in
both of its years.

Calibration brings the mean capacity factor close to the observed in all three regions, and every month and quantile
closer (`wind_shape.png`, `wind_quantiles.png`). Three differences remain:

- In ISONE, the calibrated January capacity factor is 0.40 against 0.33 observed, and the 99th percentile 0.86 against
  0.71.
- In calm hours the simulated output is still too high: the 10th percentile is 0.046 against 0.027 observed in NYIS,
  0.064 against 0.053 in ISONE and 0.085 against 0.066 in PJM.
- One factor for every hour cannot correct the daily cycle. The observed output is lowest in the hour ending 10:00 or
  11:00 EST and highest in the hour ending 22:00 or 23:00. The calibrated output is lowest at 08:00 and highest at 15:00
  or 16:00. In the hour ending 15:00 it is 0.28 against 0.26 observed in NYIS, 0.31 against 0.26 in ISONE and 0.33
  against 0.29 in PJM.

### Offshore wind

The offshore factor rests on one 30 MW plant. Block Island came online in December 2016, so the fit has two years, 2017
and 2018, and 2019 is held out:

| Year | EIA-923 (MWh) | Calibrated (MWh) | Calibrated over EIA-923 | Speed scale fitted to that year alone |
| --- | --- | --- | --- | --- |
| 2017 | 104,351 | 110,356 | 1.06 | 0.806 |
| 2018 | 117,362 | 111,356 | 0.95 | 0.870 |
| 2019 (held out) | 117,792 | 106,102 | 0.90 | 0.904 |

The factor that would match each year rises from one year to the next, and three years are too few to tell a trend from
chance. A fit to all three years would give 0.859.

By calendar month, the calibrated output over the three years is 0.89-1.06 times EIA-923's. It is 0.97 times in
December-February and 0.93 times in June-August. Single months range from 0.79 to 1.43 times, and the 36 monthly values
have a correlation of 0.83. EIA-923 has no hourly generation, so the daily cycle is not checked.

The factor includes the wake losses of Block Island's five turbines. A large wind farm loses a larger share to wakes, so
its calibrated output may be too high.

### Timing

`lag.csv` and `solar_lag.csv` give the correlation of the observed hour ending at t with TGW at t + k, for shifts k from
-6 to 6 h (`lag.png`). An hourly mean over the hour ending at t is centered on t - 0.5 h. TGW's wind values are
instantaneous at their time stamps, so for wind with the right timing the correlation peaks at k of about -0.5 h. The
solar fleet is computed from hour means (the value at t is the mean of TGW's values at t - 1 h and t), so for solar with
the right timing the correlation peaks at k = 0. The peaks below are the vertices of a parabola through the three
highest correlations of the uncalibrated series.

- Solar generation tests the time stamps, since its timing follows the sun. The correlation with ISONE's EIA-930 solar
  peaks at k = -0.1 h (0.911 at k = 0), so TGW's UTC time stamps are correct. With PJM's it peaks at k = +1.0 h (0.959
  at k = +1), an hour later, as if PJM's EIA-930 values were stamped at the start of their hour rather than the end.
- The correlation with the wind peaks at k = 0.0 h in NYIS (0.888), -0.6 h in ISONE (0.867 at k = -1, against 0.866 at
  0) and +1.2 h in PJM (0.861 at k = +1, against 0.854 at 0); the calibrated series peak at +0.1, -0.7 and +1.4 h.
  Against -0.5 h, or +0.5 h for PJM's time stamps, TGW's wind is about 0.5 h late in NYIS, 0.1 h early in ISONE and 0.7
  h late in PJM. The lagged correlation does not separate weather that arrives late from a daily cycle that is out of
  phase (see "Hourly wind"). `cf_runs.jl` and `cf_neighbors.jl` do not shift the wind.

### Least squares with a constant

`least_squares.csv` compares the calibration with a fit to the hourly generation itself: one speed scale a and one added
constant b for each region's fleet, by least squares.

| Region | a, least squares | b, least squares (m/s) | Speed scale, calibration | RMSE, least squares (MW) | RMSE, calibration (MW) | Correlation, least squares | Correlation, calibration |
| --- | --- | --- | --- | --- | --- | --- | --- |
| NYIS | 0.652 | 0.45 | 0.703 | 161.8 | 162.6 | 0.912 | 0.913 |
| ISONE | 0.543 | 2.16 | 0.820 | 140.5 | 152.3 | 0.848 | 0.853 |
| PJM | 0.707 | 0.88 | 0.806 | 923 | 934 | 0.856 | 0.856 |

The constant lowers the RMSE by 0.5% in NYIS, 1% in PJM and 8% in ISONE. The correlation is slightly lower with it in
all three regions.

### The series of `cf_runs.jl` and `cf_neighbors.jl`

With the sites of `cp_hh`'s least-cost run and the 2019 weather, `cf_runs.jl`'s calibrated wind series are 0.47-0.59
times the uncalibrated ones onshore and 0.79 times offshore, and its PV series 0.74-0.78 times. `cf_neighbors.jl`'s
regional means are 0.56 (IESO), 0.74 (ISONE) and 0.71-0.72 (PJM_East and PJM_Rest) times for onshore wind, 0.76-0.79
times for offshore wind and 0.73-0.79 times for PV. The PV ratio varies by hour: the highest hourly capacity factor of
each New York PV series is 0.84-0.96 calibrated and 0.93-1.00 uncalibrated, while one factor of 0.75 would give
0.70-0.75.

### Files and figures

In `checks/`, capacity factors are generation over the EIA-860 capacity online, and MWh are annual totals:

- `plant_years.csv`: each fitted (2012-2018) or held-out (2019) plant-year's observed, uncalibrated and calibrated MWh.
- `annual.csv`: the same summed by region, kind and year, with each year's bias and calibrated over observed.
- `hourly.csv`: by region and year (year 0 for all years), hours, mean capacity factors, bias, correlation and
  root-mean-square error (MW), uncalibrated and calibrated.
- `diurnal.csv`, `seasonal.csv`: mean capacity factor by hour of the day (Eastern Standard Time, hour ending) and by
  month (UTC).
- `quantiles.csv`: quantiles of the hourly capacity factor.
- `lag.csv`, `solar_lag.csv`: correlation of the observed wind or solar at t with the simulated at t + k, for k from -6
  to 6 hours.
- `least_squares.csv`: the calibration against the least-squares fit, as above.
- `monthly.csv`: each region's observed, uncalibrated and calibrated MWh by kind, year and month (EIA-923's months,
  the simulated ones in UTC).
- `kc.csv`: by season, the stations', TGW's and mapped TGW's hours with a kc, mean kc, share of clear hours (kc of at
  least 0.8) and 5-95% quantiles, over the fit years.
- `kc_stations.csv`: the USCRN stations, their nearest extracted cells and distances, and their hours with a kc.

`figures/calibration/plot_checks.jl` draws these into `figures/calibration/`: `bias_by_year.png` (each year's
bias), `holdout.png` (2019, simulated over observed), `monthly.png` (calibrated over observed by month),
`wind_shape.png` (by hour and by month), `wind_quantiles.png`, `kc_quantiles.png` (kc by season) and `lag.png`.

## Clear-sky index mapping for PV

In "TGW's irradiance at ground stations" below, TGW's GHI is 6-7% above the stations' in hours clear at both and
52-60% above in hours cloudy at a station, and TGW is clear in 60-68% of daytime hours against 35-47% at the stations.
One factor of 0.75-0.79 on the irradiance or on the output lowers the clear hours by 21-25%. The clear-sky index
mapping ("Method") corrects the distribution of TGW's clear-sky index kc instead; RenewableCF's README gives its
formulas.

### Stations

`uscrn_stations.csv` lists every USCRN station in NYISO's, ISO-NE's and PJM's territories with hourly data in 2012-2018:
twelve stations at eleven sites, two in NYIS (Ithaca and Millbrook), three in ISONE (Durham, Kingston and Old Town) and
seven in PJM (Avondale, Charlottesville, Cape Charles, Coshocton, Wooster, Elkins and Shabbona). Limestone, Maine, is
left out: northern Maine is outside ISO-NE. Coshocton closed in September 2016 and Wooster, 45 km away, replaced it, so
the two count as one site. The fit uses each station's hours of 2012-2018 with USCRN's quality flag 0 and cos z at least
0.15: 291,027 hours, of which 26,167-26,788 at each station but Coshocton (18,059) and Wooster (7,928)
(`checks/kc_stations.csv`). Each station's nearest extracted cell is 3.5-36 km away. TGW's sample is its kc at the 598
cells of the EIA-860 PV generators over the same years, 15.9 million hours.

### The mapping

Mean kc, and the share of hours with kc of at least 0.8 (clear), over 2012-2018 (`checks/kc.csv`). In
`kc_mapping_tgw.csv`, `observed` holds the stations' quantiles and `reference` TGW's.

| Season | Mean, stations | Mean, TGW | Mean, TGW mapped | Clear, stations | Clear, TGW | Clear, TGW mapped |
| --- | --- | --- | --- | --- | --- | --- |
| All | 0.644 | 0.801 | 0.647 | 43% | 66% | 45% |
| December-February | 0.608 | 0.836 | 0.626 | 39% | 65% | 42% |
| March-May | 0.637 | 0.792 | 0.638 | 43% | 64% | 44% |
| June-August | 0.667 | 0.790 | 0.663 | 45% | 67% | 44% |
| September-November | 0.649 | 0.796 | 0.654 | 46% | 67% | 47% |

The mapping is applied to each cell a year at a time, with each hour's quantile level taken within that cell's year,
so the mapped sample matches the stations' only approximately: its quantiles are within 0.03 of the stations' in every
season (`figures/calibration/kc_quantiles.png`).

Each month's cap, the largest station kc in its three-month window, is 1.34-1.49 from April to September, 1.62 in
October, 1.86 in March and 2.24-2.40 from November to February. The caps above 2 come from hours at Old Town between 24
December 2013 and 1 January 2014, and one at Elkins on 28 January 2015, whose GHI is 2.1-2.4 times the clear-sky GHI
although USCRN flags them as good; 44 of the 291,027 station hours have a kc above 1.5. Above the 99% level the mapping
multiplies TGW's kc by 0.97-1.01, so a cap limits only hours whose own kc is within 1% of it or above. At the EIA-860 PV
cells over 2012-2018, no hour reaches its month's cap: TGW's highest kc is 1.20-1.45 by month, and the mapped 1.18-1.41.
The low-sun factor, the mapped over the uncorrected GHI in TGW's hours with cos z from 0.15 to 0.30, is 0.73 (December)
to 0.84 (June).

### Monthly generation

By month, the calibrated generation over EIA-923's, summed over 2012-2018 (`checks/monthly.csv`,
`figures/calibration/monthly.png`), is compared below with that of one annual factor, the uncalibrated generation scaled
to EIA-923's total. Averaged over the twelve months it is 0.03 (NYIS), 0.07 (ISONE) and 0.04 (PJM) from 1, against 0.07,
0.10 and 0.04 with one factor:

| Month | NYIS, mapped | NYIS, one factor | ISONE, mapped | ISONE, one factor | PJM, mapped | PJM, one factor |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 1.03 | 1.17 | 1.30 | 1.47 | 1.00 | 1.10 |
| 2 | 0.99 | 1.11 | 0.98 | 1.12 | 0.98 | 1.10 |
| 3 | 1.03 | 1.04 | 1.13 | 1.13 | 1.03 | 1.05 |
| 4 | 0.98 | 0.95 | 1.03 | 1.00 | 1.04 | 1.01 |
| 5 | 1.00 | 0.98 | 0.98 | 0.95 | 1.00 | 0.98 |
| 6 | 1.00 | 0.94 | 1.01 | 0.95 | 1.05 | 1.00 |
| 7 | 1.01 | 0.95 | 0.98 | 0.92 | 1.03 | 0.98 |
| 8 | 1.00 | 0.94 | 0.97 | 0.91 | 1.01 | 0.95 |
| 9 | 1.05 | 1.01 | 1.02 | 0.98 | 0.98 | 0.96 |
| 10 | 1.02 | 1.03 | 0.92 | 0.92 | 1.00 | 0.99 |
| 11 | 0.88 | 0.95 | 0.89 | 0.96 | 0.90 | 0.94 |
| 12 | 0.98 | 1.15 | 0.88 | 1.02 | 0.86 | 1.00 |

Over December-February the mapped generation is 1.00 (NYIS), 1.03 (ISONE) and 0.95 (PJM) times EIA-923's, against 1.14,
1.18 and 1.07 with one factor; over June-August it is 1.00, 0.98 and 1.03, against 0.94, 0.93 and 0.98. November and
December come out low in all three regions (0.92, 0.88 and 0.88 over the two months), and these checks do not show why.
ISONE's January comes out 30% high and its March 13% high, consistent with snow on the panels, which RenewableCF does
not model. In the held-out 2019, the monthly ratios are 0.88-1.12 (NYIS), 0.82-1.21 (ISONE) and 0.89-1.10 (PJM). Onshore
wind, whose terms do not vary by month, has monthly ratios of 0.92-1.14 over 2012-2018, highest in PJM from July to
September.

### Leaving out one site

`workflow/calibration/checks/kc_loso.jl` fits the mapping eleven more times, each time without one site, and applies
it to TGW's kc at the left-out stations' nearest cells over the years each station has (2012-2018). TGW / station is
TGW's GHI over the station's, summed over the hours both have a kc; left out is the same with the mapping fitted
without the station's site. Quantile error is the mean absolute difference between the 1-99% quantiles of the series'
kc and the station's. In sample is the same with the mapping fitted on all eleven sites.

| Station | Region | Distance to cell (km) | TGW / station | Left out / station | TGW / station, December-February | Left out / station, December-February | Quantile error, TGW | Quantile error, left out | Quantile error, in sample |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Ithaca, NY | NYIS | 5.8 | 1.24 | 1.03 | 1.47 | 1.12 | 0.175 | 0.040 | 0.037 |
| Millbrook, NY | NYIS | 11.2 | 1.22 | 1.00 | 1.38 | 1.03 | 0.172 | 0.016 | 0.015 |
| Durham, NH | ISONE | 32.8 | 1.18 | 0.97 | 1.29 | 0.96 | 0.138 | 0.016 | 0.015 |
| Kingston, RI | ISONE | 3.5 | 1.18 | 0.97 | 1.28 | 0.96 | 0.140 | 0.016 | 0.014 |
| Old Town, ME | ISONE | 25.3 | 1.18 | 0.98 | 1.35 | 1.01 | 0.140 | 0.011 | 0.011 |
| Avondale, PA | PJM | 5.6 | 1.21 | 0.99 | 1.34 | 1.00 | 0.159 | 0.007 | 0.007 |
| Charlottesville, VA | PJM | 27.2 | 1.19 | 0.97 | 1.26 | 0.93 | 0.142 | 0.017 | 0.015 |
| Cape Charles, VA | PJM | 8.6 | 1.16 | 0.95 | 1.24 | 0.93 | 0.130 | 0.036 | 0.031 |
| Coshocton, OH | PJM | 36.1 | 1.20 | 0.99 | 1.37 | 1.04 | 0.160 | 0.017 | 0.016 |
| Wooster, OH | PJM | 12.0 | 1.22 | 1.00 | 1.37 | 1.05 | 0.169 | 0.029 | 0.029 |
| Elkins, WV | PJM | 20.8 | 1.25 | 1.04 | 1.42 | 1.10 | 0.173 | 0.040 | 0.035 |
| Shabbona, IL | PJM | 6.1 | 1.24 | 1.01 | 1.42 | 1.06 | 0.187 | 0.023 | 0.022 |

Left out, the mapping brings TGW's GHI from 1.16-1.25 times the station's to 0.95-1.04, and the quantile error from
0.13-0.19 to 0.007-0.040. At every station the left-out mapping does nearly as well as the in-sample one (a quantile
error at most 0.005 higher), so leaving out any one site changes the mapping little. One pooled mapping leaves the
differences between sites: with the left-out mapping, the share of clear hours is 43-46% at every station, against 35%
at Ithaca and Elkins and 50% at Cape Charles. In December-February the left-out mapping leaves TGW's GHI 0.93
(Charlottesville and Cape Charles) to 1.12 (Ithaca) times the station's, against 0.95-1.04 over the year.

## Epsilon against an irradiance scale for PV

Before the clear-sky index mapping, PV was calibrated by RenewableCF's `fit_pv` until 14 December 2026, and until 15
December by epsilon, one factor on the output: the observed over the uncalibrated generation. `fit_pv` fits one scale
for each region on TGW's GHI, applied before the PV model and chosen so that the simulated generation matches EIA-923's
summed over the fit years. Fitted to the same plant-years as epsilon, it is 0.770 for ISONE and 0.794 for PJM; NYIS has
no EIA-930 solar to compare with, so it was not fitted there. The first check below compares the hourly shapes of the
three calibrations with EIA-930's; the second compares TGW's GHI with ground measurements. The workflow runs neither
check. Their scripts are in `workflow/calibration/checks/`. `eia930_demand.jl` writes EIA-930's hourly demand of ISNE
and PJM. `pv_methods.jl` writes the two tables of "Hourly shape", the fleets' highest capacity factors, and the hourly
series from which the winter-to-summer ratios and the dates and daylight means of ISONE's winter peak hours are taken.
`ground_ghi.jl` writes the station table of "TGW's irradiance at ground stations" and the section's other station
numbers, except the precipitation and temperatures of January 2019, which come from the same USCRN files.
`figures/calibration/plot_pv_methods.jl` draws `figures/calibration/pv_shape.png` from `pv_methods.jl`'s diurnal table.
Each script's header gives its command, inputs and outputs.

Of the two earlier methods, the irradiance scale matches EIA-930's hourly solar slightly better on most measures. Both
share larger errors, which follow the pattern of TGW's irradiance error at ground stations: 19-26% above the
measurements, more in cloudy hours and in winter. The clear-sky index mapping has the closest upper tail of the three,
and a ratio of winter to summer output of 0.51 (ISONE) and 0.44 (PJM) against EIA-930's 0.40 and 0.41, with a
root-mean-square error 0.5-6% above the other two.

### Hourly shape

For ISONE and PJM, the simulated output of every modeled utility PV generator online (the fleet of `solar_lag.csv`) is
compared with EIA-930's hourly solar from July 2018 to December 2019 (13,171 and 11,463 hours; EIA-930 has no solar for
NYIS). For epsilon and the irradiance scale, each simulated hour is the mean of the output at the hour's two ends;
the mapping's fleet is computed from hour means of the weather. PJM's values are taken as the hour that
starts at their time stamp, following the one-hour offset of PJM's solar in "Timing". EIA-930's solar is only part of
each fleet: in 2019 it was 14% of EIA-923's utility PV in ISONE and 51% in PJM. Each series is therefore divided by its
own mean over these hours, and only shapes are compared. Divided by its mean, the epsilon series is the uncalibrated
series. The ISONE comparison rests on a small part of the fleet, whose plants may differ from the rest in location,
tracking or size.

Correlation and root-mean-square error with EIA-930, and quantiles, of the hourly output over its mean:

| Region | Series | Correlation | RMSE | 50% | 90% | 95% | 99% | 99.9% |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| ISONE | EIA-930 | | | 0.14 | 3.56 | 4.48 | 5.80 | 6.62 |
| ISONE | epsilon | 0.911 | 0.631 | 0.05 | 3.54 | 4.04 | 4.61 | 4.75 |
| ISONE | irradiance scale | 0.915 | 0.620 | 0.04 | 3.51 | 4.12 | 4.92 | 5.37 |
| ISONE | clear-sky index mapping | 0.915 | 0.634 | 0.01 | 3.72 | 4.56 | 5.53 | 5.96 |
| PJM | EIA-930 | | | 0.10 | 3.50 | 4.06 | 4.62 | 4.92 |
| PJM | epsilon | 0.959 | 0.402 | 0.06 | 3.22 | 3.61 | 3.99 | 4.14 |
| PJM | irradiance scale | 0.962 | 0.385 | 0.05 | 3.29 | 3.77 | 4.30 | 4.62 |
| PJM | clear-sky index mapping | 0.959 | 0.407 | 0.02 | 3.49 | 4.09 | 4.77 | 5.14 |

The irradiance scale correlates slightly better with EIA-930, has a 2-4% smaller root-mean-square error, and its
quantiles from 95% up are closer. In the brightest hours it lowers the output less: the fleet's highest hourly capacity
factor is 0.87 (ISONE) and 0.88 (PJM) with the irradiance scale, against 0.75 and 0.76 with epsilon, which multiplies
output that the inverters already limit. EIA-930 gives no capacity behind its solar, so these capacity factors cannot be
checked. Both methods share larger errors (`figures/calibration/pv_shape.png`): their upper tail is too low, and their
winter output is too high against their summer output. Mean output in December-February over mean output in June-August
is 0.40 for ISONE and 0.41 for PJM in EIA-930, against 0.63 and 0.53 with epsilon and 0.56 and 0.49 with the irradiance
scale. In winter the overestimate, relative to EIA-930, is largest in the morning and late afternoon. EIA-930 also
reports small values at night (1-6% of its mean), which raise its median (0.14 and 0.10) above the simulated ones
(0.01-0.06).

The clear-sky index mapping, with the fitted losses (the fleet as `cf_runs.jl` computes it), correlates with EIA-930 as
well as the irradiance scale in ISONE (0.915) and as epsilon in PJM (0.959). Its root-mean-square error is 0.5-1% above
epsilon's and 2-6% above the irradiance scale's. Its upper tail is the closest of the three: its quantiles from 95% up
are closer to EIA-930's in both regions, and in PJM its 99% and 99.9% quantiles are 3-5% above EIA-930's. Its fleet's
highest hourly capacity factor is 0.97 in both regions. Its ratio of winter to summer output is 0.51 (ISONE) and 0.44
(PJM), against EIA-930's 0.40 and 0.41.

Mean output over its mean for July 2018 to December 2019, in each season's hours of highest demand (the balancing
authority's EIA-930 demand, as `eia930_demand.jl` writes it, paired with its solar by the same time stamp):

| Region | Season | Demand hours | Hours | EIA-930 | Epsilon | Irradiance scale | Clear-sky index mapping |
| --- | --- | --- | --- | --- | --- | --- | --- |
| ISONE | June-August | top 1% | 37 | 1.81 | 1.79 | 1.82 | 1.81 |
| ISONE | June-August | top 10% | 370 | 2.04 | 1.96 | 2.03 | 2.02 |
| ISONE | December-February | top 1% | 29 | 0.21 | 0.99 | 0.91 | 0.83 |
| ISONE | December-February | top 10% | 290 | 0.17 | 0.53 | 0.49 | 0.47 |
| PJM | June-August | top 1% | 25 | 2.52 | 2.10 | 2.13 | 2.17 |
| PJM | June-August | top 10% | 243 | 2.28 | 1.99 | 2.03 | 2.06 |
| PJM | December-February | top 1% | 29 | 0.97 | 1.09 | 1.05 | 1.30 |
| PJM | December-February | top 10% | 290 | 0.88 | 1.02 | 0.97 | 1.03 |

Of the first two methods, the irradiance scale is closer in all eight rows, by 0.02-0.08. The mapping is the closest
of the three in ISONE's winter rows and PJM's summer rows, and the furthest in PJM's winter rows (1.30 against
EIA-930's 0.97 for the top 1%). In PJM's summer peaks the three give 2.10-2.17 where EIA-930 gives 2.52. In ISONE's
winter peaks they give 0.83-0.99 where EIA-930 gives 0.21. Eighteen of those 29 hours fall on 21 and 22 January 2019
(EST). On 20 January (UTC), the USCRN stations below at Durham, Kingston and Millbrook had 20-65 mm of
precipitation (all of it below 0 °C at Durham and Millbrook, nearly all above at Kingston), and on 21-22 January their
temperatures were near -15 °C. In the 12 of the 29 hours with the sun up (10 on 21-22 January, 2 on 31 January),
EIA-930's solar averages 0.52, against 2.0 with the mapping, 2.2 with the irradiance scale and 2.4 with epsilon,
consistent with snow or ice on the panels, which none of the methods models. The top 1% rows rest on 25-37 hours from
five to nine days each. PJM's rows also depend on the pairing of demand and solar: if PJM stamps its demand at the end
of the hour but its solar at the start, as "Timing" suggests for the solar, each solar hour goes with the demand stamped
an hour later, and PJM's top 1% rows become 3.05 (EIA-930), 2.56 (epsilon), 2.64 (irradiance scale) and 2.70 (mapping)
in summer and 0.61, 0.78, 0.73 and 0.87 in winter. The methods then compare as before.

### TGW's irradiance at ground stations

TGW's GHI (WRF's SWDOWN) at the extracted cell nearest each of seven ground stations is compared with the station's
measurements over 2012-2019. Six stations are in NOAA's US Climate Reference Network (USCRN; Diamond et al. 2013,
https://doi.org/10.1175/BAMS-D-12-00170.1), whose hourly means are used where USCRN's quality flag is 0. The seventh is
NOAA's SURFRAD station at Penn State (Augustine et al. 2000,
https://doi.org/10.1175/1520-0477(2000)081<2341:SANSRB>2.3.CO;2), whose broadband pyranometer, run to the Baseline
Surface Radiation Network's standards, is a check on USCRN's silicon pyranometers; only its monthly means are used (95
of 96 months, those with at least 90% of their minutes). SURFRAD's hourly data, and those of NOAA's SOLRAD station at
Sterling, Virginia, come as one file a day and were not downloaded. TGW's value for an hour is the mean of its
instantaneous values at the hour's two ends: at every USCRN station this mean correlates better with the measured hourly
mean (0.916-0.934) than either end alone. An hour is clear if its GHI is at least 0.8 of Haurwitz's (1945,
https://doi.org/10.1175/1520-0469(1945)002<0154:IIRTCA>2.0.CO;2) clear-sky GHI at the middle of the hour, with the sun
at least 8.6° above the horizon.

| Station | Region | Distance to cell (km) | TGW / measured | Yearly range | June-August | December-February | Clear in both | Clear hours, measured | Clear hours, TGW |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Durham, NH | ISONE | 32.8 | 1.19 | 1.16-1.23 | 1.14 | 1.32 | 1.06 | 46% | 66% |
| Kingston, RI | ISONE | 3.5 | 1.19 | 1.15-1.22 | 1.15 | 1.30 | 1.07 | 47% | 66% |
| Ithaca, NY | NYIS | 5.8 | 1.26 | 1.21-1.31 | 1.19 | 1.50 | 1.07 | 35% | 60% |
| Millbrook, NY | NYIS | 11.2 | 1.24 | 1.17-1.34 | 1.16 | 1.41 | 1.07 | 42% | 67% |
| Avondale, PA | PJM | 5.6 | 1.22 | 1.19-1.26 | 1.17 | 1.35 | 1.07 | 44% | 68% |
| Charlottesville, VA | PJM | 27.2 | 1.20 | 1.17-1.25 | 1.19 | 1.27 | 1.07 | 46% | 67% |
| Penn State, PA (SURFRAD) | PJM | 12.4 | 1.22 | 1.19-1.24 | 1.17 | 1.38 | | | |

TGW / measured is TGW's sum over the station's, over all hours with a measurement (months at Penn State), and then by
year and by season. Clear in both is the same ratio over the hours clear at the station and in TGW. The last two columns
are the shares of daytime hours that are clear.

Over 2012-2019, TGW's GHI is 19-26% above the measured at the six USCRN stations and 22% above at Penn State, and it is
above the measured in every year at every station (by 15-34%). The bias in TGW's irradiance thus accounts for most of
the PV bias: over 2012-2018 the uncalibrated PV is 1.30 (NYIS), 1.33 (ISONE) and 1.29 (PJM) times EIA-923's generation,
and the irradiance scale's 0.770 and 0.794 correspond to TGW's GHI being 30% and 26% too high. Divided by the stations'
GHI ratios in its region, the uncalibrated PV is still 3-12% above EIA-923's. That remainder can come from plant losses
beyond PVWatts' 0.1408; from TGW's excess of clear hours, which raises the irradiance on tilted and tracking panels by
more than it raises GHI; or from a GHI bias at the plants that differs from the stations'. These checks do not separate
them.

TGW's bias differs between clear and cloudy hours and between seasons. In the hours clear at the station and in TGW, TGW
is 6-7% high; in the hours that are cloudy at a station, it is 52-60% high. TGW is clear in 60-68% of daytime hours,
against 35-47% at the stations, and its excess is larger in winter (27-50%) than in summer (14-19%). A single factor of
0.75-0.79, on the irradiance or on the output, lowers TGW's clear hours by 21-25% when they are only 6-7% high, and
leaves its winter output too high against its summer output: the two errors that epsilon and the irradiance scale show
in "Hourly shape".

USCRN's hourly files (https://www.ncei.noaa.gov/pub/data/uscrn/products/hourly02/) and SURFRAD's monthly means
(https://gml.noaa.gov/aftp/data/radiation/surfrad/averages/) were downloaded on 15 December 2026, USCRN's with
`workflow/calibration/uscrn.jl`. SHA-256 of each station's yearly files (2012-2019 unless noted), concatenated in
order; the clear-sky index mapping uses all twelve USCRN stations:

| Station | Files | SHA-256 |
| --- | --- | --- |
| Durham, NH | `CRNH0203-<year>-NH_Durham_2_N.txt` | `9d84a712d8ff50885c2188082ab2e5833d3f434fd2f034df3a05a208474c807d` |
| Kingston, RI | `CRNH0203-<year>-RI_Kingston_1_W.txt` | `d61005c04d6b96985d001a81399963f99cee830566d9ccd2c10a251c4b2a199f` |
| Ithaca, NY | `CRNH0203-<year>-NY_Ithaca_13_E.txt` | `6e2e941dc9de227bbe33fed8bfae1ed66d9bfa59e6da5283a1f76a4d3f92719a` |
| Millbrook, NY | `CRNH0203-<year>-NY_Millbrook_3_W.txt` | `6b6b955936710c86264524084bdf2859a454de677ba3dd7d709dc26561afeb5a` |
| Avondale, PA | `CRNH0203-<year>-PA_Avondale_2_N.txt` | `c3d2f14335ced7d82bbba16224118bd84535e06df7689163c4dcee8e6b21fe13` |
| Charlottesville, VA | `CRNH0203-<year>-VA_Charlottesville_2_SSE.txt` | `4c721eeb3fc3fc792863e2e6904337c25e10a6c465752f7de3cffff9ecb689d1` |
| Old Town, ME | `CRNH0203-<year>-ME_Old_Town_2_W.txt` | `bd153a2b682f4c5b1ac30407c263752784ef3eb8ab73cb2e04e56107b6f7eb41` |
| Cape Charles, VA | `CRNH0203-<year>-VA_Cape_Charles_5_ENE.txt` | `e1807c497bba8c3a099d5f5f9ed30fe3b434c2137265b9831220abc50f8538e8` |
| Coshocton, OH (2012-2016) | `CRNH0203-<year>-OH_Coshocton_8_NNE.txt` | `112f86c495adaf29dfb14c8793697f9575ff568b2eec8b352004ffc3f27a0508` |
| Wooster, OH (2016-2019) | `CRNH0203-<year>-OH_Wooster_3_SSE.txt` | `d079336e8c2b26537066a10a95a8e60590cca3a38877e21f22baa7d34288818b` |
| Elkins, WV | `CRNH0203-<year>-WV_Elkins_21_ENE.txt` | `3a20af2c666479d7011627014e7706fae31547fe51df0f6f6f59d7f9a2e9ef50` |
| Shabbona, IL | `CRNH0203-<year>-IL_Shabbona_5_NNE.txt` | `cac2493426a95bb58bee45b2b1b420d85d2ab09d546e4175c166c504a3193335` |
| Penn State, PA | `psu<yy>ave.dat` | `bb49172723fbd57d6c5c2c27e7d169e1043208671ab932dc356f5aeea885eaed` |

## Assumptions

- IESO takes NYIS's onshore wind and PV terms: EIA-860 and EIA-923 cover no Ontario plants.
- Every region's offshore wind takes the factor fitted to Block Island. The site table lists the plant as onshore_wind
  (`eia860_sites.jl` does not tell offshore wind apart). `calibrate.jl` finds it by its EIA-923 prime mover, WS, leaves
  it out of the onshore fits and keeps it in the hourly fleet. `cf_neighbors.jl` counts it among the 67 sites of
  ISO-NE's onshore wind, with 2% of their capacity.
- Distributed PV takes the clear-sky index mapping and its region's utility PV losses: EIA-923 has no plant-level
  generation for it, so its bias is assumed to equal that of the region's utility plants.
- The fits use IEC class composite power curves at EIA-860's hub heights, while `cf_runs.jl` and `cf_neighbors.jl` use
  RenewableCF's default turbines (NREL's 2020 ATB 5.5 MW reference turbine onshore, 15 MW offshore) at 100 m. We assume
  that the speed scale fitted with the IEC curves at those heights holds for the default turbines at 100 m.
- Each wind generator's IEC class comes from its design wind speed (class III up to 7.5 m/s, II up to 8.5 m/s, I above).
  EIA-860 also reports a wind quality class, which is not used. Holiday Hill Community Wind (ISONE, 5 MW) has neither a
  hub height nor a design wind speed and is left out.
- A plant-year is used only if EIA-923 has all twelve months and every one of the plant's generators was online for the
  whole year by EIA-860's operating and retirement months. EIA-923's months are local; the simulated years are UTC
  years.
- A plant-year whose twelve months are all zero is taken as a missing report and left out of the fit and the hold-out.
  In PV it leaves out 17 fitted plant-years (10 in ISONE, 7 in PJM) and 3 held-out ones (PJM); in wind, 3 fitted (PJM)
  and 3 held-out (2 in PJM, 1 in ISONE). The rule's effect on the present terms was not computed. Under epsilon, PV's
  earlier calibration, it changed ISONE's term by 1% and PJM's by 0.1%. No plant-year is screened by its ratio of
  observed to simulated generation.
- The terms are those fitted on 2012-2018. They were not refitted on 2012-2019 after the hold-out check.
- The clear-sky index mapping takes USCRN's silicon pyranometers as the truth. At Penn State, TGW's GHI is 1.22 times
  SURFRAD's broadband measurement, within the 1.19-1.26 of the six USCRN stations in "TGW's irradiance at ground
  stations", so a bias in USCRN's pyranometers larger than that spread would have shown up there; a smaller one would
  not.
- One mapping serves every region and site: the stations and TGW's cells are pooled over NYIS, ISONE and PJM. "Leaving
  out one site" gives the error this leaves at each station: TGW's GHI 0.95-1.04 times the station's over the year,
  0.93-1.12 in December-February.
- RenewableCF does not model snow on the panels. The fitted losses take up its effect on annual generation, but not its
  timing (see "Monthly generation").
- Hours with the sun below 8.6° at the middle of the hour (cos z under 0.15) take the month's low-sun factor rather
  than a mapping of their own: the clear-sky GHI is small at low sun, so a small error in it changes kc by a large
  fraction.

## Reproducing

`calibrate.jl` with its defaults wrote `terms_tgw.csv`, `kc_mapping_tgw.csv` and `checks/` in about 14 minutes on a
laptop. Its observed inputs were the USCRN files, whose sums are in "TGW's irradiance at ground stations", and three
tables written by the downloaders in December 2026, with these SHA-256 sums:

| Input | SHA-256 |
| --- | --- |
| `eia923.jl`'s 2012-2019 table | `6002a915e43dac530619f226dce5fa2aaab022be1d89ef5cc2f2653759915376` |
| `nyiso_fuel_mix.jl`'s 2016-2019 table | `cb0dab0fc5662e57eaa8f4ca1a69a939f0ad245df2f07a7b11ddaa0705ad4152` |
| `eia930.jl`'s July 2018 to December 2019 table | `19be699a5d617b84aab57ff02021ceb75b2a5c5ce6dc00df6eceaa53c4d4f2ec` |

EIA revises its files, so a later download can differ.
