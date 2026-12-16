###############################################################################
# Ensemble-member route of run_dssat_pipeline.R (usecase key ensemble_members)
#
# agwise-data's forecast_to_dssat(ensemble = "members") writes the ensemble-
# mean files plus members/m<NN>/EXTE####/WHTE####.WTH. FILEX is built once
# from the staged (mean) files - planting dates are fixed before the season,
# so they don't depend on the member - then for each member its weather
# replaces the staged WTH files, DSSAT runs and the merged results are saved
# as result/DSSAT/AOI/members/<base>_m<NN>.RDS (column `member`). A member
# whose file exists is skipped, so an interrupted run resumes.
###############################################################################

### Member folders (m00, m01, ...) of one zone's export, optionally a subset
member_dirs <- function(complete_usecase, zone, products_dir) {
  src <- resolve_prestaged_dssat_source_dir(
    country_code = complete_usecase$country_code, zone = zone,
    season_year = complete_usecase$season_year,
    use_case_name = complete_usecase$dssat_source_use_case_name %||%
      complete_usecase$use_case_name,
    datasourcing_products_dir = products_dir)
  dirs <- sort(list.dirs(file.path(src, "members"), recursive = FALSE))
  if (length(dirs) == 0) {
    stop("No members/m<NN> folders in ", src, " - was it exported with ensemble = \"members\"?")
  }
  names(dirs) <- basename(dirs)
  if (!is.null(complete_usecase$members_subset)) {
    dirs <- dirs[sprintf("m%02d", as.integer(complete_usecase$members_subset))]
  }
  dirs
}

### Copy one member's WTH files over the staged ones of every variety
stage_member_weather <- function(complete_usecase, repo_root, member, products_dir) {
  needs_spinup <- identical(as.integer(complete_usecase$lead_months %||% 1L), 0L)
  for (zone in complete_usecase$zones) {
    src <- member_dirs(complete_usecase, zone, products_dir)[[member]]
    for (varietyid in complete_usecase$varietyids) {
      target_dir <- file.path(create_extdata_path(
        project_root = repo_root, country = complete_usecase$country_name,
        useCaseName = complete_usecase$use_case_name, Crop = complete_usecase$crop,
        varietyid = varietyid, AOI = complete_usecase$aoi), zone)
      # A stale OUT from the previous member must not survive a failed run
      unlink(Sys.glob(file.path(target_dir, "EXTE*", "EXTE*.OUT")))
      for (site in list.dirs(src, recursive = FALSE)) {
        to_dir <- file.path(target_dir, basename(site))
        if (!dir.exists(to_dir)) next
        file.copy(Sys.glob(file.path(site, "*.WTH")), to_dir, overwrite = TRUE)
      }
      if (needs_spinup) {
        spinup_window_start <- as.Date(sprintf(
          "%d-%02d-01", as.integer(complete_usecase$season_year),
          as.integer(complete_usecase$season_start_month))) %m-% months(1)
        prepend_spinup_weather(
          target_dir = target_dir,
          spinup_dir = resolve_spinup_source_dir(
            complete_usecase = complete_usecase, zone = zone, products_dir = products_dir,
            repo_root = repo_root, target_dir = target_dir),
          window_start = spinup_window_start)
      }
    }
  }
}

### Run DSSAT and merge once per member; returns all members bound together
run_members_dssat <- function(
    complete_usecase, repo_root, TRT,
    datasourcing_products_dir = Sys.getenv(
      "AGWISE_DATA_PRODUCTS_DIR",
      "~/agwise-datasourcing/dataops/datasourcing/Data/Global_GeoData/Processed/products")) {
  products_dir <- complete_usecase$dssat_source_products_dir %||% datasourcing_products_dir
  result_dir <- file.path(
    project_usecase_dir(repo_root, complete_usecase$country_name, complete_usecase$use_case_name),
    complete_usecase$crop, "result", "DSSAT", "AOI")
  members_dir <- file.path(result_dir, "members")
  dir.create(members_dir, recursive = TRUE, showWarnings = FALSE)
  base <- paste0(
    complete_usecase$soil_source, "_useCase_", complete_usecase$country_name,
    "_", complete_usecase$use_case_name, "_", complete_usecase$crop,
    "_AOI_season_", complete_usecase$season)

  members <- names(member_dirs(complete_usecase, complete_usecase$zones[[1]], products_dir))
  message("Ensemble members to run: ", length(members), " (", members[1], " - ", tail(members, 1), ")")
  for (member in members) {
    out_file <- file.path(members_dir, paste0(base, "_", member, ".RDS"))
    if (file.exists(out_file)) {
      message("Member ", member, " already done - skipped")
      next
    }
    t0 <- Sys.time()
    stage_member_weather(complete_usecase, repo_root, member, products_dir)
    for (varietyid in complete_usecase$varietyids) {
      for (zone in complete_usecase$zones) {
        msg <- dssat.exec(
          country = complete_usecase$country_name, useCaseName = complete_usecase$use_case_name,
          Crop = complete_usecase$crop, project_root = repo_root, AOI = complete_usecase$aoi,
          TRT = TRT, varietyid = varietyid, zone = zone)
        if (!is.null(msg)) {
          write_dssat_log(msg, file = paste0("dssat.exec_", member, ".log"), repo_root,
                          complete_usecase$country_name, complete_usecase$use_case_name,
                          complete_usecase$crop, append = TRUE)
        }
      }
    }
    if (exists("future::plan")) future::plan(future::sequential)
    res <- merge_DSSAT_output(
      complete_usecase = complete_usecase, country = complete_usecase$country_name,
      useCaseName = complete_usecase$use_case_name, Crop = complete_usecase$crop,
      project_root = repo_root, Soil_source = complete_usecase$soil_source,
      AOI = complete_usecase$aoi, season = complete_usecase$season,
      varietyids = complete_usecase$varietyids, zone_folder = TRUE, level2_folder = FALSE,
      save = FALSE)
    res$member <- member
    saveRDS(res, out_file)
    message(sprintf("Member %s: %d rows in %.1f min -> %s", member, nrow(res),
                    as.numeric(Sys.time() - t0, units = "mins"), out_file))
  }

  all_members <- dplyr::bind_rows(lapply(
    file.path(members_dir, paste0(base, "_", members, ".RDS")), readRDS))
  all_path <- file.path(members_dir, paste0(base, "_all_members.RDS"))
  saveRDS(all_members, all_path)
  message("All members: ", nrow(all_members), " rows -> ", all_path)
  invisible(all_members)
}
