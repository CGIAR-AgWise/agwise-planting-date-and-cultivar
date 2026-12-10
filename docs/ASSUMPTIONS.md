# Assumptions

Hardcoded coefficients, equations and modelling assumptions of the production
pipeline.
Usecase keys that override a value are given in `code` font.

## Weather (agwise-datasourcing)

- Forecast: ECMWF SEAS5. Init month = `season_start_month` − `lead_months`
  (`forecast_init_from_usecase()`, `usecases/00_usecase_helpers.R`).
- Bias correction: quantile delta mapping (QDM) against observations, calibration
  years 1993–2016 (`run_datasourcing_export.R`).
  - Observation sample: full calendar years by default; season months only with
    `bc_obs_window: season`.
  - Optional per-zone wet-day threshold (mm) before QDM: `bc_wet_threshold`.
- Ensemble: mean of members by default; every member (51) with `ensemble_members: true`.
- Lead-0 runs: the month before the season start (spin-up) comes from the
  previous month's bias-corrected forecast (`resolve_spinup_source_dir()`).
- Spatial subset: zone point-grid extent + 0.5° bbox buffer, not polygon clipping.
- Site grid spacing: 5 km (`resolution_km`).
- WTH dates parsed by `DSSAT::read_wth()` and output dates before 2000-01-01 are
  shifted +100 years (`merge_DSSAT_output.R`, `import_prestaged_dssat_files.R`).

## Soil

- SOIL.SOL profiles come from agwise-datasourcing (ISRIC SoilGrids, depths
  5/15/30/60/100/200 cm); this repo does not derive soil properties.
- Static in time; one profile per grid cell.
- Soil P (`simulate_P` or a fertilizer mode), `get_isric_olsen_p()`:
  - Mehlich-3 P (0–30 cm, ISRIC AfSoilGrids) spread over depth with
    P(z) = P₀₋₃₀ · 30k / (1 − e^(−30k)) · e^(−k·z), k = 0.03 cm⁻¹, z = layer mid-depth.
  - Olsen P = 0.47 · Mehlich-3 + 2.4 (non-calcareous equation; calcareous soils not
    handled). Written to the FILEX soil analysis section (SMPX = SA001).
- No soil K data: K balance always off.

## Planting dates

- First planting date, one of:
  - Onset detection, `onset_rule` (`onset_rules.csv`, `onset_rules.R`).
    Search starts on day 1 of `season_start_month` and lasts 49 days. Tiers are
    tried in order:

    | rule | tier | rain in 3 days | first day wet | no dry spell of | within |
    |---|---|---|---|---|---|
    | agwise_default | 1 | ≥ 20 mm | no | 10 d | 20 d |
    | agwise_default | 2 | ≥ 10 mm | no | 10 d | 15 d |
    | agwise_default | 3 | ≥ 3 mm | no | – | – |
    | dccms | 1 | ≥ 25 mm | yes | 9 d | 21 d |
    | dccms | 2 | ≥ 25 mm | yes | – | – |
    | dccms | 3 | ≥ 3 mm | no | – | – |

    Dry day < 1 mm (`onset_dry_mm`). If no tier is met, onset = search start; the
    tier reached is stored as an attribute of the dates.
  - A table of dates per point (`planting_dates_file`, `planting_dates_column`),
    matched to the nearest site within 0.01°; unmatched sites are skipped.
- Alternatives: first date + 0, 7, …, 35 days (`n_planting_dates_after_onset` = 5,
  weekly).

## DSSAT experiment (template `Landing/DSSAT/PDVAR.MZX`)

- Planting: 5 plants m⁻² (PPOP = PPOE, `plant_population`), row spacing 75 cm,
  depth 5 cm, dry seed.
- Simulation start (SDATE, ICDAT) = planting − 1 month, kept within the weather file.
- Harvest: on a reported date (HARVS = R), HDATE = last planting + 8 months, capped
  at the last weather date. Runs not mature by then keep their harvested yield.
- Initial soil water: SH2O = LL + (DUL − LL) · `index_soilwat` (default 0 = wilting
  point).
- Initial mineral N per layer from SoilGrids total N (SLNI, % × 10⁴ = ppm):
  SNO3 = 0.0035 · SLNI, SNH4 = 0.0015 · SLNI (`ic_no3_frac`, `ic_nh4_frac`);
  3 and 0.6 ppm where SLNI is missing.
- Initial residue, smallholder maize stover after dry-season grazing: ICRT = 250
  kg/ha roots, ICRES = 500 kg/ha surface residue, ICREN = 0.6 %, ICREP = 0.08 %,
  not incorporated (ICRIP = 0, ICRID = 0) (`ic_root_kg_ha`, `ic_residue_kg_ha`,
  `ic_residue_n_pct`, `ic_residue_p_pct`, `ic_residue_incorp_pct`,
  `ic_residue_incorp_cm`).
- Water balance on; N, P, K off unless `simulate_N`, `simulate_P` or a fertilizer
  mode is set (default: water-limited, zero-input yield).
- No irrigation, tillage, residue management or disease; CO2 from DSSAT's
  default (CO2 = M).
- Fertilizer modes (at most one): template preset (`simple_fertilizer`), NPK rate
  grid (`fert_grid_search`, applied at 0 and 42 DAP, FE005, AP002, 5 cm), or listed
  treatments (`fert_factorial_preset`, `fert_treatments_file`).

## Outputs and ranking

- Yield metric: HWAH (harvested yield) for every ranking.
- Ensemble-mean runs: options (cultivar × planting date) ranked per point by HWAH;
  top 5 exported to CSV/NetCDF, top 8 to the dashboard.
- Member runs (`members_probabilistic.R`, `members_recommendations.R`), statistics
  over the 51 member yields of each option:
  - yield_max: highest mean (ties: higher P10)
  - careful: highest P10 (ties: higher mean)
  - expected_shortfall: highest mean of the worst 10% of members
  - safety_first: lowest P(yield < 0.5 × the point's best median yield)
- Water-use efficiency = HWAH / season precipitation (not / ET).
- Crop mask (`use_crop_mask`): mask sampled at each site point; a missing mask means
  no filtering.
