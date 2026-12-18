###############################################################################
# Planting dates from a table instead of onset detection
#
# Usecase keys:
#   planting_dates_file    CSV with one row per point (path relative to the repo root)
#   planting_dates_column  column holding the first planting date (YYYY-MM-DD)
#   planting_dates_lat_col / planting_dates_lon_col  coordinates (default lat/lon)
#
# Each site's onset_planting_dates.RDS becomes that date + the same 7 weekly
# alternatives get_agronomic_onset_pdates() writes. Sites are matched to the
# nearest table point by their WTH coordinates.
###############################################################################

### Site LAT/LONG from the WTH header line under "@ INSI"
wth_site_coords <- function(wth_file) {
  lines <- readLines(wth_file, n = 10, warn = FALSE)
  h <- grep("^@ INSI", lines)
  vals <- strsplit(trimws(lines[h + 1]), "\\s+")[[1]]
  c(lat = as.numeric(vals[2]), lon = as.numeric(vals[3]))
}

### Overwrite every site's onset_planting_dates.RDS from the usecase's table
#
# A site with no table point within max_dist_deg loses its RDS, so FILEX
# creation skips it instead of using detected-onset dates.
write_planting_dates_from_file <- function(
    complete_usecase, repo_root, n_alternative_pdates = 7, spacing = 7,
    max_dist_deg = 0.01) {
  tab_path <- complete_usecase$planting_dates_file
  if (!grepl("^(/|~)", tab_path)) tab_path <- file.path(repo_root, tab_path)
  tab <- utils::read.csv(path.expand(tab_path), stringsAsFactors = FALSE)
  date_col <- complete_usecase$planting_dates_column
  lat_col <- complete_usecase$planting_dates_lat_col %||% "lat"
  lon_col <- complete_usecase$planting_dates_lon_col %||% "lon"
  missing_cols <- setdiff(c(date_col, lat_col, lon_col), names(tab))
  if (length(missing_cols) > 0) {
    stop("planting_dates_file lacks column(s): ", paste(missing_cols, collapse = ", "))
  }
  tab$first_date <- as.Date(tab[[date_col]])
  message("Planting dates from ", tab_path, " (column ", date_col, ", ",
          sum(!is.na(tab$first_date)), " points with a date)")

  n_written <- 0L
  unmatched <- character(0)
  for (varietyid in complete_usecase$varietyids) {
    path.to.extdata <- create_extdata_path(
      project_root = repo_root, country = complete_usecase$country_name,
      useCaseName = complete_usecase$use_case_name, Crop = complete_usecase$crop,
      varietyid = varietyid, AOI = complete_usecase$aoi)
    for (zone in complete_usecase$zones) {
      for (site_dir in list.files(file.path(path.to.extdata, zone), pattern = "^EXTE", full.names = TRUE)) {
        rds <- file.path(site_dir, "onset_planting_dates.RDS")
        wth <- list.files(site_dir, pattern = "\\.WTH$", full.names = TRUE)
        if (length(wth) == 0) next
        xy <- wth_site_coords(wth[1])
        d <- sqrt((tab[[lat_col]] - xy[["lat"]])^2 + (tab[[lon_col]] - xy[["lon"]])^2)
        k <- which.min(d)
        if (length(k) == 0 || d[k] > max_dist_deg || is.na(tab$first_date[k])) {
          if (file.exists(rds)) file.remove(rds)
          unmatched <- c(unmatched, paste(varietyid, zone, basename(site_dir)))
          next
        }
        pd <- tab$first_date[k] + spacing * (0:n_alternative_pdates)
        attr(pd, "onset_rule") <- "file"
        saveRDS(pd, rds)
        n_written <- n_written + 1L
      }
    }
  }
  message("Planting dates written for ", n_written, " site(s)")
  if (length(unmatched) > 0) {
    warning(length(unmatched), " site(s) with no dated table point within ", max_dist_deg,
            " deg - skipped at FILEX creation:\n  ", paste(head(unmatched, 10), collapse = "\n  "),
            call. = FALSE)
  }
  invisible(n_written)
}
