###############################################################################
# Script: DSSAT_expfile.R
# Purpose: Create DSSAT experimental files using planting-date schedule inputs.
#
# Introduction: 
# This script allows the creation of experimental files up to administrative level 2
# The file also allows to copy the CUL file from the landing folder in case there is a
# new variety or the parameters are modified from the released version of DSSAT
# Authors: Alvaro Carmona-Cabrero, Jemal S. Ahmed (jemal.ahmed@cgiar.org), P.Moreno, A. Sila, S. Mkuhlani, E.Bendito Garcia
# Institution: Alliance of Bioversity International and CIAT (CGIAR)
# Date: 2026-07-09
###############################################################################


#' Create one experimental file (repetitive function)
#' Copy the CUL, ECO and SPE files from the path.to.temdata (template files)
#'
#' @param i point/folder from a list
#' @param path.to.temdata directory with template CUL,weather and soil data in DSSAT format
#' @param filex_temp Name of the template experimental file in DSSAT format (FILEX)
#' @param path.to.extdata working directory to save the weather and soil data in DSSAT format
#' @param coords dataframe with the locations and metadata (created by the function dssat.expfile)
#' @param AOI TRUE for AOI runs; FALSE for trial sites
#' @param crop_code DSSAT crop code (e.g., "MZ")
#' @param plantingWindow number of weeks from base planting date (used only when RS schedule not provided)
#' @param number_years number of years to simulate (AOI only)
#' @param varietyid DSSAT cultivar id (INGENO)
#' @param zone admin level 1 name
#' @param level2 admin level 2 name (optional)
#' @param simple_fertilizer if TRUE, keep the FILEX template's preset fertilizer (not implemented yet)
#' @param fert_grid_search if TRUE, NPK rate factorial from NPK_ranges
#' @param fert_factorial_preset if TRUE, every treatment in template_df
#' @param geneticfiles prefix of CUL/ECO/SPE files to copy (e.g., "MZCER048")
#' @param index_soilwat initial soil water index (0 = WP, 1 = FC)
#' @param residue list of ICRT, ICRES, ICREN, ICREP, ICRIP, ICRID; NULL keeps the template's
#' @param plant_population plants m-2 (PPOP = PPOE); NULL keeps the template's
#' @param mineral_n list of no3_frac, nh4_frac (fractions of SLNI); NULL gives 3 / 0.6 ppm
#' @param wsta_prefix weather station prefix
#' @param plant_dates OPTIONAL Date vector of planting dates (RS-driven). If provided, overrides weekly plantingWindow.
#' @return invisibly, the path to the written FILEX
create_filex <- function(i, path.to.temdata, filex_temp, path.to.extdata, coords,
                         AOI = TRUE, crop_code, plantingWindow = 1,
                         varietyid, zone, level2 = NA, simple_fertilizer = FALSE,
                         fert_factorial_preset = FALSE, fert_grid_search = FALSE,
                         NPK_ranges = NULL, geneticfiles, dssat_model = NULL,
                         index_soilwat = 1, residue = NULL, mineral_n = NULL,
                         plant_population = NULL,
                         simulate_P = FALSE, simulate_K = FALSE, simulate_N = FALSE,
                         soil_source = "ISRIC", soil_p_raster = NULL,
                         wsta_prefix = "WHTE", template_df = NULL,
                         plant_dates = NULL) {
  
  if (is.null(plant_dates) && !is.null(coords)) {
    plant_dates <- coords$planting_dates[[i]]
  } else if (is.null(plant_dates) && is.null(coords)) {
    exte_id <- paste0(
      "EXTE",
      formatC(as.integer(i), width = 4, flag = "0")
    )
    
    path_pdates <- file.path(path.to.extdata, zone, exte_id, "onset_planting_dates.RDS")

    plant_dates <- readRDS(path_pdates)
    # drop the onset rule/tier attributes; FILEX only needs the dates
    attributes(plant_dates) <- list(class = "Date")
  }
  
  if (is.null(plant_dates)) {
    stop(paste("plant_dates is NULL for i =", i))
  }
  
  # Working path (each point)
  working_path <- create_dssat_working_path(
    path.to.extdata = path.to.extdata, i = i, zone = zone, level2 = level2)
  
  # Switch to working path for write/read ops
  setwd(working_path)
  
  number_years <- get_number_years_from_WTH_file(
    working_path = working_path, i = i)
  max_weather_date <- get_max_wth_date(
    working_path = working_path, i = i)
  min_weather_date <- get_min_wth_date(
    working_path = working_path, i = i)
  if (min(as.Date(plant_dates)) %m-% months(1) < min_weather_date) {
    message(sprintf(
      "EXTE%04d: simulation start clamped to first weather date %s (shorter spin-up)",
      as.integer(i), min_weather_date))
  }

  file_x <- DSSAT::read_filex(file.path(path.to.temdata, filex_temp))
  
  # Copy genetic files (from template dir into working path)
  gen_parameters <- list.files(path = path.to.temdata, pattern = geneticfiles, full.names = TRUE)
  file.copy(gen_parameters, working_path, overwrite = TRUE)
  
  # No id_soil filter: every per-site SOIL.SOL (whether written by this
  # pipeline's own readGeo_CM_zone.R, which uses a TRAN##### PEDON id, or
  # imported pre-staged from another pipeline, e.g. agwise-datasourcing's
  # P######## convention) contains exactly one profile, so reading without
  # filtering by id works for either naming convention.
  ex_profile <- DSSAT::read_sol("SOIL.SOL")
  
  gen_df <- get_filex_general(ex_profile, file_x)
  file_x$GENERAL <- gen_df
  
  ### Common FILEX edits
  fields_df <- get_filex_fields(ex_profile, file_x, i, wsta_prefix)
  file_x$FIELDS <- fields_df
  
  cultivars_df <- get_filex_cultivars(
    file_x, crop_code, varietyid, path.to.temdata, geneticfiles)
  file_x$CULTIVARS <- cultivars_df
  
  # One IC for each planting date
  ic_df <- get_filex_initial_conditions(ex_profile, crop_code, plant_dates, file_x,
                                        index_soilwat = index_soilwat, residue = residue,
                                        mineral_n = mineral_n)
  ic_df$ICDAT <- clamp_to_weather_start(ic_df$ICDAT, min_weather_date)
  file_x$`INITIAL CONDITIONS` <- ic_df
  
  pd_df <- get_filex_plantdetails(file_x, plant_dates, plant_population)
  file_x$`PLANTING DETAILS` <- pd_df
  
  hd_df <- get_filex_harvestdetails(file_x, plant_dates, max_weather_date = max_weather_date)
  file_x$`HARVEST DETAILS` <- hd_df
  
  fert_list <- create_fertilizer_flags(
    NPK_ranges = NPK_ranges, template_df = template_df,
    simulate_P = simulate_P, simulate_K = simulate_K, simulate_N = simulate_N)
  
  sc_df <- get_filex_simulationcontrols(file_x, plant_dates, number_years, fert_list)
  # SMODEL selects which crop routine DSCSM048 runs; the template's own value
  # (from PDVAR.MZX) is Maize-specific and must be overridden per crop, or a
  # Wheat/Potato run would silently execute the wrong crop physics. Prefer the
  # usecase-level dssat_model (matches this DSSAT install's SIMULATION.CDE,
  # which doesn't always agree with the genetic-file naming convention - e.g.
  # Wheat's files are WHCER048.* but this install's registered model is
  # CSCER048); fall back to the geneticfiles-style code if not supplied.
  sc_df$SMODEL <- if (!is.null(dssat_model)) dssat_model else paste0(crop_code, get_DSSAT_crop_submodel(crop_code))
  sc_df$SDATE <- clamp_to_weather_start(sc_df$SDATE, min_weather_date)
  file_x$`SIMULATION CONTROLS` <- sc_df
  
  # Site coords from SOIL.SOL - coords is NULL on the forecast path
  fi_df <- get_filex_fertilizersinorganic(
    file_x, plant_dates, template_df, NPK_ranges = NPK_ranges,
    longitude = ex_profile$LONG, latitude = ex_profile$LAT, varietyid, fert_list)
  file_x$`FERTILIZERS (INORGANIC)` <- fi_df
  # The template has no fertilizer section; place it where DSSAT expects it
  if (!is.null(fi_df)) {
    nms <- names(file_x)
    nms <- append(nms[nms != "FERTILIZERS (INORGANIC)"], "FERTILIZERS (INORGANIC)",
                  after = which(nms == "PLANTING DETAILS"))
    file_x <- file_x[nms]
  }
  
  treatments_df <- get_filex_treatments(file_x, fert_list)

  # Fertilizer and P runs need soil P; datasourcing SOIL.SOL files have none,
  # so add it through the FILEX soil analysis from the matching soil source
  fert_mode <- simple_fertilizer || fert_grid_search || fert_factorial_preset
  soil_has_p <- !is.null(ex_profile$SLPX) && any(unlist(ex_profile$SLPX) > 0, na.rm = TRUE)
  if ((fert_mode || simulate_P) && !soil_has_p) {
    if (soil_source != "ISRIC") {
      stop("Soil P for fertilizer runs is only implemented for ISRIC soils, got: ", soil_source)
    }
    slb <- sort(ex_profile$SLB[[1]])
    olsen_p <- get_isric_olsen_p(ex_profile$LONG, ex_profile$LAT, slb, soil_p_raster)
    sa_df <- get_filex_soil_analysis(
      slb, olsen_p, max(min(as.Date(plant_dates)) %m-% months(1), min_weather_date))
    nms <- names(file_x)
    file_x$`SOIL ANALYSIS` <- sa_df
    file_x <- file_x[append(nms, "SOIL ANALYSIS", after = which(nms == "FIELDS"))]
    treatments_df$SA <- 1
  }
  file_x$`TREATMENTS                        -------------FACTOR LEVELS------------` <- treatments_df
  
  DSSAT::write_filex(
    file_x, paste0('EXTE', formatC(width = 4, as.integer((i)), flag = "0"),
                   '.', crop_code, 'X'))
}

#' Create multiple experimental files
#'
#' @param rs_schedule_df OPTIONAL data.frame with columns:
#'   longitude, latitude, lon_r, lat_r, planting_dates(list of Dates), startingDate(Date), harvestDate(Date)
dssat.expfile <- function(
    complete_usecase, project_root, Planting_month_date = NULL,
    Harvest_month_date = NULL, varietyid, zone,
    index_soilwat = 1, create_RS_schedule = F) {

  # Usecase value (0 = wilting point, 1 = field capacity) wins over the default
  if (!is.null(complete_usecase$index_soilwat)) index_soilwat <- complete_usecase$index_soilwat

  Forecast <- complete_usecase$forecast
  country_code <- complete_usecase$country_code
  season <- complete_usecase$season
  country <- complete_usecase$country_name
  level2 <- complete_usecase$level2
  AOI <- complete_usecase$aoi
  useCaseName <- complete_usecase$use_case_name
  Crop <- complete_usecase$crop
  Depth <- complete_usecase$soil_depths
  fc_month <- complete_usecase$season_start_month
  fc_year <- complete_usecase$season_year
  pathIn_zone <- complete_usecase$path_in_zone
  geneticfiles <- complete_usecase$geneticfiles
  dssat_model <- complete_usecase$dssat_model
  filex_temp <- complete_usecase$filex_temp
  ID <- complete_usecase$id
  plantingWindow <- complete_usecase$planting_window
  Soil_source <- complete_usecase$soil_source
  simple_fertilizer <- isTRUE(complete_usecase$simple_fertilizer)
  fert_grid_search <- isTRUE(complete_usecase$fert_grid_search)
  fert_factorial_preset <- isTRUE(complete_usecase$fert_factorial_preset)
  NPK_ranges <- if (fert_grid_search) complete_usecase$NPK_ranges else NULL
  template_df <- if (fert_factorial_preset) complete_usecase$fert_treatments_df else NULL
  simulate_P <- isTRUE(complete_usecase$simulate_P)
  simulate_K <- isTRUE(complete_usecase$simulate_K)
  simulate_N <- isTRUE(complete_usecase$simulate_N)
  soil_p_raster <- complete_usecase$soil_p_raster
  residue <- list(
    ICRT  = complete_usecase$ic_root_kg_ha,
    ICRES = complete_usecase$ic_residue_kg_ha,
    ICREN = complete_usecase$ic_residue_n_pct,
    ICREP = complete_usecase$ic_residue_p_pct,
    ICRIP = complete_usecase$ic_residue_incorp_pct,
    ICRID = complete_usecase$ic_residue_incorp_cm
  )
  plant_population <- complete_usecase$plant_population
  mineral_n <- list(
    no3_frac = complete_usecase$ic_no3_frac,
    nh4_frac = complete_usecase$ic_nh4_frac
  )
  
  message("Creating DSSAT exp file for variety: ", varietyid, ", zone: ", zone)
  
  # Populate RS planting dates schedule depending on Forecast or not
  # if(create_RS_schedule) {
  #   if (Forecast) {
  #     rs_schedule_df <- create_rs_schedule(
  #       template_df = template_df, fc_year = fc_year)
  #     template_df <- template_df %>% select(-c(q25, q50, q75))
  #   } else if (!Forecast) {
  #     rs_schedule_df <- create_rs_schedule(template_df = template_df)
  #     template_df <- template_df %>% select(-c(q25, q50, q75))
  #   } 
  # } else if (Forecast) {
  #   # Stack planting dates
  #   base_dir <- file.path(
  #     project_root, paste0("data/usecases/useCase_", country, "_", useCaseName), Crop,
  #     "transform/DSSAT/AOI")
  #   
  #   rs_schedule_df <- combine_planting_dates_list(base_dir)
  #   
  #   message("Using season onset to define planting dates.")
  #   
  #   AOI_GPS <- readRDS("~/Alvaro_repos/agwise-planting-date-and-cultivar/data/countries/RWA/AOI_GPS.RDS")
  #   
  #   
  # }
  # 
  # if (AOI) {
  #   if(is.null(rs_schedule_df$planting_dates)) {
  #     stop("Currently, the workflow only works if RS planting dates are provided.")
  #   }
  #   coords <- get_zone_coords_pdates(
  #     country, useCaseName, Crop, zone, Soil_source, rs_schedule_df,
  #     project_root)
  # 
  # } else {
  #   GPS_fieldData <- readRDS(file.path(
  #     project_usecase_dir(project_root, country, useCaseName),
  #     Crop, "result", "compiled_fieldData.RDS"))
  #   countryCoord <- unique(GPS_fieldData[, c("lon", "lat", "plantingDate", "harvestDate")])
  #   countryCoord <- countryCoord[complete.cases(countryCoord), ]
  #   countryCoord$startingDate <- as.Date(countryCoord$plantingDate, "%Y-%m-%d") %m-% months(1)
  #   names(countryCoord) <- c("longitude", "latitude", "plantingDate", "harvestDate","startingDate")
  #   ground <- countryCoord
  # }
  # 
  number_years <- NULL
  
  # Get path to EXT data and create if missing
  path.to.extdata <- create_extdata_path(
    project_root = project_root, country = country, useCaseName = useCaseName,
    Crop = Crop, varietyid = varietyid, AOI = AOI)
  
  # Get path to Landing data and create if missing
  path.to.temdata <- check_dssat_temdata_path(project_root = project_root)
  
  # Get DSSAT crop code
  crop_code <- get_DSSAT_crop_code(Crop)
  
  # ---- parallel over points ----
  # setwd(path.to.extdata)
  # log_file <- file.path(path.to.extdata,"progress_log_exp.txt")
  # if (file.exists(log_file)) file.remove(log_file)
  
  # Location indices
  if (Forecast && !create_RS_schedule && !exists("rs_schedule_df")) {
    base_dir <- file.path(
      project_root, 
      paste0("data/usecases/useCase_", country, "_", useCaseName), 
      Crop, 
      "transform/DSSAT/AOI"
    )
    
    indices <- list_exte_indices(base_dir, varietyid = varietyid, zone = zone)
    n_indices <- length(indices)
    coords <- NULL
    
  } else if (exists("rs_schedule_df")) {
    indices <- seq_len(nrow(coords))
    n_indices <- length(indices)
  }

  # Skip sites whose FILEX already exists - lets an interrupted run resume
  # mid-zone instead of redoing every already-finished site. Path built the
  # same way create_filex() itself writes its output, so the check and the
  # actual write target never drift apart. file.exists() is vectorized (one
  # batched stat() pass), fast even for a zone with thousands of sites.
  if (isTRUE(complete_usecase$reuse_existing_filex)) {
    filex_paths <- vapply(indices, function(i) {
      file.path(
        create_dssat_working_path(
          path.to.extdata = path.to.extdata, i = i, zone = zone, level2 = level2),
        paste0('EXTE', formatC(width = 4, as.integer(i), flag = "0"), '.', crop_code, 'X'))
    }, character(1))
    already_done <- file.exists(filex_paths)
    if (any(already_done)) {
      message(
        sum(already_done), " of ", length(indices),
        " FILEX already exist for variety ", varietyid, ", zone: ", zone,
        " - reusing them.")
    }
    indices <- indices[!already_done]
    if (length(indices) == 0) {
      message(
        "All FILEX already exist for variety ", varietyid, ", zone: ", zone,
        " - nothing to do.")
      return(invisible(NULL))
    }
  }


  # 5 GB/worker was a generic guess, not measured for this step specifically.
  # Directly observed FILEX-creation workers (Zambia "full" Maize run,
  # 2026-08-10) sat consistently at ~380-440 MB RSS - create_filex() just
  # reads small per-site SOIL.SOL/WTH text files and manipulates small
  # data.frames, nowhere near 5 GB. 1 GB/worker keeps a 2x+ safety margin
  # over the observed peak while letting plan_multisession() size the pool
  # from the real ~24 GB memory budget instead of artificially capping it at
  # 4 workers on memory alone. In practice this pod's CPU allocation (not
  # memory) ends up the binding constraint - parallelly::availableCores()
  # is cgroup-CPU-quota-aware and reports far fewer usable cores than the
  # host's raw nproc (40) - landing at 7 workers instead of 4, not the ~24
  # memory alone would allow.
  plan_multisession(per_worker_gb = 1)

  messages_list <- future_lapply(
    indices, 
    function(i) {
      start_msg <- paste(
        "Start experiment:", i, "of", length(indices), "variety", varietyid
      )

    # indices now comes from list_exte_indices() (common_helpers.R), the
    # real on-disk EXTE#### ids - a source export with non-contiguous
    # numbering (agwise-datasourcing skips sites with no valid weather data
    # at generation time) is handled by simply never visiting the missing
    # id, rather than fabricating a placeholder for it. This tryCatch is
    # defense-in-depth for any other per-site failure (e.g. a genuinely
    # corrupt staged file) - one bad site must not take down every other
    # site in this future_lapply batch, since future cancels the whole call
    # on one worker's uncaught error.
    site_result <- tryCatch({
      create_filex(
        i = i,
        path.to.temdata = path.to.temdata,
        filex_temp = filex_temp,
        path.to.extdata = path.to.extdata,
        coords = coords,
        AOI = AOI,
        crop_code = crop_code,
        plantingWindow = plantingWindow,
        varietyid = varietyid,
        zone = zone,
        level2 = level2,
        simple_fertilizer = simple_fertilizer,
        fert_factorial_preset = fert_factorial_preset,
        fert_grid_search = fert_grid_search,
        NPK_ranges = NPK_ranges,
        geneticfiles = geneticfiles,
        dssat_model = dssat_model,
        index_soilwat = index_soilwat,
        residue = residue,
        mineral_n = mineral_n,
        plant_population = plant_population,
        simulate_P = simulate_P,
        simulate_K = simulate_K,
        simulate_N = simulate_N,
        soil_source = Soil_source,
        soil_p_raster = soil_p_raster,
        template_df = template_df,
        plant_dates = coords$planting_dates[[i]]  # <<< RS-driven vector of Dates (4 per coordinate)
      )
      paste(
        "Finished experiment:", i, "of", length(indices), "variety", varietyid
      )
    }, error = function(e) {
      paste(
        "Skipped experiment:", i, "of", length(indices), "variety", varietyid,
        "- error:", conditionMessage(e)
      )
    })

    c(start_msg, site_result)
    },
    
    future.packages = packages_required,
    future.seed = TRUE
  )

  # Expected-vs-actual visibility: without this, a high per-site failure
  # rate (e.g. missing weather/soil data upstream) sits unnoticed inside a
  # wall of per-site log lines. message()d live (not just returned/logged)
  # so it's visible even on a run that's later interrupted.
  n_finished <- sum(grepl("^Finished experiment:", unlist(messages_list)))
  n_skipped <- sum(grepl("^Skipped experiment:", unlist(messages_list)))
  summary_msg <- sprintf(
    "Zone %s (variety %s) FILEX summary: %d expected, %d finished, %d skipped",
    zone, varietyid, length(indices), n_finished, n_skipped)
  message(summary_msg)

  c(unlist(messages_list), summary_msg)
}
