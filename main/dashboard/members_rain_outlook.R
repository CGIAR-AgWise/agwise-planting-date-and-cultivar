###############################################################################
# Season rain outlook from the forecast members of a members run
#
# Reads the daily rain of every member and site of the run's weather export
# (<products>/<ISO3>_<zone>_forecast<year>_<export>/members/mNN/EXTE####/
# WHTE####.WTH, from the forecast start) and summarises it for the members
# dashboard's Season outlook tab:
#   weekly    per site and week (first OUTLOOK_WEEKS weeks): rain (P10 / median
#             / P90 over members), share of members whose rains start / end that
#             week, share with a day in a dry spell (between the start and end
#             of the rains)
#   site      per site: start, end (quartiles) and rain total over the weeks
#             shown (P10 / median / P90); p_start_first_week: share of members
#             whose rains start in the forecast's first week. The start is only
#             searched from the forecast start, so when that share is high the
#             rains are likely already under way (start quartiles are cut off)
#   planting  per site and planting date of the run: rain and chance of a dry
#             spell in the 30 days after planting
# Rains start: the onset_rules.csv rule (default dccms, dry day < 3 mm, the
# CHIRPS-calibrated value; the members are bias-corrected to CHIRPS), searched
# over the first 92 days. Rains end: first day from day 92 with < 10 mm over
# that day and the next 19. Dry spell: >= 7 days in a row with < 1 mm.
###############################################################################

OUTLOOK_SEARCH_DAYS <- 92
OUTLOOK_END <- list(from = 92, days = 20, mm = 10)
OUTLOOK_SPELL <- list(days = 7, mm = 1)
OUTLOOK_AFTER_PLANTING <- 30
# Weeks shown (26 = to the end of April for a 1 Nov start); dry spells are not
# counted after them, where rains that never "end" would count the dry season
OUTLOOK_WEEKS <- 26

### Products folder of a usecase's weather export (its own, or the one it reuses)
outlook_export_name <- function(usecase_dir, repo_root, products_dir, iso3, zone, year) {
  base <- tolower(sub("^useCase_[^_]+_", "", basename(usecase_dir)))
  exists_for <- function(name) dir.exists(file.path(products_dir, sprintf("%s_%s_forecast%d_%s", iso3, zone, year, name), "members"))
  if (exists_for(base)) return(base)
  for (cfg in Sys.glob(file.path(repo_root, "usecases", c("configs", "configs_dev"), iso3, "*.yml"))) {
    y <- yaml::read_yaml(cfg)
    if (identical(tolower(y$use_case_name %||% ""), base) && !is.null(y$dssat_source_use_case_name) &&
        exists_for(tolower(y$dssat_source_use_case_name))) return(tolower(y$dssat_source_use_case_name))
  }
  NA_character_
}

read_wth_rain <- function(path, d0, n_days) {
  x <- readLines(path, warn = FALSE)
  h <- grep("^@  DATE", x)
  rows <- x[(h + 1):length(x)]
  rows <- rows[nchar(rows) >= 30]
  code <- as.integer(substr(rows, 1, 7))
  dates <- as.Date(sprintf("%d-01-01", code %/% 1000)) + (code %% 1000) - 1
  rain <- as.numeric(strsplit(trimws(rows), "\\s+") |> vapply(function(v) v[5], ""))
  out <- rep(NA_real_, n_days)
  k <- as.integer(dates - d0) + 1
  ok <- k >= 1 & k <= n_days
  out[k[ok]] <- rain[ok]
  out
}

wth_coords <- function(path) {
  x <- readLines(path, n = 12, warn = FALSE)
  v <- strsplit(trimws(x[grep("^@ INSI", x) + 1]), "\\s+")[[1]]
  c(lat = as.numeric(v[2]), lon = as.numeric(v[3]))
}

### Daily rain of one export: list(rain = [member, site, day], lat, lon, zone, d0)
read_export_rain <- function(products_dir, iso3, zones, year, export, d0, n_days = 215) {
  rain <- list(); lat <- c(); lon <- c(); zn <- c()
  for (z in zones) {
    root <- file.path(products_dir, sprintf("%s_%s_forecast%d_%s", iso3, z, year, export), "members")
    members <- sort(list.files(root))
    sites <- sort(list.files(file.path(root, members[1])))
    arr <- array(NA_real_, c(length(members), length(sites), n_days))
    for (j in seq_along(sites)) {
      for (i in seq_along(members)) {
        w <- Sys.glob(file.path(root, members[i], sites[j], "*.WTH"))
        if (length(w)) arr[i, j, ] <- read_wth_rain(w[1], d0, n_days)
      }
      xy <- wth_coords(Sys.glob(file.path(root, members[1], sites[j], "*.WTH"))[1])
      lat <- c(lat, xy[["lat"]]); lon <- c(lon, xy[["lon"]]); zn <- c(zn, z)
    }
    rain[[z]] <- arr
    message(sprintf("    rain outlook: %s, %d sites x %d members", z, length(sites), length(members)))
  }
  arr <- do.call(abind_sites, unname(rain))
  list(rain = arr, lat = lat, lon = lon, zone = zn, d0 = d0)
}

abind_sites <- function(...) {
  xs <- list(...)
  out <- array(NA_real_, c(dim(xs[[1]])[1], sum(vapply(xs, function(a) dim(a)[2], 1)), dim(xs[[1]])[3]))
  k <- 0
  for (a in xs) { out[, k + seq_len(dim(a)[2]), ] <- a; k <- k + dim(a)[2] }
  out
}

### Days inside a run of >= n dry days
in_dry_spell <- function(r, n = OUTLOOK_SPELL$days, mm = OUTLOOK_SPELL$mm) {
  dry <- !is.na(r) & r < mm
  rl <- rle(dry)
  rep(rl$values & rl$lengths >= n, rl$lengths)
}

season_end_day <- function(r) {
  n <- length(r)
  if (n < OUTLOOK_END$from + OUTLOOK_END$days) return(NA_integer_)
  x <- ifelse(is.na(r), 0, r); cs <- c(0, cumsum(x))
  k <- seq.int(OUTLOOK_END$from + 1, n - OUTLOOK_END$days + 1)
  hit <- k[(cs[k + OUTLOOK_END$days] - cs[k]) < OUTLOOK_END$mm]
  if (length(hit)) hit[1] else NA_integer_
}

### Per member and site: start and end day (1-based, NA if none) and dry-spell days
member_events <- function(rain, tiers) {
  nm <- dim(rain)[1]; ns <- dim(rain)[2]; nd <- dim(rain)[3]
  p <- tiers[1, ]
  start <- end <- matrix(NA_integer_, nm, ns)
  spell <- array(FALSE, c(nm, ns, nd))
  for (s in seq_len(ns)) for (m in seq_len(nm)) {
    r <- rain[m, s, ]
    ok <- onset_tier_ok(r, p$rain_mm, p$rain_days, p$first_day_wet, p$dry_mm, p$spell_days, p$horizon_days)
    hit <- which(ok[seq_len(min(nd, OUTLOOK_SEARCH_DAYS))])
    start[m, s] <- if (length(hit)) hit[1] else NA_integer_
    end[m, s] <- season_end_day(r)
    spell[m, s, ] <- in_dry_spell(r)
  }
  list(start = start, end = end, spell = spell)
}

### Per member and site: the quantities the outlook summarises
outlook_quantities <- function(ex, ev) {
  rain <- ex$rain; nm <- dim(rain)[1]; ns <- dim(rain)[2]; nd <- dim(rain)[3]
  week <- (seq_len(nd) - 1) %/% 7
  nw <- min(OUTLOOK_WEEKS, max(week[week * 7 + 7 <= nd]) + 1)  # full weeks only
  wk <- dry <- array(NA_real_, c(nm, ns, nw)); tot <- matrix(NA_real_, nm, ns)
  t_idx <- seq_len(nd); cap <- 7 * nw + 1
  for (s in seq_len(ns)) {
    r <- matrix(rain[, s, ], nm); r[is.na(r)] <- 0
    wk[, s, ] <- t(rowsum(t(r), week))[, seq_len(nw), drop = FALSE]
    st <- ev$start[, s]; en <- ev$end[, s]
    in_season <- outer(ifelse(is.na(st), nd + 1, st), t_idx, "<=") &
      outer(pmin(ifelse(is.na(en), cap, en), cap), t_idx, ">")
    sp <- matrix(ev$spell[, s, ], nm) & in_season
    dry[, s, ] <- (t(rowsum(t(sp * 1), week))[, seq_len(nw), drop = FALSE] > 0) * 1
    tot[, s] <- rowSums(r[, seq_len(7 * nw), drop = FALSE])  # rain over the weeks shown
  }
  list(start = ev$start, end = ev$end, weekly_rain = wk, dry_week = dry, total = tot,
       nw = nw, nd = nd, d0 = ex$d0)
}

### Weekly and site tables over the members, one row set per unit (site or district)
outlook_summary <- function(q) {
  nm <- nrow(q$total); nu <- ncol(q$total); nw <- q$nw; d0 <- q$d0
  qd <- function(v, p) if (all(is.na(v))) NA_real_ else
    round(stats::quantile(v, p, na.rm = TRUE, names = FALSE, type = 1))
  weekly <- vector("list", nu); site <- vector("list", nu)
  for (s in seq_len(nu)) {
    wk <- matrix(q$weekly_rain[, s, ], nm); st <- q$start[, s]; en <- q$end[, s]; tot <- q$total[, s]
    weekly[[s]] <- data.frame(
      site = s, week = seq_len(nw) - 1, week_start = d0 + 7 * (seq_len(nw) - 1),
      rain_p10 = apply(wk, 2, quantile, 0.1), rain_p50 = apply(wk, 2, median), rain_p90 = apply(wk, 2, quantile, 0.9),
      p_start = tabulate(factor((st - 1) %/% 7, levels = seq_len(nw) - 1), nw) / nm,
      p_end = tabulate(factor((en - 1) %/% 7, levels = seq_len(nw) - 1), nw) / nm,
      p_dry = colMeans(matrix(q$dry_week[, s, ], nm)))
    site[[s]] <- data.frame(
      site = s,
      start_p25 = d0 + qd(st, .25) - 1, start_p50 = d0 + qd(st, .5) - 1, start_p75 = d0 + qd(st, .75) - 1,
      p_no_start = mean(is.na(st)), p_start_first_week = mean(!is.na(st) & st <= 7),
      end_p25 = d0 + qd(en, .25) - 1, end_p50 = d0 + qd(en, .5) - 1, end_p75 = d0 + qd(en, .75) - 1,
      p_no_end = mean(is.na(en)),
      total_p10 = quantile(tot, .1), total_p50 = median(tot), total_p90 = quantile(tot, .9),
      total_to = d0 + 7 * nw - 1, last_day = d0 + q$nd - 1, n_members = nm)
  }
  list(weekly = do.call(rbind, weekly), site = do.call(rbind, site))
}

### Weekly and site tables of one export (shared by every run using it)
outlook_tables <- function(ex, tiers) {
  ev <- member_events(ex$rain, tiers)
  q <- outlook_quantities(ex, ev)
  c(outlook_summary(q), list(events = ev, quantities = q))
}

### Spatial aggregation over the points of a unit, within one member. Events
### (rains start/end day; NA = not within the window) are NA when at least
### half the points have none; yes/no values under "median" are 1 when more
### than half the points say yes, under "mean" the share that do
spatial_value <- function(x, how) if (how == "median") stats::median(x) else mean(x)
spatial_day <- function(x, how) {
  if (mean(is.na(x)) >= 0.5) return(NA_real_)
  if (how == "median") stats::median(c(x[!is.na(x)], rep(Inf, sum(is.na(x))))) else mean(x, na.rm = TRUE)
}
spatial_yesno <- function(x, how) if (how == "median") as.numeric(mean(x) > 0.5) else mean(x)

### Outlook quantities of the sites aggregated to units (group: unit per site, NA = left out)
aggregate_quantities <- function(q, group, how) {
  units <- sort(unique(stats::na.omit(group)))
  nm <- nrow(q$total); nw <- q$nw; nu <- length(units)
  out <- q
  out$start <- out$end <- out$total <- matrix(NA_real_, nm, nu)
  out$weekly_rain <- out$dry_week <- array(NA_real_, c(nm, nu, nw))
  for (u in seq_len(nu)) {
    s <- which(group == units[u])
    for (m in seq_len(nm)) {
      out$start[m, u] <- spatial_day(q$start[m, s], how)
      out$end[m, u] <- spatial_day(q$end[m, s], how)
      out$total[m, u] <- spatial_value(q$total[m, s], how)
      out$weekly_rain[m, u, ] <- apply(matrix(q$weekly_rain[m, s, ], length(s)), 2, spatial_value, how)
      out$dry_week[m, u, ] <- apply(matrix(q$dry_week[m, s, ], length(s)), 2, spatial_yesno, how)
    }
  }
  out$units <- units
  out
}

### Per site, planting date and member: rain and dry spell in the 30 days after planting
planting_quantities <- function(ex, ev, pdates) {
  rain <- ex$rain; nm <- dim(rain)[1]; nd <- dim(rain)[3]
  out <- lapply(seq_len(nrow(pdates)), function(k) {
    s <- pdates$site[k]; i <- as.integer(pdates$PDAT[k] - ex$d0) + 1
    if (i < 1 || i > nd) return(NULL)
    j <- seq.int(i, min(nd, i + OUTLOOK_AFTER_PLANTING - 1))
    r <- rain[, s, j, drop = FALSE]; r[is.na(r)] <- 0
    data.frame(site = s, PDAT = pdates$PDAT[k], member = seq_len(nm), rain30 = apply(r, 1, sum),
               dry30 = as.numeric(apply(ev$spell[, s, j, drop = FALSE], 1, any)), days_covered = length(j))
  })
  do.call(rbind, out)
}

### Planting table over the members, per unit (the "site" column) and planting date
planting_summary <- function(pq) {
  pq %>%
    dplyr::group_by(site, PDAT) %>%
    dplyr::summarise(rain30_p10 = quantile(rain30, .1), rain30_p50 = median(rain30),
                     rain30_p90 = quantile(rain30, .9), p_dry30 = mean(dry30),
                     days_covered = min(days_covered), .groups = "drop") %>%
    as.data.frame()
}

### Rain and dry-spell chance in the 30 days after each planting date of a run
outlook_planting <- function(ex, ev, pdates) planting_summary(planting_quantities(ex, ev, pdates))

### All three tables for one run, keyed to the store's XLAT/LONG
build_rain_outlook <- function(ex, tabs, options) {
  pts <- unique(options[, c("zone", "XLAT", "LONG")])
  # weather sites -> store points (same coordinates, 3 decimals)
  key_ex <- sprintf("%.3f_%.3f", ex$lat, ex$lon)
  key_pt <- sprintf("%.3f_%.3f", pts$XLAT, pts$LONG)
  site_map <- data.frame(site = seq_along(key_ex), key = key_ex)
  pts$site <- site_map$site[match(key_pt, site_map$key)]
  pts <- pts[!is.na(pts$site), ]
  pdates <- unique(merge(options[, c("XLAT", "LONG", "PDAT")], pts[, c("XLAT", "LONG", "site")]))
  pdates$PDAT <- as.Date(pdates$PDAT)
  join <- function(d) {
    d <- merge(pts, d, by = "site"); d$site <- NULL; d
  }
  list(weekly = join(tabs$weekly), site = join(tabs$site),
       planting = join(outlook_planting(ex, tabs$events, pdates)))
}

### Outlook of areas made of whole zones (every combination of the zones, or
### each zone and the country past 6 zones), aggregated straight from the
### points within each member. pts: XLAT, LONG, zone of the points used
area_outlook_tables <- function(ex, tabs, pts, how) {
  key_ex <- sprintf("%.3f_%.3f", ex$lat, ex$lon)
  pts$site <- match(sprintf("%.3f_%.3f", pts$XLAT, pts$LONG), key_ex)
  pts <- pts[!is.na(pts$site), ]
  zones <- sort(unique(pts$zone))
  areas <- if (length(zones) <= 6) unlist(lapply(seq_along(zones), function(k) combn(zones, k, simplify = FALSE)),
                                          recursive = FALSE) else c(as.list(zones), list(zones))
  out <- lapply(areas, function(a) {
    group <- rep(NA_character_, length(key_ex)); group[pts$site[pts$zone %in% a]] <- "area"
    sm <- outlook_summary(aggregate_quantities(tabs$quantities, group, how))
    lab <- paste(a, collapse = "|")
    list(weekly = cbind(area = lab, sm$weekly[, -1]),
         site = cbind(area = lab, n_points = sum(pts$zone %in% a), sm$site[, -1]))
  })
  list(weekly = do.call(rbind, lapply(out, `[[`, "weekly")), site = do.call(rbind, lapply(out, `[[`, "site")))
}
