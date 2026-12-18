###############################################################################
# Script: helpers_DSSAT_expfile.R
# Purpose: Helper functions for creating DSSAT experimental files.
#
# Authors: Alvaro Carmona-Cabrero, Jemal S. Ahmed (jemal.ahmed@cgiar.org)
# Institution: Alliance of Bioversity International and CIAT (CGIAR)
# Date: 2026-07-09
###############################################################################


select <- dplyr::select
mutate <- dplyr::mutate
rename <- dplyr::rename

################################################################################
# Helper functions
################################################################################
create_rs_schedule <- function(template_df, fc_year = NA) {
  if (!is.na(fc_year)) {
    rs_schedule_df <- template_df %>%
      {
        nm <- names(.)
        if ("lon" %in% nm)  rename(., longitude = lon) else .
      } %>%
      {
        nm <- names(.)
        if ("lat" %in% nm)  rename(., latitude  = lat) else .
      } %>%
      dplyr::select(longitude, latitude, q25, q50, q75) %>%
      mutate(
        longitude = as.numeric(longitude),
        latitude  = as.numeric(latitude)
      ) %>%
      fill(q25, q50, q75, .direction = "downup") %>%
      mutate(
        q25_date = doy_to_date(q25, year = fc_year),
        q75_date = doy_to_date(q75, year = fc_year)
      ) %>%
      rowwise() %>%
      mutate(
        planting_dates = list(seq(q25_date, q75_date, length.out = 4)),
        startingDate   = min(planting_dates) %m-% months(1),
        harvestDate    = max(planting_dates) %m+% months(8)
      ) %>%
      ungroup() %>%
      mutate(
        lon_r = round(longitude, 3),
        lat_r = round(latitude, 3)
      ) %>%
      dplyr::select(-c(q25, q50, q75, q25_date, q75_date))
  } else if (is.na(fc_year)) {
    rs_schedule_df <- template_df %>%
      {
        nm <- names(.)
        if ("lon" %in% nm)  rename(., longitude = lon) else .
      } %>%
      {
        nm <- names(.)
        if ("lat" %in% nm)  rename(., latitude  = lat) else .
      } %>%
      dplyr::select(longitude, latitude, q25, q50, q75) %>%
      mutate(
        longitude = as.numeric(longitude),
        latitude  = as.numeric(latitude)
      ) %>%
      fill(q25, q50, q75, .direction = "downup") %>%
      mutate(
        q25_date = doy_to_date(q25),
        q75_date = doy_to_date(q75)
      ) %>%
      rowwise() %>%
      mutate(
        planting_dates = list(seq(q25_date, q75_date, length.out = 4)),
        startingDate   = min(planting_dates) %m-% months(1),
        harvestDate    = max(planting_dates) %m+% months(8)
      ) %>%
      ungroup() %>%
      mutate(
        lon_r = round(longitude, 3),
        lat_r = round(latitude, 3)
      ) %>%
      dplyr::select(-c(q25, q50, q75, q25_date, q75_date))
  }
  
  return(rs_schedule_df)
}


# DOY -> Date (year is arbitrary; DSSAT uses mm-dd derived from these Dates)
doy_to_date <- function(x, year = 2001L) {
  x <- suppressWarnings(as.integer(x))
  as.Date(x - 1L, origin = paste0(year, "-01-01"))
}


# Approach 2: Fertilizer (from preset grid) x RS plant dates (from template) 
# grid factorial
create_grid_factorial_design <- function(
    file_x, ex_profile, template_df, NPK_ranges, plant_dates, FMCD = "FE027", 
    FACD = "AP004", FDEP = 5, F.dap = 42, FAMC = -99, FAMO = -99, FOCD = -99) {
  
  fert_x <- dplyr::slice(file_x$`FERTILIZERS (INORGANIC)`, 0)
  
  fert_factorial_df <- expand.grid(
    FAMN = NPK_ranges$N,
    FAMP = NPK_ranges$P,
    FAMK = NPK_ranges$K
  ) %>%
    mutate(FMCD = FMCD,
           FACD = FACD,
           FDEP = FDEP,
           FAMC = FAMC,
           FAMO = FAMO,
           FOCD = FOCD,
           FERNAME = paste0(FAMN, "N.", FAMP, "P.", FAMK, "K"),
           F = NA,
           FDATE = NA) %>%
    dplyr::select(all_of(colnames(fert_x)))
  
  template_df <- template_df %>%
    dplyr::filter(lat == ex_profile$LAT & lon == ex_profile$LON)
  
  split_app <- unique(template_df$split_application)
  
  file_x$CULTIVARS$CNAME <- unique(template_df$CNAME)
  
  template_df <- template_df %>%
    dplyr::select(-c(CNAME, INGENO))  # Remove non-DSSAT columns
  
  # Populate fertilizer levels
  fert_x <- dplyr::slice(file_x$`FERTILIZERS (INORGANIC)`, 0)
  for (i in seq_along(plant_dates)) {
    # Split application for Nitrogen
    if (split_app %in% c("Yes", TRUE)) {
      # Half N and all P and K applied at planting
      first_application_df <- fert_factorial_df %>%
        mutate(F = as.numeric(row.names(fert_factorial_df)) + 
                 (i - 1) * dim(fert_factorial_df)[1],
               FDATE = plant_dates[i],
               FAMN = FAMN/2)
      # Half N and zero P and K applied F.dap days after planting
      second_application_df <- fert_factorial_df %>%
        mutate(F = as.numeric(row.names(fert_factorial_df)) + 
                 (i - 1) * dim(fert_factorial_df)[1],
               FDATE = plant_dates[i] + F.dap,
               FAMN = FAMN/2,
               FAMP = 0,
               FAMK = 0)
      # Interleave rows
      fert_x_ij <- bind_rows(
        first_application_df %>% mutate(.idx = row_number(), .src = 1),
        second_application_df %>% mutate(.idx = row_number(), .src = 2)
      ) %>%
        arrange(.idx, .src) %>%
        dplyr::select(-.idx, -.src)
      
    } else {
      # All fertilizer applied at planting
      fert_x_ij <- fert_factorial_df %>%
        mutate(F = as.numeric(row.names(fert_factorial_df)) + 
                 (i - 1) * dim(fert_factorial_df)[1],
               FDATE = plant_dates[i])
    }
    
    fert_x <- bind_rows(fert_x, fert_x_ij)
  }
  file_x$`FERTILIZERS (INORGANIC)` <- fert_x
  
  file_x$FIELDS$ID_FIELD <- unique(template_df$NAME_2)
  file_x$FIELDS$XCRD <- unique(template_df$lon)
  file_x$FIELDS$YCRD <- unique(template_df$lat)
  
  planting_details_df <- file_x$`PLANTING DETAILS`[rep(seq_len(nrow(
    file_x$`PLANTING DETAILS`)), 4), ] %>%
    mutate(P = 1:length(plant_dates),
           PDATE = as.POSIXct(plant_dates))
  file_x$`PLANTING DETAILS` <- planting_details_df
  
  initial_conditions_df <- file_x$`INITIAL CONDITIONS`[rep(seq_len(nrow(
    file_x$`INITIAL CONDITIONS`)), 4), ] %>%
    mutate(C = 1:length(plant_dates),
           ICDAT = as.POSIXct(plant_dates %m-% months(1)))
  file_x$`INITIAL CONDITIONS` <- initial_conditions_df
  
  harvest_details_df <- file_x$`HARVEST DETAILS`[rep(seq_len(nrow(
    file_x$`HARVEST DETAILS`)), 4), ] %>%
    mutate(H = 1:length(plant_dates),
           HDATE = as.POSIXct(plant_dates %m+% months(8)))
  file_x$`HARVEST DETAILS` <- harvest_details_df
  
  sim_controls_df <- file_x$`SIMULATION CONTROLS`[rep(seq_len(nrow(
    file_x$`SIMULATION CONTROLS`)), 4), ] %>%
    mutate(N = 1:length(plant_dates),
           SDATE = as.POSIXct(plant_dates %m-% months(1)),
           NITRO = "Y",
           PHOSP = "Y",
           POTAS = "N")
  if (AOI) sim_controls_df$NYERS <- number_years
  file_x$`SIMULATION CONTROLS` <- sim_controls_df
  
  trt_x_original <- file_x$`TREATMENTS                        -------------FACTOR LEVELS------------`
  trt_x <- dplyr::slice(trt_x_original, 0)
  trt_ij <- 0
  
  for (i in seq_along(plant_dates)){
    for (j in 1:length(unique(fert_x$FERNAME))){
      trt_ij <- trt_ij + 1
      trt_x_ij <- trt_x_original
      
      Tname <- fert_x %>%
        dplyr::filter(F == j) %>%
        dplyr::select(FERNAME) %>%
        mutate(FERNAME = substr(FERNAME, 1, 12)) %>%
        unique()
      
      trt_x_ij <- trt_x_ij %>%
        mutate(
          N = trt_ij,
          TNAME = case_when(
            length(plant_dates) == 1 ~ Tname[[1, 1]],
            TRUE ~ paste0(Tname[1, ], "@", format(plant_dates[i], "%m-%d"))
          ),
          MF = trt_ij,
          across(c(MH, MP, IC, SM), ~ i)
        )
      
      trt_x <- bind_rows(trt_x, trt_x_ij)
    }
  }
  file_x$`TREATMENTS                        -------------FACTOR LEVELS------------` <- trt_x
  
  return(file_x)
}


# Approach 1: Fertilizer factorial (from template)
populate_dssat_exp_fert_approach1 <- function(file_x, template_df, ex_profile) {
  template_df <- template_df %>%
    mutate(PDATE = gsub("[^0-9]", "", PDAT)) %>%
    dplyr::filter(lat == ex_profile$LAT & lon == ex_profile$LON)
  
  file_x$CULTIVARS$CNAME <- unique(template_df$CNAME)
  
  template_df <- template_df %>%
    dplyr::select(-c(CNAME, INGENO))  # Remove non-DSSAT columns
  
  plant_date <- doy_to_date(unique(template_df$PDATE))
  
  file_x$FIELDS$ID_FIELD <- unique(template_df$NAME_2)
  file_x$FIELDS$XCRD <- unique(template_df$lon)
  file_x$FIELDS$YCRD <- unique(template_df$lat)
  file_x$`PLANTING DETAILS`$PLNAME <- unique(template_df$PDAT)
  
  template_df <- template_df %>%
    dplyr::select(-c(PDATE, NAME_1, NAME_2, lon, lat, PDAT))
  
  file_x$`PLANTING DETAILS`$PDATE <- as.POSIXct(plant_date)
  file_x$`INITIAL CONDITIONS`$ICDAT <- as.POSIXct(plant_date %m-% months(1))
  file_x$`HARVEST DETAILS`$HDATE <- as.POSIXct(plant_date %m+% months(8))
  file_x$`SIMULATION CONTROLS`$SDATE <- as.POSIXct(plant_date %m-% months(1))
  if (AOI) file_x$`SIMULATION CONTROLS`$NYERS <- number_years
  
  fert_x <- dplyr::slice(file_x$`FERTILIZERS (INORGANIC)`, 0)
  f_ij <- 0
  for (i in seq_along(plant_date)){
    for (j in 1:max(template_df$F)) {  # Loop through all fertilizer levels
      f_ij <- f_ij + 1
      
      fert_x_ij <- template_df %>% 
        dplyr::filter(F == j) %>%
        mutate(FDATE = as.POSIXct(plant_date[i] + F.dap),
               F = f_ij) %>%
        dplyr::select(-F.dap)
      
      fert_x <- bind_rows(fert_x, fert_x_ij)
    }
  }
  
  file_x$`FERTILIZERS (INORGANIC)` <- fert_x
  
  trt_x_original <- file_x$`TREATMENTS                        -------------FACTOR LEVELS------------`
  trt_x <- dplyr::slice(trt_x_original, 0)
  trt_ij <- 0
  
  for (i in seq_along(plant_date)){
    for (j in 1:max(template_df$F)){
      trt_ij <- trt_ij + 1
      trt_x_ij <- trt_x_original
      
      Tname <- template_df %>%
        dplyr::filter(F == j) %>%
        dplyr::select(FERNAME) %>%
        mutate(FERNAME = substr(FERNAME, 1, 9))
      
      trt_x_ij <- trt_x_ij %>%
        mutate(
          N = trt_ij,
          TNAME = case_when(
            length(plant_date) == 1 ~ Tname[[1, 1]],
            TRUE ~ paste(Tname[1, ], "@", format(plant_date[i], "%m-%d"),
                         sep = " ")
          ),
          MF = trt_ij,
          across(c(MH, MP, IC, SM), ~ i)
        )
      
      trt_x <- bind_rows(trt_x, trt_x_ij)
    }
  }
  file_x$`TREATMENTS                        -------------FACTOR LEVELS------------` <- trt_x
  
  return(file_x)
}


# Approach 0: Fertilizer (from template) x RS plant dates (from template)
populate_fert_n_trt_factorial <- function(
    file_x, template_df, plant_dates, file_x_original) {
  
  template_df <- template_df %>% 
    dplyr::select(-c(NAME_1, NAME_2, lon, lat))  # Remove non-DSSAT columns
  
  fert_x <- dplyr::slice(file_x_original$`FERTILIZERS (INORGANIC)`, 0)
  f_ij <- 0
  for (i in seq_along(plant_dates)){
    for (j in 1:max(template_df$F)){  # Loop through all fertilizer levels
      f_ij <- f_ij + 1
      
      fert_x_ij <- template_df %>% 
        dplyr::filter(F == j) %>%
        mutate(FDATE = as.POSIXct(plant_dates[i] + F.dap),
               F = f_ij) %>%
        dplyr::select(-F.dap)
      
      fert_x <- bind_rows(fert_x, fert_x_ij)
    }
  }
  
  file_x$`FERTILIZERS (INORGANIC)` <- fert_x
  
  trt_x_original <-  file_x_original$`TREATMENTS                        -------------FACTOR LEVELS------------`
  trt_x <- dplyr::slice(trt_x_original, 0)
  trt_ij <- 0
  for (i in seq_along(plant_dates)){
    for (j in 1:max(template_df$F)){
      trt_ij <- trt_ij + 1
      trt_x_ij <- trt_x_original
      
      Tname <- template_df %>%
        dplyr::filter(F == j) %>%
        dplyr::select(FERNAME) %>%
        mutate(FERNAME = substr(FERNAME, 1, 9))
      
      trt_x_ij <- trt_x_ij %>%
        mutate(
          N = trt_ij,
          TNAME = paste(Tname[1, ], "@", format(plant_dates[i], "%m-%d"), sep= " "),
          MF = trt_ij,
          across(c(MH, MP, IC, SM), ~ i)
        )
      
      trt_x <- bind_rows(trt_x, trt_x_ij)
    }
  }
  file_x$`TREATMENTS                        -------------FACTOR LEVELS------------` <- trt_x
  
  return(file_x)
}


# Get DSSAT crop code
get_DSSAT_crop_code <- function(Crop) {
  crops <- c("Maize", "Potato", "Rice", "Soybean", "Wheat", "Beans", "Cassava")
  cropcode_supported <- c("MZ", "PT", "RI", "SB", "WH", "BN", "CS")
  cropid <- which(crops == Crop)
  crop_code <- cropcode_supported[cropid]
  crop_code
}


# Produce a dataframe with coords of available soil data and RS planting dates
get_zone_coords_pdates <- function(
    country, useCaseName, Crop, zone, Soil_source, rs_schedule_df,
    project_root) {
  
  country_dir <- get_country_dir(project_root, country, useCaseName)
  if (Soil_source == "ISDA") {
    soil_path <- file.path(
      country_dir, Crop, "result", "geo_4cropModel", zone,
      "ISDA_SoilDEM_PointData_AOI_profile.RDS")
  }
  if (Soil_source == "ISRIC") {
    soil_path <- file.path(
      country_dir, "forecast/dssat_handoff", zone,
      "SoilDEM_PointData_AOI_profile.RDS")
  }
  Soil <- readRDS(soil_path)
  
  rename_rules <- c(longitude = "lon", latitude = "lat")
  
  Soil <- na.omit(Soil) %>%
    rename(any_of(rename_rules))
  
  new_coords <- Soil %>%
    dplyr::select("longitude", "latitude", "NAME_1", "NAME_2") %>%
    mutate(longitude = round(longitude, 3),
           latitude = round(latitude, 3))
  
  new_coords <- new_coords %>% 
    mutate(lat_lon = paste(latitude, longitude))
  
  rs_schedule_df <- rs_schedule_df %>%
    mutate(longitude = round(longitude, 3),
           latitude = round(latitude, 3))
  
  merged <- inner_join(new_coords, rs_schedule_df, 
                       by = c("latitude", "longitude")) %>%
    unique()
  
  merged
}


# Get number years from WTH File
get_number_years_from_WTH_file <- function(working_path, i) {
  wth_file <- DSSAT::read_wth(paste0(working_path, "/WHTE", formatC(width = 4, (as.integer(i)), flag = "0"), ".WTH"))
  number_years <- max(year(max(wth_file$DATE)) - year(min(wth_file$DATE)), 1)
  number_years
}


# Last calendar date actually present in a point's WTH file - used to cap
# HDATE so simulations don't try to read weather past the forecast horizon.
get_max_wth_date <- function(working_path, i) {
  wth_file <- DSSAT::read_wth(paste0(working_path, "/WHTE", formatC(width = 4, (as.integer(i)), flag = "0"), ".WTH"))
  max(wth_file$DATE)
}


# First date in a point's WTH file, parsed from the text since read_wth()
# shifts 4-digit-year dates by 100 years
get_min_wth_date <- function(working_path, i) {
  wth_lines <- readLines(file.path(working_path, sprintf("WHTE%04d.WTH", as.integer(i))), warn = FALSE)
  first_row <- wth_lines[grep("^@ +DATE", wth_lines)[1] + 1]
  date_tok <- strsplit(trimws(first_row), " +")[[1]][1]
  as.Date(date_tok, format = if (nchar(date_tok) == 7) "%Y%j" else "%y%j")
}


# Keep SDATE/ICDAT (planting - 1 month) from falling before the first weather
# date, e.g. a lead-0 forecast whose spin-up month couldn't be prepended
clamp_to_weather_start <- function(dates, min_weather_date) {
  pmax(dates, as.POSIXct(min_weather_date))
}


# Create list of fertilizer flags for the Simulation Controls DSSAT information
# PHOSP/POTAS need soil P/K data, so they're only on when explicitly requested;
# simulate_N / simulate_P turn the N / P balance on even with no fertilizer
create_fertilizer_flags <- function(
    NPK_ranges = NULL, template_df = NULL, simulate_P = FALSE, simulate_K = FALSE,
    simulate_N = FALSE) {
  # Default flags
    fert_list <- list(NITRO = "N", PHOSP = "N", POTAS = "N", FERTI = "N")
  
  # From NPK_ranges
  if (!is.null(NPK_ranges)) {
    fert_list$NITRO <- if (!is.null(NPK_ranges$N) && any(NPK_ranges$N != 0)) "Y" else "N"
    fert_list$PHOSP <- if (!is.null(NPK_ranges$P) && any(NPK_ranges$P != 0)) "Y" else "N"
    fert_list$POTAS <- if (!is.null(NPK_ranges$K) && any(NPK_ranges$K != 0)) "Y" else "N"
    
  # From template_df
  } else if (all(c("FAMN", "FAMP", "FAMK") %in% names(template_df))) {
    fert_list$NITRO <- if (any(template_df$FAMN > 0, na.rm = TRUE)) "Y" else "N"
    fert_list$PHOSP <- if (any(template_df$FAMP > 0, na.rm = TRUE)) "Y" else "N"
    fert_list$POTAS <- if (any(template_df$FAMK > 0, na.rm = TRUE)) "Y" else "N"
  }
  if (!simulate_P) fert_list$PHOSP <- "N"
  if (!simulate_K) fert_list$POTAS <- "N"
  
  # FERTI follows the applications, so it stays N when only simulate_N is on
  fert_list$FERTI <- if (any(unlist(fert_list[1:3]) == "Y")) "R" else "N"
  if (simulate_N) fert_list$NITRO <- "Y"
  if (simulate_P) fert_list$PHOSP <- "Y"
  
  return(fert_list)
}


# Olsen P (mg/kg) per soil layer from ISRIC AfSoilGrids250m Mehlich-3 P
# (0-30 cm, stored as mg/kg x 100). Same method as the legacy
# get_geo_spatial_data_w_phosphorus.R: exponential decay with depth from the
# 0-30 cm mean, then Mehlich-3 -> Olsen (non-calcareous).
get_isric_olsen_p <- function(lon, lat, slb, p_raster, k = 0.03) {
  p_0_30 <- terra::extract(terra::rast(path.expand(p_raster)), cbind(lon, lat))[[1]] / 100
  if (is.na(p_0_30)) stop("No ISRIC P value at ", lon, ", ", lat)
  mid <- (c(0, head(slb, -1)) + slb) / 2
  mehlich3 <- p_0_30 * (30 * k) / (1 - exp(-30 * k)) * exp(-k * mid)
  0.47 * mehlich3 + 2.4
}


# Soil analysis section carrying Olsen P (SMPX = SA001) per layer. DSSAT uses
# it in place of the SOIL.SOL P data, so imported soil files stay untouched.
get_filex_soil_analysis <- function(slb, olsen_p, sadat) {
  n <- length(slb)
  missing_layer <- list(rep(NA_real_, n))
  sa_df <- tibble::tibble(
    A = 1L, SADAT = as.POSIXct(sadat), SMHB = NA_character_, SMPX = "SA001",
    SMKE = NA_character_, SANAME = NA_character_,
    SABL = list(slb), SADM = missing_layer, SAOC = missing_layer,
    SANI = missing_layer, SAPHW = missing_layer, SAPHB = missing_layer,
    SAPX = list(round(olsen_p, 1)), SAKE = missing_layer, SASC = missing_layer)
  attr(sa_df, "tier_info") <- list(
    c("A", "SADAT", "SMHB", "SMPX", "SMKE", "SANAME"),
    c("A", "SABL", "SADM", "SAOC", "SANI", "SAPHW", "SAPHB", "SAPX", "SAKE", "SASC"))
  class(sa_df) <- c("DSSAT_tbl", class(sa_df))
  sa_df
}


# Cardinal to ordinal for naming
ordinal <- function(x) {
  s <- ifelse(x %% 100 %in% 11:13, "th",
              ifelse(x %% 10 == 1, "st",
                     ifelse(x %% 10 == 2, "nd",
                            ifelse(x %% 10 == 3, "rd", "th"))))
  paste0(x, s)
}


# Produce Initial Conditions df that is common for all DSSAT experiment design approaches
get_filex_initial_conditions <- function(ex_profile, crop_code, plant_dates, file_x,
                                         index_soilwat, residue = NULL, mineral_n = NULL) {
  plant_dates <- sort(as.Date(plant_dates))
  n_pd <- length(plant_dates)
  
  ### Ensure ex_profile is ordered by SLB
  slb <- ex_profile$SLB[[1]]
  ord <- order(slb)
  
  ex_profile_sorted <- ex_profile
  
  list_cols <- sapply(ex_profile, is.list)
  
  ex_profile_sorted[list_cols] <- lapply(
    ex_profile[list_cols],
    function(col) list(col[[1]][ord])
  )
  
  n_layers <- length(slb)
  # TODO: So far, we have one IC for each PD
  n_ic <- n_pd
  
  # Mineral N from each layer's total N (SLNI %, x 1e4 = ppm); 3 / 0.6 ppm
  # where SLNI is missing or no fractions are given
  slni_ppm <- as.numeric(ex_profile_sorted$SLNI[[1]]) * 1e4
  ok <- !is.na(slni_ppm) & slni_ppm > 0
  layer_SNO3 <- rep(3, n_layers)
  layer_SNH4 <- rep(0.6, n_layers)
  if (!is.null(mineral_n$no3_frac)) layer_SNO3[ok] <- mineral_n$no3_frac * slni_ppm[ok]
  if (!is.null(mineral_n$nh4_frac)) layer_SNH4[ok] <- mineral_n$nh4_frac * slni_ppm[ok]
  
  ic_df <- file_x$`INITIAL CONDITIONS`
  
  ic_df <- ic_df[rep(1, n_ic), ]
  
  ic_df <- ic_df %>% 
    mutate(
      PCR = crop_code
    )
  ic_df$ICBL <- rep(list(sort(slb)), nrow(ic_df))
  ic_df$C <- 1:n_ic
  ic_df$ICDAT <- as.POSIXct(plant_dates %m-% months(1))
  ic_df$SNH4 <- rep(list(round(layer_SNH4, 2)), nrow(ic_df))
  ic_df$SNO3 <- rep(list(round(layer_SNO3, 2)), nrow(ic_df))
  ic_df$SH2O <- mapply(function(sdul, slll, index) {
    slll + ((sdul - slll) * index)
  }, ex_profile_sorted$SDUL, ex_profile_sorted$SLLL, MoreArgs = list(index = index_soilwat),
  SIMPLIFY = FALSE)
  # Residue values override the template's (NULL entries keep it)
  for (nm in names(residue)) {
    if (!is.null(residue[[nm]])) ic_df[[nm]] <- residue[[nm]]
  }
  
  ic_df
}


# Produce General df that is common for all DSSAT experiment design approaches
get_filex_general <- function(ex_profile, file_x) {
  gen_df <- file_x$GENERAL
  gen_df <- gen_df %>%
    mutate(
      SITE = ex_profile$SITE
    )
  
  gen_df
}


# Produce Fields df that is common for all DSSAT experiment design approaches
get_filex_fields <- function(ex_profile, file_x, i, wsta_prefix) {
  fields_df <- file_x$FIELDS
  fields_df <- fields_df %>%
    mutate(
      WSTA = paste0(wsta_prefix, formatC(
        width = 4, as.integer((i)), flag = "0")),
      # Must match the PEDON id actually present in this point's SOIL.SOL -
      # DSSAT's own model executable (not just our R code) looks up the
      # soil profile by this id, so a value merely derived from `i` (e.g.
      # hardcoded "TRAN#####") silently breaks for any SOIL.SOL that wasn't
      # written by this pipeline's own readGeo_CM_zone.R (e.g. imported,
      # pre-staged files using another convention like "P########") -
      # DSSAT fails to find a matching profile and misreads the file
      # (observed: "More than 19 layers in the soil profile" errors).
      ID_SOIL = ex_profile$PEDON,
      XCRD = ex_profile$LONG,
      YCRD = ex_profile$LAT
    )

  fields_df
}


# Produce Cultivars df that is common for all DSSAT experiment design approaches
get_filex_cultivars <- function(file_x, crop_code, varietyid, path.to.temdata, geneticfiles) {
  cname <- DSSAT::read_cul(file.path(path.to.temdata, paste0(geneticfiles, '.CUL'))) %>%
    dplyr::filter(`VAR#` == varietyid)
  cultivars_df <- file_x$CULTIVARS
  cultivars_df <- cultivars_df %>%
    mutate(
      CR = crop_code,
      INGENO = varietyid,
      # The cultivar-name column is always 2nd (right after VAR#) in a DSSAT
      # .CUL file, but its header text isn't standardized across crop models
      # (Maize's says VRNAME, Potato/Wheat's say VAR-NAME) - read positionally.
      CNAME = cname[[2]]
    )

  cultivars_df
}


# Produce Planting Details df that is common for all DSSAT experiment design approaches
get_filex_plantdetails <- function(file_x, plant_dates, plant_population = NULL) {
  plant_dates <- sort(as.Date(plant_dates))
  n_pd <- length(plant_dates)
  
  pd_df <- file_x$`PLANTING DETAILS`
  
  pd_df <- pd_df[rep(1, n_pd), ]
  
  pd_df$P <- 1:n_pd
  pd_df$PDATE <- as.POSIXct(plant_dates)
  pd_df$PLNAME <- paste(ordinal(1:n_pd), "plant date")
  if (!is.null(plant_population)) pd_df$PPOP <- pd_df$PPOE <- plant_population
  
  pd_df
}


# Produce Harvest Details df that is common for all DSSAT experiment design approaches
# max_weather_date caps HDATE so the simulation never asks the model to read
# past the last day actually available in the WTH file - with HARVS="R" (harvest
# at the reported date, not at maturity) DSSAT keeps stepping the clock forward
# post-maturity until it hits HDATE, and running past the weather file's last
# record aborts the run with no yield recorded at all (seen originally as 100%
# maturity-failure for Wheat, whose Jan/Feb maturity dates sit right at the
# forecast horizon's edge - but this was silently capping some Maize/Potato
# treatments too whenever their 8-month ceiling overran the ~7-month forecast).
get_filex_harvestdetails <- function(file_x, plant_dates, max_weather_date = NULL) {
  plant_dates <- sort(as.Date(plant_dates))
  n_pd <- length(plant_dates)
  n_hd <- n_pd

  hd_df <- file_x$`HARVEST DETAILS`

  hd_df <- hd_df[rep(1, n_hd), ]

  hd_df$H <- 1:n_hd
  target_hdate <- max(plant_dates) %m+% months(8)
  if (!is.null(max_weather_date)) {
    target_hdate <- min(target_hdate, as.Date(max_weather_date) - 2)
  }
  hd_df$HDATE <- as.POSIXct(target_hdate)
  
  hd_df
}


# Produce Simulation Controls df that is common for all DSSAT experiment design approaches
# fert_list: Y/N for nutrients. R/N for "FERTI". Check DSSAT R repo
get_filex_simulationcontrols <- function(
    file_x, plant_dates, number_years,
    fert_list = list(NITRO = "N", PHOSP = "N", POTAS = "N", FERTI = "R")) 
{
  plant_dates <- sort(as.Date(plant_dates))
  n_pd <- length(plant_dates)
  # TODO: So far, we have one SC for each PD
  n_sc <- n_pd
  
  sc_df <- file_x$`SIMULATION CONTROLS`
  
  sc_df <- sc_df[rep(1, n_sc), ]
  
  sc_df$N <- 1:n_sc
  sc_df$NYERS <- number_years
  sc_df$SDATE <- as.POSIXct(plant_dates %m-% months(1))
  sc_df$SNAME <- paste(ordinal(1:n_pd), "plant date")
  sc_df$FMOPT <- NULL
  sc_df$HFRST <- -99
  sc_df$NITRO <- fert_list$NITRO
  sc_df$PHOSP <- fert_list$PHOSP
  sc_df$POTAS <- fert_list$POTAS
  sc_df$FERTI <- fert_list$FERTI
  
  sc_df
}


# Produce Fertilizers Inorganic df that is common for all DSSAT experiment design approaches
# If no Fertilizers return NULL so there is no addition
get_filex_fertilizersinorganic <- function(
    file_x, plant_dates, template_df, NPK_ranges, longitude, latitude, varietyid, fert_list) {
  fi_df <- file_x$`FERTILIZERS (INORGANIC)`
  # Same order as get_filex_plantdetails(), so "<n>th pd" matches P levels
  plant_dates <- sort(as.Date(plant_dates))

  # Path: fertilizer from treatments list (one row per application)
  if(!is.null(template_df$FAMN)) {
    fi_df <- template_df
    # Site-specific lists carry lon/lat; otherwise every site gets every row
    if (all(c("lon", "lat") %in% names(fi_df))) {
      fi_df <- fi_df %>%
        dplyr::filter(abs(lon - longitude) < 1e-4, abs(lat - latitude) < 1e-4)
      if (nrow(fi_df) == 0) stop("No fertilizer treatments for site at ", longitude, ", ", latitude)
    }
    fi_df <- fi_df %>%
      dplyr::group_by(F) %>%
      dplyr::mutate(app_index = dplyr::row_number()) %>%
      dplyr::ungroup()
    n_fert <- length(unique(fi_df$F))

    fi_df <- tidyr::expand_grid(pd_index = seq_along(plant_dates), fi_df) %>%
      dplyr::mutate(
        F = (pd_index - 1) * n_fert + F,
        FDATE = as.POSIXct(plant_dates[pd_index] + F.dap),
        FERNAME = paste(FERNAME, ordinal(app_index), "app", ordinal(pd_index), "pd")
      ) %>%
      dplyr::arrange(F, FDATE) %>%
      dplyr::select(any_of(
        c("F", "FDATE", "FMCD", "FACD", "FDEP", "FAMN", "FAMP", "FAMK", "FAMC",
          "FAMO", "FOCD", "FERNAME")))
    return(fi_df)
    
  } else
    # Path: fertilizer from NPK_ranges
    if (exists("NPK_ranges") && !is.null(NPK_ranges)) {
      n_split_applications <- NPK_ranges$n_split_applications
      
      fi_df <- expand.grid(
        FAMN = NPK_ranges$N,
        FAMP = NPK_ranges$P,
        FAMK = NPK_ranges$K,
        plant_date = plant_dates,
        n_split = n_split_applications
      ) %>% 
        mutate(F = row_number())
      
      # N split evenly across applications; P and K all at the first one.
      # FERNAME carries total rates so they survive into Summary.OUT's TNAM.
      fi_expanded <- fi_df %>%
        mutate(
          rate_label = paste0("N", FAMN, "P", FAMP, "K", FAMK),
          pd_index = match(plant_date, plant_dates)
        ) %>%
        uncount(n_split, .id = "application_index") %>%
        mutate(
          FAMN = FAMN / n_split_applications,
          FAMP = ifelse(application_index == 1, FAMP, 0),
          FAMK = ifelse(application_index == 1, FAMK, 0),
          F.dap = NPK_ranges$F.dap[application_index],
          FDATE = as.POSIXct(plant_date + F.dap),
          FERNAME = paste(
            rate_label,
            ordinal(application_index), "app",
            ordinal(pd_index), "pd"
          ),
          FMCD = NPK_ranges$FMCD,
          FACD = NPK_ranges$FACD,
          FDEP = NPK_ranges$FDEP,
          FAMC = NPK_ranges$FAMC,
          FAMO = NPK_ranges$FAMO,
          FOCD = NPK_ranges$FOCD
        ) %>%
        select(-c(application_index, plant_date, pd_index, F.dap, rate_label)) %>%
        select(c(F, FDATE, FMCD, FACD, FDEP, FAMN, FAMP, FAMK, FAMC, FAMO, FOCD,
                 FERNAME))
      
      return(fi_expanded)
    } else {
      # No fertilizer in the experiment
      message("Continuing without modifying fertilizer tab in DSSAT template.")
      NULL
    }
}


# Produce Treatments df that is common for all DSSAT experiment design approaches
get_filex_treatments <- function(file_x, fert_list = NULL) {
  treatments_df <- file_x$`TREATMENTS                        -------------FACTOR LEVELS------------`
  fi_df <- file_x$`FERTILIZERS (INORGANIC)`
  sc_df <- file_x$`SIMULATION CONTROLS`
  pd_df <- file_x$`PLANTING DETAILS`
  ic_df <- file_x$`INITIAL CONDITIONS`
  plant_dates <- pd_df$PDATE
  number_years <- unique(sc_df$NYERS)
  
  if (!is.null(fi_df)) {
    # Fertilizer levels already consider planting dates levels
    n_t <- max(fi_df$F)
    n_sc <- max(sc_df$N)
    treatments_df <- treatments_df[rep(1, n_t), ]
    
    treatments_df$N <- 1:n_t
    treatments_df$MF <- 1:n_t
    n_pd <- max(pd_df$P)
    fert_levels <- unique(gsub("\\s*\\d+(st|nd|rd|th) app", "", fi_df$FERNAME))
    pd_levels <- paste0(1:n_pd, c("st","nd","rd","th")[1:n_pd], " pd")
    if (length(fert_levels) == max(treatments_df$N)) {
      treatments_df$TNAME <- fert_levels
    } else {
      treat_names <- expand.grid(
        fert = fert_levels,
        pd  = pd_levels,
        stringsAsFactors = FALSE
      )
      treat_names$TNAME <- paste(treat_names$fert, treat_names$pd)
      treatments_df$TNAME <- treat_names$TNAME
      
    }

    # IC, MP, SM and MH are the same
    pd_index <- as.integer(sub(".*\\b(\\d+)(st|nd|rd|th) pd.*", "\\1",
                               treatments_df$TNAME))
    treatments_df$IC <- pd_index
    treatments_df$MP <- pd_index
    treatments_df$MH <- pd_index
    treatments_df$SM <- pd_index
    
    sc_df <- sc_df[rep(1, n_sc), ]
    sc_df$N <- 1:n_sc
    sc_df$NYERS <- number_years
    sc_df$SDATE <- as.POSIXct(plant_dates %m-% months(1))
    sc_df$SNAME <- paste(ordinal(1:n_pd), "plant date")
    sc_df$FMOPT <- NULL
    sc_df$HFRST <- -99
    sc_df$NITRO <- fert_list$NITRO
    sc_df$PHOSP <- fert_list$PHOSP
    sc_df$POTAS <- fert_list$POTAS
    sc_df$FERTI <- fert_list$FERTI
    
    return(treatments_df)
  } else if (is.null(fi_df)) {
    # Only Planting date is a treatment
    n_pd <-max(pd_df$P)
    n_t <- n_pd
    treatments_df <- treatments_df[rep(1, n_t), ]
    
    treatments_df$TNAME <- pd_df$PLNAME
    treatments_df$N <- 1:n_t
    treatments_df$IC <- 1:n_t
    treatments_df$MP <- 1:n_t
    treatments_df$MH <- 1:n_t
    return(treatments_df)
  }
}


# Ensure layers are correctly ordered
check_layers_order <- function(ex_profile) {
  ex_profile <- ex_profile %>%
    unnest(cols = everything()) %>%   # unnest all list-columns
    arrange(SLB)
  return(ex_profile)
}


# Get range of treatments
get_n_treatments <- function(
    template_df, Forecast, simple_fertilizer, fert_factorial_preset, fert_grid_search,
    NPK_ranges = NULL) {
  
  if (fert_factorial_preset) {
    n_applications <- length(unique(template_df$F.dap))
    
    one_location_levels <- template_df %>%
      dplyr::filter(lon == template_df$lon[1],
             lat == template_df$lat[1])
    n_fert <- dim(one_location_levels)[1] / n_applications
    # Columns that define the RS planting date
    n_pd <- length(colnames(template_df)[grep("^q", colnames(template_df))]) + 1
    TRT <- 1:(n_fert * n_pd)
  } else if (!is.null(NPK_ranges)) {
    n_pd <- length(colnames(template_df)[grep("^q", colnames(template_df))]) + 1
    NPK_ranges2 <- NPK_ranges
    NPK_ranges2$F.dap <- NULL
    TRT <- 1:(dim(expand_grid(NPK_ranges2))[1] * n_pd)
  }
    else {
    message("get_n_treatments() not implemented for your type of experiment")
    stop()
  }
  
  return(TRT)
}

