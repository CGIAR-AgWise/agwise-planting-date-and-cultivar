###############################################################################
# Run texts shared by members_district_report.R and
# build_members_html_dashboard.R, read from the usecase config (with the store
# metadata as fallback), so the report and the dashboard describe a run alike.
###############################################################################

`%||%` <- function(a, b) if (is.null(a)) b else a

### Usecase config whose useCase_<country>_<use_case_name> and crop match
find_usecase_config <- function(repo_root, usecase, crop, path = NULL) {
  if (!is.null(path)) return(yaml::read_yaml(path))
  fs <- list.files(file.path(repo_root, "usecases"), "\\.ya?ml$", recursive = TRUE, full.names = TRUE)
  fs <- fs[!grepl("ipynb_checkpoints|legacy", fs)]
  for (f in fs[order(!grepl("/configs/", fs))]) {
    y <- tryCatch(yaml::read_yaml(f), error = function(e) NULL)
    if (is.list(y) && identical(paste0("useCase_", y$country_name, "_", y$use_case_name), usecase) &&
        identical(tolower(y$crop %||% ""), tolower(crop))) return(y)
  }
  warning("No config found for ", usecase, " / ", crop, " under usecases/; run texts taken from the store metadata")
  NULL
}

### "limited by water, soil nitrogen and soil phosphorus"
yields_limited_by <- function(cfg, meta = NULL) {
  if (is.null(cfg)) return(meta$nitrogen %||% "limited by water")
  fert <- isTRUE(cfg$fert_grid_search) || isTRUE(cfg$simple_fertilizer) || length(cfg$fert_N_rates) > 0
  lim <- c("water", if (isTRUE(cfg$simulate_N) || fert) "soil nitrogen", if (isTRUE(cfg$simulate_P)) "soil phosphorus")
  txt <- paste("limited by", if (length(lim) > 1) paste(paste(head(lim, -1), collapse = ", "), "and", tail(lim, 1)) else lim)
  if (fert) paste0(txt, "; with the run's fertilizer treatments") else txt
}

### Text after "This run:"
run_description <- function(cfg, meta = NULL) {
  cfg$run_description %||% sub("^[^(]*\\((.*)\\)\\s*$", "\\1", cfg$name %||% meta$description %||% "")
}

### Range of the per-zone wet-day thresholds, e.g. "0-3 mm"; NULL without one
wet_threshold_range <- function(meta) {
  wt <- meta$forecast$wet_threshold
  if (!is.list(wt)) return(NULL)
  r <- range(as.numeric(unlist(wt)))
  if (r[1] == r[2]) sprintf("%g mm", r[1]) else sprintf("%g-%g mm", r[1], r[2])
}

### Government onset band: only for runs whose dates are not the default onset rule
govt_band_relevant <- function(cfg) !identical(cfg$onset_rule %||% "", "agwise_default")

### Note on how dry spells were counted, when a wet-day threshold was applied
# "" when the run has no wet-day threshold
wet_threshold_sentence <- function(meta) {
  wt <- meta$forecast$wet_threshold
  if (!is.list(wt)) return("")
  r <- range(as.numeric(unlist(wt)))
  if (r[1] == r[2]) return(sprintf("Forecast days with less than %g mm of rain were set to 0 before bias correction.", r[1]))
  sprintf(paste("Forecast days with less rain than the region's wet-day threshold (%g to %g mm, depending on",
                "the region) were set to 0 before bias correction."), r[1], r[2])
}
dry_spell_threshold_note <- function(meta) {
  s <- wet_threshold_sentence(meta)
  if (!nzchar(s)) return("")
  paste("Counted after the wet-day threshold:", sub("^F", "f", s))
}

# Onset-based runs start every location on its own date, so district options
# are planting weeks after the local start of the rains, not calendar dates
weeks_after_onset <- function(meta) identical(meta$planting_dates$source, "onset rule")
