###############################################################################
# District (admin 2) tables for the members dashboard store
#
# Every quantity is aggregated over a district's points within each member
# first (spatial_aggregate_by: median or mean), then summarised over the
# members and ranked exactly as for a point: member_option_stats(),
# member_expected_shortfall(), rank_member_options() and
# member_recommendations() for yields, outlook_summary() and
# planting_summary() for the rain outlook. Nothing is ranked or summarised
# over members before the spatial step.
#
# Districts are geoBoundaries ADM2 (the agwise-data boundaries cache); points
# outside every polygon take the district of the nearest point inside one.
# A district's options are keyed by cultivar and planting week (week k = k
# weeks after each point's first planting date). Its date for week k is the
# median of its points' week-k dates, computed once per district and week
# (district_week_dates), with the earliest and latest kept as PDAT_min /
# PDAT_max: onset-based runs start each point on its own date. Each district
# is stored as a pseudo-point at a point inside its polygon, plus district and
# n_points.
###############################################################################

### geoBoundaries ADM2 of a country, from the agwise-data cache or downloaded into it
adm2_file <- function(iso3, boundaries_dir) {
  f <- file.path(boundaries_dir, paste0(iso3, "_ADM2.geojson"))
  if (file.exists(f)) return(f)
  info <- jsonlite::fromJSON(sprintf("https://www.geoboundaries.org/api/current/gbOpen/%s/ADM2/", iso3))
  url <- info$simplifiedGeometryGeoJSON %||% info$gjDownloadURL
  dir.create(boundaries_dir, recursive = TRUE, showWarnings = FALSE)
  utils::download.file(url, f, quiet = TRUE, mode = "wb")
  f
}

read_districts <- function(iso3, boundaries_dir) {
  g <- sf::st_read(adm2_file(iso3, boundaries_dir), quiet = TRUE)
  g <- sf::st_make_valid(g[, "shapeName"])
  names(g)[1] <- "district"
  g
}

### District of each point (XLAT, LONG)
point_districts <- function(pts, districts) {
  old <- sf::sf_use_s2(FALSE); on.exit(sf::sf_use_s2(old))
  p <- sf::st_as_sf(pts, coords = c("LONG", "XLAT"), crs = 4326, remove = FALSE)
  hit <- sf::st_intersects(p, districts)
  i <- vapply(hit, function(v) if (length(v)) v[1] else NA_integer_, 1L)
  # outside every polygon: district of the nearest point inside one, as the planting-dates tables do
  out <- is.na(i)
  if (any(out)) i[out] <- i[!out][sf::st_nearest_feature(p[out, ], p[!out, ])]
  pts$district <- districts$district[i]
  pts
}

### Pseudo-point per district: a point inside its polygon
district_anchor <- function(districts) {
  old <- sf::sf_use_s2(FALSE); on.exit(sf::sf_use_s2(old))
  xy <- sf::st_coordinates(suppressWarnings(sf::st_point_on_surface(districts)))
  data.frame(district = districts$district, XLAT = round(xy[, "Y"], 4), LONG = round(xy[, "X"], 4))
}

### Point -> district lookup with zone (most common zone of its points)
district_lookup <- function(options, districts) {
  pts <- dplyr::distinct(options, zone, XLAT, LONG, in_crop_mask)
  pts <- point_districts(pts, districts)
  zone_of <- pts %>% dplyr::count(district, zone) %>% dplyr::group_by(district) %>%
    dplyr::slice_max(n, n = 1, with_ties = FALSE) %>% dplyr::ungroup() %>% dplyr::select(district, d_zone = zone)
  dplyr::left_join(pts, zone_of, by = "district")
}

### One date per district and planting week, from the points' dates (not per
### member or cultivar, so a missing run can't move it)
district_week_dates <- function(options, pd) {
  dplyr::distinct(options, XLAT, LONG, week, PDAT) %>%
    dplyr::inner_join(dplyr::select(pd, XLAT, LONG, district), by = c("XLAT", "LONG")) %>%
    dplyr::mutate(PDAT = as.Date(PDAT)) %>%
    dplyr::group_by(district, week) %>%
    dplyr::summarise(PDAT_min = min(PDAT), PDAT_max = max(PDAT),
                     PDAT = as.Date(round(stats::median(as.numeric(PDAT)))), .groups = "drop")
}

### Yield tables of the districts for one point set (pd: lookup rows to use)
district_yield_tables <- function(member_yields, options, pd, anchors, how) {
  wd <- district_week_dates(options, pd)
  y <- member_yields %>%
    dplyr::semi_join(options, by = c("XLAT", "LONG", "Cultivar", "week")) %>%
    dplyr::inner_join(dplyr::select(pd, XLAT, LONG, district, d_zone), by = c("XLAT", "LONG"))
  agg <- y %>%
    dplyr::group_by(d_zone, district, Cultivar, week, member) %>%
    dplyr::summarise(HWAH = spatial_value(HWAH, how), unfinished = spatial_yesno(!matured, how),
                     n_points = dplyr::n(), .groups = "drop") %>%
    dplyr::inner_join(dplyr::select(wd, district, week, PDAT), by = c("district", "week")) %>%
    dplyr::rename(zone = d_zone) %>%
    dplyr::inner_join(anchors, by = "district") %>%
    dplyr::mutate(TRNO = week + 1L)
  keys <- dplyr::distinct(agg, zone, XLAT, LONG, district)
  n_pts <- pd %>% dplyr::count(district, name = "n_points")
  options_d <- member_option_stats(agg) %>%
    dplyr::left_join(member_expected_shortfall(agg), by = c("zone", "XLAT", "LONG", "Cultivar", "week")) %>%
    dplyr::mutate(in_crop_mask = TRUE) %>%
    rank_member_options() %>%
    dplyr::mutate(PDAT = as.Date(PDAT)) %>%
    dplyr::left_join(keys, by = c("zone", "XLAT", "LONG")) %>%
    dplyr::left_join(n_pts, by = "district") %>%
    dplyr::left_join(dplyr::select(wd, district, week, PDAT_min, PDAT_max), by = c("district", "week"))
  recs <- member_recommendations(options_d) %>%
    dplyr::left_join(keys, by = c("zone", "XLAT", "LONG")) %>%
    dplyr::left_join(n_pts, by = "district")
  yields <- agg %>%
    dplyr::transmute(zone, XLAT, LONG, district, Cultivar, week, member, HWAH, matured = 1 - unfinished)
  list(options = options_d, recommendations = recs, member_yields = yields)
}

### Outlook tables of the districts for one point set
district_outlook_tables <- function(ex, tabs, options, pd, anchors, how) {
  key_ex <- sprintf("%.3f_%.3f", ex$lat, ex$lon)
  pd$site <- match(sprintf("%.3f_%.3f", pd$XLAT, pd$LONG), key_ex)
  pd <- pd[!is.na(pd$site), ]
  group <- rep(NA_character_, length(key_ex)); group[pd$site] <- pd$district
  qd <- aggregate_quantities(tabs$quantities, group, how)
  sm <- outlook_summary(qd)
  unit <- data.frame(site = seq_along(qd$units), district = qd$units) %>%
    dplyr::left_join(dplyr::distinct(pd, district, zone = d_zone), by = "district") %>%
    dplyr::left_join(anchors, by = "district") %>%
    dplyr::left_join(dplyr::count(pd, district, name = "n_points"), by = "district")
  join <- function(d) { d <- merge(unit, d, by = "site"); d$site <- NULL; d }

  wd <- district_week_dates(options, pd)
  pdates <- options %>%
    dplyr::distinct(XLAT, LONG, week, PDAT) %>%
    dplyr::inner_join(dplyr::select(pd, XLAT, LONG, site, district), by = c("XLAT", "LONG")) %>%
    dplyr::mutate(PDAT = as.Date(PDAT))
  pq <- planting_quantities(ex, tabs$events, dplyr::distinct(pdates, site, PDAT)) %>%
    dplyr::inner_join(dplyr::distinct(pdates, site, PDAT, week, district), by = c("site", "PDAT"),
                      relationship = "many-to-many")
  pq_d <- pq %>%
    dplyr::group_by(district, week, member) %>%
    dplyr::summarise(rain30 = spatial_value(rain30, how), dry30 = spatial_yesno(dry30, how),
                     days_covered = min(days_covered), .groups = "drop") %>%
    dplyr::inner_join(dplyr::select(wd, district, week, PDAT), by = c("district", "week")) %>%
    dplyr::mutate(site = match(district, qd$units))
  planting <- planting_summary(dplyr::select(pq_d, site, PDAT, member, rain30, dry30, days_covered))
  list(weekly = join(sm$weekly), site = join(sm$site), planting = join(planting))
}
