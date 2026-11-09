# Integrating the AgWise Planting Date and Cultivar workflow and the IWMI Digital Twins tool for maize advisory development in Chókwè, Mozambique

**Project period:** 2026  
**Case study:** Chókwè, Mozambique | Maize | 2025/26 season

## 1. Introduction

This report documents the integration of the AgWise Planting Date and Cultivar
(PDate) advisory workflow, the DSSAT crop-growth model, and the IWMI Digital
Twins tool. AgWise PDate converts seasonal climate information and spatial
agronomic inputs into planting-date and cultivar recommendations. DSSAT
simulates crop phenology, biomass accumulation, and yield under specified
weather, soil, cultivar, and management inputs. IWMI Digital Twins provides
geospatial and temporal indicators describing precipitation, reference
evapotranspiration, soil-moisture conditions, irrigation likelihood, and
evaporative demand.

Integrating the tools brings climate information, process-based crop response,
and observed or analysed agro-hydrological conditions into one decision
workflow. This improves traceability of the advisory, permits precipitation
inputs to be tested directly in DSSAT, and provides a basis for comparing
rainfed and irrigation-supported management strategies. The integration does
not replace DSSAT with an external index; each variable retains a defined
role, unit, temporal coverage, and provenance.

The report evaluates three integration approaches:

1. IWMI agro-hydrological context in the advisory layer.
2. The preferred IWMI rainfall integration into the DSSAT weather workflow.
   Synthetic daily rainfall is used first to prove the workflow, then IWMI
   daily rainfall is plugged into the same path for accurate values.
3. Scenario-based DSSAT integration, using IWMI agro-hydrological indicators to
   weight and rank alternative management scenarios.

### 1.1 Problem and rationale

Maize management decisions must be made before the season unfolds, while
rainfall timing, soil moisture, soil conditions, and crop-development
responses are uncertain. A useful digital advisory therefore needs to connect
climate information to crop simulation and express the result as an actionable
planting-date and cultivar recommendation rather than as a weather map alone.
This is both an agronomic problem—matching management to moisture and crop
requirements—and a data-science problem—combining forecasts, observations,
spatial inputs, and uncertainty without overstating what the data support.

The AgWise PDate workflow provides the forecast-to-advisory foundation.
DSSAT simulates crop development and yield for alternative planting dates and
cultivars. The IWMI Digital Twins tool contributes agro-hydrological evidence:
precipitation products, evapotranspiration (ET), irrigation likelihood,
evaporative-stress indicators, and soil-moisture or water-access information.
These variables have different roles: precipitation can enter the DSSAT weather
file, while ET, soil moisture, irrigation likelihood, and evaporative demand
provide contextual or scenario-selection evidence.

This separation follows established crop-model decision-support practice:
DSSAT is used to simulate management and yield responses, while external
observations and contextual products are documented with their units,
provenance, temporal role, and uncertainty [1–3].

![AgWise–DSSAT–IWMI integration workflow](./agwise_iwmi_workflow.svg)

## 2. Shared workflow and study design

The Chókwè use case covers `2025-11-01` to `2026-02-28`, uses a one-month
forecast lead, maize cultivar ID `900111`, and the manual extent
`-23.5, 32.5, -25.5, 33.5` in `[N,W,S,E]` order. The shared DSSAT variables
are daily `PRCP`, `TMAX`, `TMIN`, and `SRAD`.

AgWise bias correction uses historical reference observations and model
hindcasts to learn systematic forecast errors, then applies the correction to
the new forecast. Corrected AgWise temperature and solar-radiation fields
remain in the DSSAT handoff for the interim rainfall experiment. When enabled,
the rainfall override changes only `PRCP`/DSSAT `RAIN` on overlapping dates.

To keep results interpretable, comparisons must hold the following constant:
forecast period, DSSAT executable, soil inputs, cultivar options, grid-cell
set, forecast files, and model settings. The original broad run used 62 cells;
the controlled current comparison used the same localized 13-cell set for both
rainfall scenarios.

## 3. Methodology

### 3.1 Approach 1 — IWMI agro-hydrological context in the advisory layer

**Purpose.** Add agro-hydrological information without changing the DSSAT
simulation or silently altering the recommendation.

**Inputs and processing.** The IWMI adapter discovers STAC items, records the
collection and asset provenance, samples the nearest raster cell when
requested, applies scale and offset metadata, and preserves both decoded and
raw values. The advisory separates temporal roles:

- Historical precipitation anomaly: contextual reference, not a current-season
  observation or forecast.
- ET fraction: displayed with the product-definition warning because linked
  metadata conflict for that collection.
- Irrigation likelihood: reported as a probability, not a binary irrigated
  classification.
- Evaporative stress: reported as a unitless index with provisional project
  bands; these are not an IWMI product legend.

The normalized payload records source URLs, period, temporal role, coordinates,
unit, scale, offset, and sampling method. These values are displayed beside the
DSSAT result and do not enter the treatment-ranking function.

![IWMI agro-hydrological context integration](./iwmi_context_integration.svg)

### 3.2 Approach 2 — IWMI rainfall integration into the DSSAT weather workflow

**Purpose.** Prove and then operationalize the IWMI rainfall input path in the
DSSAT weather workflow. This is one approach with two stages: synthetic daily
rainfall is used first to demonstrate that the workflow is executable; once
IWMI provides daily rainfall, those observations replace the synthetic series
without changing the architecture.

The Digital Twins `/chatbot/rainfall_analyses` export supplied 309 monthly
values from 2001-01 through 2026-09. It is not a daily observational dataset:
the metadata records `daily_observations: false`. The existing 2001–2016
values match all 192 overlapping months in the new export.

For each month with target total \(M\) and \(D\) days:

1. Select the exact target-year `YYYY-MM` total when available.
2. Set the number of wet days to \(K=\max(1,\mathrm{round}(Df))\), with
   \(f=0.25\) by default.
3. Select \(K\) days reproducibly without replacement.
4. Draw event weights \(w_i\sim\mathrm{Gamma}(1.5,1.0)\).
5. Allocate rainfall using
   \[
   R_i=M\frac{w_i}{\sum_j w_j}.
   \]

Dry days receive zero; the wet-day values sum to the monthly target, subject
to output rounding. For 2025/26 the selected totals were 139.50, 140.35,
209.99, and 16.47 mm for November through February, with no climatology
fallback. The resulting daily sequence is synthetic and is replicated across
DSSAT forecast points. It does not reconstruct observed storm timing,
persistence, extremes, spatial variation, or rainfall–temperature dependence.

The synthetic file is passed as `IWMI_PRCP_CSV`. At the DSSAT handoff,
synthetic rainfall replaces AgWise PRCP only on covered dates; AgWise
`TMAX`, `TMIN`, and `SRAD` remain in use. The synthetic series is not sent
through AgWise bias correction because exact IWMI monthly totals are the
experimental target.

![Preferred IWMI rainfall integration](./iwmi_rainfall_integration.svg)

### 3.3 Approach 3 — Scenario-based DSSAT integration

**Purpose.** Run DSSAT under explicit management scenarios and use IWMI
agro-hydrological indicators and data products to weight and rank those
scenarios.

This approach is distinct from Approach 2. Approach 2 verifies the rainfall
input path. Approach 3 compares alternative DSSAT management pathways, such as
rainfed, supplemental-irrigation, and irrigated scenarios. IWMI STAC and API
evidence—including precipitation, evapotranspiration, irrigation likelihood,
evaporative stress, soil moisture, and access conditions—supports scenario
weighting and ranking alongside feasibility, cost, risk, and yield.

The recommended sequence is:

1. Define valid DSSAT management variants and required irrigation access.
2. Collect IWMI STAC/API evidence with provenance, temporal role, units, and
   uncertainty.
3. Weight scenarios using irrigation feasibility and agreed yield, risk, and cost
   criteria.
4. Rank the scenarios and expose the preferred and conditional alternatives in
   the advisory.
5. Repeat across seasons before considering operational advisory use.

Approach 2 is the preferred integration direction. Approach 3 is a separate
decision-support extension that can use the completed Approach 2 rainfall
workflow while the broader agro-hydrological evidence helps determine which
management scenario is feasible and preferred.

![Scenario-based DSSAT integration](./iwmi_dssat_scenarios.svg)

## 4. Results by integration approach

| Approach | What was measured | Result | Readiness |
|---|---|---|---|
| 1. Advisory context | Availability, provenance, units, periods, and display of four IWMI layers | Precipitation anomaly -12.91%; ET fraction 0.60%; irrigation likelihood 0.036; stress index 0.50; no DSSAT reranking | Context layer implemented |
| 2. Preferred IWMI rainfall integration | Matched DSSAT treatment summary using 13 cells | Recommendation remained 30 Nov 2025, Short; median yield changed 2,996 → 2,973 kg/ha (-23 kg/ha; -0.77%) | Synthetic-input execution verified |
| 3. Scenario-based DSSAT integration | Scenario definitions, evidence inputs, and ranking equation | Rainfed, supplemental-irrigation, and irrigated pathways specified for execution and ranking | Decision-support extension specified |

### 4.1 Approach 1 result

The advisory successfully carried contextual IWMI values with source,
sampling, temporal-role, unit, scale, and offset metadata. The historical
precipitation anomaly was not interpreted as a 2025/26 forecast. The context
was therefore useful for interpretation, but it did not alter the DSSAT
ranking. Figure 4 summarizes the normalized values exposed to the advisory.

![Approach 1 normalized agro-hydrological metrics](./approach1_context_metrics.svg)

### 4.2 Approach 2 result

The controlled 13-cell comparison produced:

| Metric | AgWise PRCP baseline | IWMI synthetic PRCP | Difference |
|---|---:|---:|---:|
| Recommended date | 30 Nov 2025 | 30 Nov 2025 | Unchanged |
| Cultivar | Short | Short | Unchanged |
| Median HWAH | 2,996 kg/ha | 2,973 kg/ha | -23 (-0.77%) |
| Number of simulations | 13 | 13 | Matched |

The synthetic precipitation totals were 139.50 mm in November, 140.35 mm in
December, 209.99 mm in January, and 16.47 mm in February, for 506.31 mm over
the four-month simulation period. The current 13-cell run produced a spatial
P10–P90 HWAH range of 2,895–3,065 kg/ha. Figure 5 shows the median yield
comparison. The planting-date and cultivar recommendation was invariant across
the two precipitation inputs.

![Approach 2 median yield comparison](./approach2_yield_comparison.svg)

### 4.3 Approach 3 result status

The scenario-based extension defines a reproducible DSSAT interface for three
management pathways: rainfed, supplemental irrigation, and irrigated. Each
pathway produces the same DSSAT outputs—phenology, biomass, HWAH, and treatment
metadata—so that the advisory can compare them consistently. The proposed
ranking combines simulated yield with feasibility, cost, and production risk;
IWMI precipitation, ET, soil-moisture, and irrigation-likelihood indicators
provide the environmental evidence for those terms. Figure 6 documents the
scoring structure without presenting unexecuted scenario values as results.

![Approach 3 scenario-ranking framework](./approach3_scenario_framework.svg)

## 5. Repository implementation

The implementation is organized so that forecast execution, integration
adapters, use-case configuration, input data, and documentation remain
separable. This makes the rainfall handoff auditable and allows daily IWMI
precipitation to replace the synthetic series without redesigning the PDate or
DSSAT workflow.

![Repository structure at the integration checkpoint](./repository_structure.svg)

## 6. Conclusions, value, and handover

All three integration surfaces are now defined. Approach 1 demonstrates safe
agro-hydrological advisory enrichment. Approach 2 is the preferred IWMI
precipitation integration: synthetic data prove the input path now and IWMI
daily precipitation can populate the same interface later. Approach 3 is the
separate scenario-based DSSAT layer that weights and ranks management
alternatives using IWMI indicators.

The project is valuable and merits continued investment. It has already
delivered a working forecast-to-DSSAT-to-advisory pathway, a controlled
precipitation sensitivity experiment, provenance-aware IWMI integration, and
an extensible scenario-ranking design. The stable recommendation across the
two controlled precipitation inputs and the small median HWAH change
(-0.77%) show that the workflow can support technically interpretable
comparisons rather than isolated model outputs. Continued investment should
prioritize daily IWMI precipitation ingestion, multi-season evaluation,
station/product confirmation, and execution of the three DSSAT management
scenarios. These steps would convert the current engineering and scientific
checkpoint into a stronger operational decision-support product.

## 7. Discussion and checkpoint

The preferred rainfall integration was selected because it changes the
smallest necessary part of the existing AgWise–DSSAT workflow. The AgWise
baseline remains available for comparison, and the rainfall source can be
tested without changing temperature, radiation, soil, cultivar, or DSSAT
logic. Synthetic rainfall was therefore a practical engineering bridge: it
proved that the proposed connection was executable before daily IWMI rainfall
was delivered. It is not evidence that the synthetic sequence reproduces
observed storms or that its yield values are operationally accurate.

Once IWMI supplies daily rainfall, the file can replace the synthetic input at
the same handoff. The next scientific checkpoint is then a matched,
multi-season validation of daily rainfall and DSSAT outputs. The separate
scenario-based extension can build on this stable rainfall workflow by
weighting rainfed, supplemental-irrigation, and irrigated DSSAT runs using
IWMI agro-hydrological evidence, feasibility, cost, risk, and yield.

## 8. Selected references

1. DSSAT Foundation. *Decision Support System for Agrotechnology Transfer*.
   https://dssat.net/
2. AgWise. *CGIAR AgWise decision-support platform and documentation*.
   https://github.com/CGIAR-AgWise
3. IWMI. *Digital Twins and agro-hydrological information services*.
   https://www.iwmi.org/

## 9. Acknowledgements

I acknowledge the support of the International Institute of Tropical
Agriculture (IITA), the CGIAR Initiative on Digital Innovation and the
AgWise team, the International Water Management Institute (IWMI), and the
University of British Columbia (UBC). I am grateful to the supervisors,
researchers, and colleagues whose technical guidance and feedback supported
the development and documentation of this integration.
