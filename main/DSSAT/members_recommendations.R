###############################################################################
# Recommendation dataset of an ensemble-member run (usecase key
# ensemble_members), for four farmer strategies over the member yields of each
# option (cultivar x planting date):
#   yield_max:          highest mean (ties: higher P10)
#   careful:            highest 10th percentile, P10 (ties: higher mean)
#   expected_shortfall: highest mean of the worst 10% of members (ties: mean)
#   safety_first:       lowest chance of a poor season, yield below
#                       shortfall_fraction x the point's best median yield
#                       (p_shortfall; ties: higher mean)
# Every option at every point is ranked for each, so lower ranks stay
# available as alternatives. Statistics come from member_option_stats()
# (members_probabilistic.R), so the numbers match the probabilistic outputs.
#
# Output: result/DSSAT/AOI/members/recommendations/
#   options.parquet          point x option: member statistics + both ranks
#   recommendations.parquet  point: rank-1 option for each farmer type
#   member_yields.parquet    point x option x member yield (for drill-downs)
#   metadata.json, README.md
#
# Usage (standalone, after a members run):
#   Rscript main/DSSAT/members_recommendations.R usecases/configs/MWI/<config>.yml
###############################################################################

FARMER_TYPES <- c(yield_max = "Yield-maximising (best average)",
                  careful = "Careful (best bad season, P10)",
                  expected_shortfall = "Expected shortfall (best mean of the worst 10%)",
                  safety_first = "Safety-first (lowest chance of a poor season)")

### Mean yield of the worst 10% of members per option
member_expected_shortfall <- function(all_members, frac = 0.1) {
  all_members %>%
    dplyr::mutate(week = TRNO - 1L) %>%
    dplyr::group_by(zone, XLAT, LONG, Cultivar, week) %>%
    dplyr::summarise(es10 = mean(sort(HWAH)[seq_len(ceiling(frac * dplyr::n()))]), .groups = "drop")
}

### Rank every option within its point for every farmer strategy
rank_member_options <- function(stats) {
  stats %>%
    dplyr::group_by(zone, XLAT, LONG) %>%
    dplyr::mutate(
      rank_yield_max = order(order(-mean, -p10)),
      rank_careful = order(order(-p10, -mean)),
      rank_expected_shortfall = order(order(-es10, -mean)),
      rank_safety_first = order(order(p_shortfall, -mean))) %>%
    dplyr::ungroup()
}

### One row per point: the rank-1 option of each farmer type side by side
member_recommendations <- function(options) {
  pick <- function(col, prefix) {
    options %>%
      dplyr::filter(.data[[col]] == 1L) %>%
      dplyr::select(zone, XLAT, LONG, in_crop_mask, Cultivar, week, PDAT, mean, p10, es10, median,
                    p90, p_best, p_shortfall, p_unfinished) %>%
      dplyr::rename_with(~ paste0(prefix, "_", .x),
                         -c(zone, XLAT, LONG, in_crop_mask))
  }
  keys <- c("zone", "XLAT", "LONG", "in_crop_mask")
  pick("rank_yield_max", "ym") %>%
    dplyr::inner_join(pick("rank_careful", "cf"), by = keys) %>%
    dplyr::inner_join(pick("rank_expected_shortfall", "es"), by = keys) %>%
    dplyr::inner_join(pick("rank_safety_first", "sf"), by = keys) %>%
    dplyr::mutate(
      same_choice = ym_Cultivar == cf_Cultivar & ym_week == cf_week,
      mean_given_up = ym_mean - cf_mean, p10_gained = cf_p10 - ym_p10)
}

### Cultivar lines actually run, read from the CUL copied into a site folder
member_cultivar_lines <- function(repo_root, complete_usecase) {
  aoi <- file.path(project_usecase_dir(repo_root, complete_usecase$country_name,
                                       complete_usecase$use_case_name),
                   complete_usecase$crop, "transform", "DSSAT", "AOI")
  lapply(complete_usecase$varietyids, function(v) {
    site <- Sys.glob(file.path(aoi, v, "*", "EXTE*"))[1]
    cul_file <- Sys.glob(file.path(site, "*.CUL"))[1]
    if (is.na(cul_file)) return(list(variety_id = v, cul_line = NA))
    cul <- readLines(cul_file, warn = FALSE)
    list(variety_id = v, cul_file = basename(cul_file),
         cul_line = cul[grepl(sprintf("^%s ", v), cul)][1],
         cul_md5 = unname(tools::md5sum(cul_file)))
  })
}

write_members_recommendations <- function(
    complete_usecase, repo_root, all_members, shortfall_fraction = 0.5) {
  out_dir <- file.path(
    project_usecase_dir(repo_root, complete_usecase$country_name, complete_usecase$use_case_name),
    complete_usecase$crop, "result", "DSSAT", "AOI", "members", "recommendations")
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

  stats <- member_option_stats(all_members, shortfall_fraction)
  mask_file <- find_crop_mask_file(complete_usecase$crop, file.path(repo_root, "Landing", "crop_masks"),
                                   must_exist = FALSE, country = complete_usecase$country_name)
  pts <- dplyr::distinct(stats, XLAT, LONG)
  pts$in_crop_mask <- if (is.na(mask_file)) TRUE else
    !is.na(terra::extract(terra::rast(mask_file), pts[, c("LONG", "XLAT")])[[2]])
  options <- stats %>%
    dplyr::left_join(member_expected_shortfall(all_members), by = c("zone", "XLAT", "LONG", "Cultivar", "week")) %>%
    dplyr::left_join(pts, by = c("XLAT", "LONG")) %>%
    rank_member_options() %>%
    dplyr::mutate(PDAT = as.Date(PDAT))
  recs <- member_recommendations(options)
  yields <- all_members %>%
    dplyr::transmute(zone, XLAT, LONG, Cultivar, week = TRNO - 1L, member,
                     HWAH, matured = !is.na(MDAT))

  arrow::write_parquet(options, file.path(out_dir, "options.parquet"))
  arrow::write_parquet(recs, file.path(out_dir, "recommendations.parquet"))
  arrow::write_parquet(yields, file.path(out_dir, "member_yields.parquet"))

  members <- sort(unique(all_members$member))
  meta <- list(
    usecase = paste0("useCase_", complete_usecase$country_name, "_", complete_usecase$use_case_name),
    description = complete_usecase$name, run_description = complete_usecase$run_description,
    country = complete_usecase$country_name,
    crop = complete_usecase$crop,
    created_utc = format(Sys.time(), tz = "UTC", "%Y-%m-%dT%H:%M:%SZ"),
    git_commit = tryCatch(system2("git", c("-C", repo_root, "rev-parse", "HEAD"), stdout = TRUE),
                          error = function(e) NA),
    forecast = list(season_year = complete_usecase$season_year,
                    season_start_month = complete_usecase$season_start_month,
                    lead_months = complete_usecase$lead_months,
                    bias_correction_obs_window = complete_usecase$bc_obs_window %||% "calendar",
                    wet_threshold = if (is.null(complete_usecase$bc_wet_threshold)) "none" else
                      as.list(wet_threshold_table(complete_usecase$bc_wet_threshold)),
                    members = members, n_members = length(members)),
    planting_dates = list(
      source = if (!is.null(complete_usecase$planting_dates_file))
        sprintf("%s (column %s)", complete_usecase$planting_dates_file, complete_usecase$planting_dates_column)
      else "onset rule",
      n_dates = length(unique(options$week)), spacing_days = 7),
    initial_soil_water_index = complete_usecase$index_soilwat,
    nitrogen = nitrogen_note(complete_usecase),
    cultivars = member_cultivar_lines(repo_root, complete_usecase),
    farmer_types = list(
      yield_max = "highest mean yield over members (ties: higher P10)",
      careful = "highest 10th-percentile yield over members (ties: higher mean)",
      expected_shortfall = "highest mean yield of the worst 10% of members (ties: higher mean)",
      safety_first = sprintf("lowest share of members below %.0f%% of the point's best median yield (ties: higher mean)",
                             100 * shortfall_fraction)),
    shortfall = sprintf("p_shortfall: share of members with yield below %.0f%% of the point's best median yield",
                        100 * shortfall_fraction),
    n_points = nrow(pts), n_points_crop_mask = sum(pts$in_crop_mask),
    crop_mask = if (is.na(mask_file)) "none available (all points kept)" else basename(mask_file))
  jsonlite::write_json(meta, file.path(out_dir, "metadata.json"),
                       auto_unbox = TRUE, pretty = TRUE, null = "null")
  writeLines(members_recommendations_readme(meta), file.path(out_dir, "README.md"))
  message("Member recommendations written to: ", out_dir, " (", nrow(recs), " points, ",
          sum(!recs$same_choice), " where the two farmer types differ)")
  invisible(out_dir)
}

### How nitrogen was treated, for metadata and READMEs
nitrogen_note <- function(complete_usecase) {
  fert <- any(vapply(c("simple_fertilizer", "fert_grid_search", "fert_factorial_preset"),
                     function(m) isTRUE(complete_usecase[[m]]), logical(1)))
  if (fert) "nitrogen simulated with the usecase's fertilizer treatments"
  else if (isTRUE(complete_usecase$simulate_N) && isTRUE(complete_usecase$simulate_P))
    "limited by water, soil N and soil P (N and P balances on, no fertilizer)"
  else if (isTRUE(complete_usecase$simulate_N)) "nitrogen-limited, soil N only (N balance on, no fertilizer)"
  else "water-limited (nitrogen not limiting)"
}

members_recommendations_readme <- function(meta) {
  c(paste0("# Recommendations from forecast members: ", meta$usecase), "",
    meta$description, "",
    sprintf("%d members, %d points (%d in the crop mask), %d planting dates. Built %s.",
            meta$forecast$n_members, meta$n_points, meta$n_points_crop_mask,
            meta$planting_dates$n_dates, meta$created_utc), "",
    "Four farmer strategies, each with every option (cultivar x planting date) ranked at every point:",
    "- **Yield-maximising**: highest mean yield over members (`rank_yield_max`).",
    "- **Careful**: highest 10th-percentile yield, the yield beaten in 9 of 10 members (`rank_careful`).",
    "- **Expected shortfall**: highest mean yield of the worst 10% of members (`rank_expected_shortfall`, `es10`).",
    "- **Safety-first**: lowest chance of a poor season, yield below 50% of the point's best median yield",
    "  (`rank_safety_first`, `p_shortfall`). Ties go to the higher mean.", "",
    "## Files", "",
    "| file | rows | columns |", "|---|---|---|",
    "| `options.parquet` | point x option | zone, XLAT, LONG, Cultivar, week (0 = first date), PDAT, n_members, mean, median, p10, p90, es10 (kg/ha), p_unfinished, p_best (share of members where the option is the point's best), shortfall_kg_ha, p_shortfall, in_crop_mask, rank_yield_max, rank_careful, rank_expected_shortfall, rank_safety_first |",
    "| `recommendations.parquet` | point | rank-1 option of each strategy: `ym_*` yield-maximising, `cf_*` careful, `es_*` expected shortfall, `sf_*` safety-first (Cultivar, week, PDAT, mean, p10, es10, median, p90, p_best, p_shortfall, p_unfinished); same_choice (ym vs cf); mean_given_up = ym_mean - cf_mean; p10_gained = cf_p10 - ym_p10 |",
    "| `member_yields.parquet` | point x option x member | zone, XLAT, LONG, Cultivar, week, member, HWAH, matured |",
    "| `metadata.json` | | forecast, members, planting-date source, initial soil water, cultivar lines run (with md5), definitions |", "",
    "Coordinates are the simulated DSSAT points (XLAT/LONG).",
    "",
    "## Limits", "",
    "- Members carry realistic weather sequences but little information on *when* dry spells fall,",
    "  except a modest signal in El Nino seasons; long dry spells (>= 10 days) are under-represented.",
    paste0("- Yields: ", meta$nitrogen, "."))
}

### Standalone: build from a finished members run
if (sys.nframe() == 0) {
  suppressPackageStartupMessages({ library(dplyr) })
  args <- commandArgs(trailingOnly = TRUE)
  if (length(args) < 1) stop("Usage: Rscript main/DSSAT/members_recommendations.R <usecase config.yml>")
  repo_root <- normalizePath(".")
  source("usecases/00_usecase_helpers.R")
  source("main/DSSAT/00_load_packages.R")
  source("main/DSSAT/common_helpers.R")
  source("main/DSSAT/helpers_DSSAT_expfile.R")
  source("main/DSSAT/run_dssat_pipeline.R")
  source("main/DSSAT/get_pdate_cultivar_recommendation.R")
  source("main/DSSAT/members_probabilistic.R")
  source("main/DSSAT/run_datasourcing_export.R")
  complete_usecase <- load_dssat_defaults(read_usecase_yaml(args[1]), repo_root)
  members_dir <- file.path(
    project_usecase_dir(repo_root, complete_usecase$country_name, complete_usecase$use_case_name),
    complete_usecase$crop, "result", "DSSAT", "AOI", "members")
  all_file <- Sys.glob(file.path(members_dir, "*_all_members.RDS"))[1]
  if (is.na(all_file)) stop("No *_all_members.RDS in ", members_dir)
  write_members_recommendations(complete_usecase, repo_root, readRDS(all_file))
}
