# data/ties

`hq_schedule.toml` holds the fitted model of Hydro-Québec's two ties into New York; `workflow/ties/fit_hq_schedule.py`
writes it. `workflow/ties/hq_schedule.jl` turns it into a fixed hourly schedule of both ties for each weather year
(`tie_schedule_<year>.csv`), which ACORN reads with its option `source_schedules: "fixed"`. `montreal_bias.csv` holds
TGW's temperature bias at Montréal, which `hq_schedule.jl` subtracts. The ties are:

- the ties into zone D at Châteauguay and Cedars (ACORN's `Source_HQ_D_48`), NYISO's interface "SCH - HQ - NY";
  below, "zone D" means these ties. By default they take the central level, a net import of 1.0 TWh a year, with the
  shape fitted to 2023-2026.
- the Champlain Hudson Power Express (CHPE) into zone J (`Source_HQ_J_81`), NYISO's interface "SCH - HQ_CHPE". By
  default it delivers its contract's 10.4 TWh a year, with its diurnal shape of August to December 2026, capped at
  1,250 MW, less cuts on days colder than -15 °C in Montréal.

`study.toml`'s `[hq]` table sets the levels. Zone D can instead take its low or high level, or any annual net import
in TWh (with the central level's shape), and CHPE its contract's level without cuts or its floor. Flows are in MW,
positive into New York, so a negative zone D flow is an export to Québec.

## Zone D

In each hour, zone D's flow is

```
clamp(L + m[month] + d[season, hour] + f(T), -1000, 1500)
```

where the month, the season (December-February, March-May, June-August, September-November) and the hour of the
day are in Eastern prevailing time, and T is Montréal's mean temperature over the local day. The temperature
response f is piecewise linear, with knots at 10, 0, -10 and -20 °C below which it changes slope (days colder than
-24 °C count as -24 °C) and one at 20 °C above which it changes again. The flows stay for long periods at the
export limit, -1,000 MW, and the import limit, 1,500 MW, which is about the sum of NYISO's import limits at
Châteauguay (1,310 MW) and Cedars (about 200 MW).

In the fit, the level L is continuous and piecewise linear in time, with a knot at each 1 January. The model,
clipped at the limits, is fitted by least squares (SciPy's `least_squares`, with zero gradient in the hours at a
limit) to hourly flows, each the mean of at least 9 of the hour's 12 five-minute values. It leaves out periods of 24
hours or more whose flow is under 1 MW in magnitude, taken as outages. There are two shapes, each with its own month,
hour and temperature terms:

| Shape | Years fitted | Hours | R², hourly | R², daily means |
| --- | --- | --- | --- | --- |
| `surplus_2016_2022` | 2016-2022 | 58,707 | 0.33 | 0.40 |
| `recent_2023_2026` | 2023 to 16 December 2026 | 32,237 | 0.61 | 0.70 |

Before the limits apply, the 2023-2026 shape rises as days cool to -10 °C, where it is 530 MW above its value at
10 °C, and falls below that value only on days colder than about -20 °C (640 MW below it at -22 °C). Days below
-20 °C are few in the fitted years: 15 in 2016-2022 and 3 in 2023-2026.

In a schedule, L is a constant. `hq_schedule.jl` solves for L so that the mean flow over the weather of `[hq]
level_years` (1982-2019 of the historical climate) is the level's annual energy over 8,760 hours. It holds L for
every weather year and climate, so each year's net import depends on its weather: under the central level, a year
with more days below -20 °C imports less. The levels and their shapes are:

| Level | Net import (TWh a year) | Shape | Basis |
| --- | --- | --- | --- |
| low | -5.0 | `recent_2023_2026` | zone D's net flows of 2025 and of 2026 to 16 December, -4.4 and -5.6 TWh |
| central | 1.0 | `recent_2023_2026` | between two estimates for 2040 (below) |
| high | 9.9 | `surplus_2016_2022` | the mean of 2016-2022 |

The two estimates behind the central level are:

1. Hydro-Québec sold 36.2 TWh outside Québec in 2021. If it sells the same in 2040, subtracting the firm exports it
   has committed for 2040 (6.0 TWh to NB Power, 9.45 TWh through the New England Clean Energy Connect, NECEC, and 10.4
   TWh through CHPE) leaves about 10 TWh. Zone D took 27% of the 2021 sales; at that share it would take about 3 TWh.
2. A regression of zone D's annual net flow on Québec's generation and the electricity available for use in Québec
   (Statistics Canada, 2005-2025; R² 0.86) gives -1.4 TWh for 2040. Its inputs are the 2016-2022 means, with
   generation and use each raised by 60 TWh (the new supply that Québec's integrated resource plan sets for 2040)
   and use raised by another 19.85 TWh for the NECEC and CHPE contracts.

The central level, 1.0 TWh, lies between them, near their midpoint (0.7 TWh). From 2016-2022 to 2024-2025, Québec's
generation fell by 22 TWh while the electricity available for use in Québec rose by 7.5 TWh (Statistics Canada), and
Hydro-Québec's Annual Report 2025 says it "must continue to limit its exports due to the context of low runoff".
Neither estimate can predict Québec's runoff in 2040, so the central level is a scenario, not a forecast.

## CHPE

CHPE's terms come from Agreement No. 177015 of 29 November 2021, its Tier 4 agreement between NYSERDA and H.Q.
Energy Services (U.S.):

- "The Bid Quantity for all purposes under this Agreement shall be 10,402,500 MWh." (Article I)
- The minimum delivery in each capability measurement period "shall not exceed the product of 40% and the Bid
  Quantity" (section 4.08(a)).
- The Winter Capability Period runs from 1 November to 30 April (Article I), and the summer from 1 May to 31
  October.

The cap is the line's rating: Hydro-Québec's Form 18-K describes "the 1,250-MW CHPE line". The diurnal shape is CHPE's
mean flow by hour of the day from 1 August to 16 December 2026, divided by its mean. CHPE first flowed on 28 April
2026, but from May to July it carried no flow in about 90% of hours; from August it ran most days. Flows peak at
18:00-19:00 and are lowest overnight. Under the contract level, the shape is scaled until summer (May-October) and
winter (November-April) each average the Bid Quantity over 8,760 hours (1,187.5 MW), and capped at 1,250 MW, so CHPE
runs at 1,250 MW except from midnight to 06:00. The floor option assumes that Hydro-Québec withholds CHPE's deliveries
on the coldest days: it holds summer to 40% of the Bid Quantity and cuts whole winter days, coldest first, until
winter's energy falls to 40% of the Bid Quantity as well. The agreement averages the minimum over three periods of the
same season, while the option applies it to each period separately.

### Cuts on cold days

With `chpe = "temperature"`, the default, each day's flow under the contract level is multiplied by the share that
Québec still delivers at Montréal's mean temperature that day. The share is 1 at -15 °C and above, 0.44 at -20.5 °C
and below, and linear between them. We assume that the energy withheld is not made up on other days.

The share is fitted to zone D's flows, because CHPE has not yet been through a full winter. In 2016-2022 Québec had a
surplus: from December to February, zone D imported more than 1,000 MW on 85% of the days between -15 and 5 °C. The
fall on colder days shows how much less Québec sent when its own demand was high. The fit (`cold_ramp` in
`fit_hq_schedule.py`) takes the 612 days of December to February of those years with a mean temperature below 5 °C and
at least 20 hours of flow outside outages. It chooses the two temperatures, the share left and a level for each winter
that minimize the squared error of the daily mean flows (R² 0.25 within winters). The intervals come from resampling
calendar weeks 1,000 times:

| Montréal's daily mean | Share delivered | 95% interval |
| --- | --- | --- |
| -12 °C | 1.00 | 1.00-1.00 |
| -15 °C | 1.00 | 0.82-1.00 |
| -18 °C | 0.69 | 0.44-0.80 |
| -21 °C | 0.44 | 0.30-0.58 |

Three other sources support cuts on cold days:

- Québec's daily peak demand rises by about 480 MW for each degree colder, in a regression on Montréal's daily mean
  temperature with a level for each winter (weekdays below -5 °C from December to February of 2019-2023; R² 0.77).
- Hydro-Québec cut deliveries on the New England Clean Energy Connect (NECEC), a 1,200 MW line that opened on 16
  January 2026, during that winter's cold: flows largely stopped on 24-26 January, and the lawsuits concern 12 days in
  January and February.
- In its capacity price formula, CHPE's agreement credits the line with 0 MW in winter, against 1,250 MW in summer.
  Its minimum delivery is an average over three capability periods of the same season, so it sets no daily
  requirement.

The limits of the fit are:

- Few days are very cold: 26 of the 612 were below -18 °C.
- The flows were market sales, while CHPE's deliveries are under contract, so Hydro-Québec may cut CHPE less, or only on
  colder days.
- Québec's demand and supply in 2040 will differ from those of 2016-2022.

CHPE's first full winter will allow a fit to its own flows.

## Temperature

The schedules use Montréal's daily mean temperature. In the workflow it is TGW's 2 m temperature at the grid cell
nearest Montréal-Trudeau airport (x 362, y 219 of the 424 by 299 grid, 2.6 km from the airport).
`workflow/weather/sites.jl` adds the airport to the extraction's site table. `hq_schedule.jl --temperature` takes a
table of daily means in place of the extraction, such as one built from the airport's observations, and subtracts no
bias.

The model was fitted to the airport's observations, and TGW is colder there in winter. `montreal_bias.csv` holds TGW's
bias in each calendar month: its mean minus the observed one, over the 9,165 days of 1980-2019 with at least 20 hours
of both (about 25 years' worth, from 34 years). `hq_schedule.jl` subtracts the month's bias from each of TGW's daily
means, in every climate. This assumes the same bias in warmer climates, and leaves the warming between climates
unchanged. The bias is largest in January, -4.8 °C, and within 0.4 °C of zero from May to August. In December-February
it stays between -4.0 and -4.8 °C in each decade. The mean number of days from December to February at or below a
temperature is:

| | -12 °C | -15 °C | -18 °C | -21 °C |
| --- | --- | --- | --- | --- |
| Observed | 21.2 | 11.2 | 5.1 | 1.8 |
| TGW | 40.3 | 28.8 | 18.1 | 9.7 |
| TGW less the bias | 23.2 | 14.0 | 6.8 | 2.3 |

The correction shifts the mean and not the spread, so too many cold days remain: 14.0 a winter at or below -15 °C,
against 11.2 observed. `workflow/ties/montreal_bias.py` writes the file from TGW's extraction and ISD's files of the
airport for 1980-2019 (downloaded as in "Refitting", with these years):

```
uv run --script workflow/ties/montreal_bias.py <extraction>/historical_1980_2019 <ISD folder> \
    data/ties/montreal_bias.csv
```

## Refitting

The fit needs NYISO's monthly files from January 2016 on and the airport's hourly observations: NOAA ISD's for
2016-2024 and GHCNh's from 2025 on. From the repository root, with each download in a folder of its own:

```
for y in $(seq 2016 2026); do for m in 01 02 03 04 05 06 07 08 09 10 11 12; do
    curl -sf -o <NYISO folder>/${y}${m}01ExternalLimitsFlows_csv.zip \
        http://mis.nyiso.com/public/csv/ExternalLimitsFlows/${y}${m}01ExternalLimitsFlows_csv.zip
done; done
for y in $(seq 2016 2024); do
    curl -sf -o <ISD folder>/71627094792_$y.csv https://noaa-global-hourly-pds.s3.amazonaws.com/$y/71627094792.csv
done
for y in 2025 2026; do
    curl -sf -o <GHCNh folder>/GHCNh_CAN07025251_$y.psv \
        https://www.ncei.noaa.gov/oa/global-historical-climatology-network/hourly/access/by-year/$y/psv/GHCNh_CAN07025251_$y.psv
done
uv run --script workflow/ties/fit_hq_schedule.py <NYISO folder> <ISD folder> <GHCNh folder> \
    data/ties/hq_schedule.toml
```

The limits, the temperature knots, the levels, CHPE's terms and the fitted years are constants at the top of
`fit_hq_schedule.py`.

## Sources

All accessed in December 2026.

| Data | From | Used |
| --- | --- | --- |
| NYISO, external limits and flows (five-minute scheduled interchange by interface) | http://mis.nyiso.com/public/csv/ExternalLimitsFlows/ | January 2016 to 16 December 2026 |
| NOAA, Integrated Surface Database (global hourly), Montréal-Trudeau airport, station 71627094792 | https://noaa-global-hourly-pds.s3.amazonaws.com/ | 2016-2024 for the fit; 1980-2019 for TGW's bias |
| NOAA, Global Historical Climatology Network hourly (GHCNh), the same airport, CAN07025251 | https://www.ncei.noaa.gov/oa/global-historical-climatology-network/hourly/access/by-year/ | 2025-2026 |
| Hydro-Québec, history of electricity demand in Québec (hourly) | https://www.hydroquebec.com/documents-data/open-data/history-electricity-demand-quebec/ | 2019-2023, the response of peak demand to temperature |
| U.S. Energy Information Administration, Today in Energy, on NECEC | https://www.eia.gov/todayinenergy/detail.php?id=67105 | NECEC's stop of 24-26 January 2026 |
| Canary Media, on the lawsuits over NECEC's cuts | https://www.canarymedia.com/articles/hydropower/massachusetts-utilities-hydro-quebec-sue-each-other | the 12 days in dispute |
| CHPE's Tier 4 agreement (Agreement No. 177015), as Hydro-Québec filed it with the Canada Energy Regulator | https://docs2.cer-rec.gc.ca/ll-eng/llisapi.dll/fetch/2000/90464/90548/624963/4236464/4297002/C22582-3_annexe_A_reponse_1.2_a_HQUS-NYSERDA_Contract_-_A8J3C5.pdf?nodeid=4297670&vernum=-2 | CHPE's terms |
| Gouvernement du Québec, integrated energy resource management plan 2026-2050 | https://cdn-contenu.quebec.ca/cdn-contenu/adm/min/economie/publications-adm/politique/202607-Quebec-integrated-energy-resource-management-plan.pdf | 60 TWh of new supply by 2040 |
| Hydro-Québec, Annual Report 2025 | https://pannes.hydroquebec.com/data/documents-donnees/pdf/hq-rapport-annuel-2025-anglais.pdf | sales outside Québec in 2021; low runoff |
| Hydro-Québec, Form 18-K for 2025 | https://pannes.hydroquebec.com/relations-investisseurs/pdf/18-K-2025.pdf | firm export contracts; CHPE's rating |
| Statistics Canada, table 25-10-0021 (electric power, electricity supply and disposition) | https://www150.statcan.gc.ca/n1/tbl/csv/25100021-eng.zip | Québec's generation and use, 2005-2025 |
