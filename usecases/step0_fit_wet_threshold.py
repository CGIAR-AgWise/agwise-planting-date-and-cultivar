#!/usr/bin/env python
###############################################################################
# Script : step0_fit_wet_threshold.py
# Purpose: Step 0 of a usecase - fit the per-zone wet-day threshold
#          (bc_wet_threshold) before the first forecast run.
#          SEAS5 rain spreads drizzle over too many days, so the bias-corrected
#          members have too few long dry spells. Rain below t mm/day is set to
#          0 before QDM; t is fitted per admin-1 zone against CHIRPS v3:
#            1. points and cache domain as the pipeline builds them
#            2. fetch missing raw SEAS5 rain (one batched CDS request) and CHIRPS
#            3. for each candidate t: season QDM, each year left out of its own
#               calibration, then dry-spell statistics inside --window
#            4. per zone, the admissible t with the lowest error
#          Output: usecases/inputs/<ISO3>/wet_threshold_i<MM>__<use_case_name>/
#          (README.md, wet_threshold.yml, fit.csv, loyo.csv, fit_vs_threshold.png,
#          manifest.json). --write-config puts the block into the usecase YAML.
# Usage  : ~/agwise-datasourcing/envs/agwise_data/bin/python usecases/step0_fit_wet_threshold.py \
#            usecases/configs/RWA/<config>.yml [--window 10-01:01-31] [--write-config]
# Author : Alvaro Carmona-Cabrero
###############################################################################

import argparse
import json
import re
import subprocess
import time
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import numpy as np
import pandas as pd
import xarray as xr
import yaml
from scipy.stats import rankdata

from agwise_data import catalog, drivers, make_grid
from agwise_data import qc as ad_qc
from agwise_data.config import Config, region_domain_name, round_region_bbox
from agwise_data.drivers import seasonal as S
from agwise_data.forecast import DEFAULT_KIND

REPO = Path(__file__).resolve().parents[1]
INPUTS = REPO / "usecases" / "inputs"
VAR, OBS_SOURCE = "PRCP", "chirps_v3"
DRY_MM = 1.0                 # a dry day for the spell statistics
BUFFER_DEG = 0.5             # run_datasourcing_export.R buffer_deg
CDS_MAX_QUEUED = 2           # CDS rejects more queued requests per dataset


def log(*a):
    print(datetime.now().strftime("%H:%M:%S"), *a, flush=True)


# --- 1. Points and cache domain ---------------------------------------------
def usecase_points(uc):
    pts = make_grid(country=uc["country_code"], admin_level=0, res_km=uc.get("resolution_km", 5),
                    tag_admin_level=1).reset_index(drop=True)
    if uc.get("zones"):
        pts = pts[pts["NAME_1"].isin(uc["zones"])].reset_index(drop=True)
    return pts


def cache_domain(pts):
    b = [pts.lon.min() - BUFFER_DEG, pts.lat.min() - BUFFER_DEG,
         pts.lon.max() + BUFFER_DEG, pts.lat.max() + BUFFER_DEG]
    return region_domain_name(round_region_bbox(b))


# --- 2. Fetch -----------------------------------------------------------------
def cds_client():
    import cdsapi
    from ecmwf.datastores import Client
    c = cdsapi.Client(quiet=True)
    return Client(url=c.url, key=c.key)


def wait_for_slot(client, dataset, poll_s=300):
    """Block until the account has a free queue slot for the dataset."""
    said = False
    while True:
        try:
            jobs = client.get_jobs(status=["accepted", "running"], limit=100).json.get("jobs", [])
            n = sum(1 for j in jobs if j.get("processID") in (dataset, None))
        except Exception as e:  # noqa: BLE001 - a failed listing must not stop the fetch
            log("CDS job listing failed:", e)
            n = CDS_MAX_QUEUED
        if n < CDS_MAX_QUEUED:
            return
        if not said:
            log(f"CDS queue full for {dataset} ({n} jobs) - waiting")
            said = True
        time.sleep(poll_s)


def fetch_seas5(conf, dom, init, years):
    """Missing years in one CDS request, split into the driver's per-year cache files."""
    drv = drivers.get_driver(catalog.get_entry("seas5"), conf)
    todo = [y for y in years if not conf.seasonal_path("seas5", dom, VAR, init, y).exists()]
    if not todo:
        return
    access = S.primary_access(drv.entry, "cds")
    spec = S.variable_spec("seas5", VAR)
    w, s, e, n = conf.bbox_for(dom)
    request = {"originating_centre": access["originating_centre"], "system": access["system"],
               "variable": [spec["source_name"]], "year": [str(y) for y in todo],
               "month": [f"{init:02d}"], "day": ["01"],
               "leadtime_hour": [str(24 * k) for k in range(1, S.MAX_LEAD_DAYS + 1)],
               "data_format": "netcdf", "area": [n, w, s, e]}
    client = cds_client()
    cost = client.estimate_costs(access["dataset"], request)
    if cost["cost"] > cost["limit"]:
        raise SystemExit(f"CDS request too large ({cost}); fetch fewer years")
    wait_for_slot(client, access["dataset"])
    log(f"SEAS5 {VAR} i{init:02d}: requesting {len(todo)} years from CDS")
    remote = client.submit(access["dataset"], request)
    while remote.status not in ("successful", "failed", "rejected", "dismissed", "deleted"):
        time.sleep(300)
    if remote.status != "successful":
        raise SystemExit(f"CDS job {remote.request_id} {remote.status}")
    batch = conf.raw_dir("seas5") / f"seas5_{VAR}_i{init:02d}_{todo[0]}-{todo[-1]}_{dom}.nc"
    batch.parent.mkdir(parents=True, exist_ok=True)
    remote.download(str(batch))
    with xr.open_dataset(batch) as ds:
        full = ds.load()

    # each year goes through the driver itself, as if fetched alone
    from agwise_data import cds as agcds
    real = agcds.retrieve

    def slice_year(dataset, req, target, **kw):
        y = int(req["year"][0])
        k = np.where(full["forecast_reference_time"].dt.year.values == y)[0]
        if len(k) != 1:
            raise RuntimeError(f"year {y} not in the CDS batch")
        full.isel(forecast_reference_time=slice(k[0], k[0] + 1)).to_netcdf(target)
        return Path(target)

    agcds.retrieve = slice_year
    try:
        for y in todo:
            drv.ensure_seasonal(VAR, init, y, dom)
    finally:
        agcds.retrieve = real
    if not conf.keep_raw:
        batch.unlink(missing_ok=True)


def fetch_obs(conf, dom, years):
    drv = drivers.get_driver(catalog.get_entry(OBS_SOURCE), conf)
    for y in years:
        if not conf.harmonized_path(OBS_SOURCE, dom, VAR, y).exists():
            log(f"CHIRPS {y}")
            drv.ensure_daily_year(VAR, y, dom)


# --- Cubes at the points (as forecast_to_dssat feeds each WTH file) ----------
def build_cubes(conf, dom, pts, init, years):
    obs_years = sorted({y + d for y in years for d in (0, 1)})
    parts = []
    for y in obs_years:
        with xr.open_dataset(conf.harmonized_path(OBS_SOURCE, dom, VAR, y)) as ds:
            parts.append(ds[VAR].load())
    obs, _ = ad_qc.apply(xr.concat(parts, "time"), VAR, "warn")
    # each point takes its nearest CHIRPS pixel; SEAS5 is interpolated to that pixel
    sel = obs.sel(lon=xr.DataArray(pts.lon.values, dims="point"),
                  lat=xr.DataArray(pts.lat.values, dims="point"), method="nearest")
    ilon, ilat = xr.DataArray(sel.lon.values, dims="point"), xr.DataArray(sel.lat.values, dims="point")
    obs_pts = sel.drop_vars(["lon", "lat"]).transpose("time", "point")

    raws = []
    for y in years:
        with xr.open_dataset(conf.seasonal_path("seas5", dom, VAR, init, y)) as ds:
            da = ds[VAR].load()
        da, _ = ad_qc.apply(da, VAR, "warn")
        lin = da.interp(lon=ilon, lat=ilat, method="linear")
        if bool(np.isnan(lin).any()):
            lin = lin.fillna(da.sel(lon=ilon, lat=ilat, method="nearest"))
        raws.append(lin.drop_vars(["lon", "lat"], errors="ignore"))
    n_lead = min(r.sizes["time"] for r in raws)
    n_mem = min(r.sizes["member"] for r in raws)
    raw = np.stack([r.isel(time=slice(0, n_lead), member=slice(0, n_mem))
                    .transpose("member", "time", "point").values for r in raws]).astype("float64")
    obs_season = np.stack([obs_pts.reindex(time=pd.date_range(f"{y}-{init:02d}-01", periods=n_lead)).values
                           for y in years]).astype("float64")
    return raw, obs_season          # (year, member, lead, point), (year, lead, point)


# --- 3. QDM with the threshold (agwise_data forecast._bias_correct_cube_vectorized) ---
def quantile_lookup(sorted_dist, n_valid, tau):
    idx = tau * (np.maximum(n_valid, 1)[None, :] - 1)
    lo, hi = np.floor(idx).astype(np.int64), np.ceil(idx).astype(np.int64)
    a = np.take_along_axis(sorted_dist, lo, axis=0)
    b = np.take_along_axis(sorted_dist, hi, axis=0)
    return a + (idx - lo) * (b - a)


def qdm_points(fcst, hind, obs, kind):
    tau = np.clip(rankdata(fcst, method="average", axis=0) / (fcst.shape[0] + 1), 1e-6, 1 - 1e-6)
    obs, hind = np.sort(obs, axis=0), np.sort(hind, axis=0)
    obs_q = quantile_lookup(obs, np.isfinite(obs).sum(0), tau)
    hind_q = quantile_lookup(hind, np.isfinite(hind).sum(0), tau)
    with np.errstate(divide="ignore", invalid="ignore"):
        ratio = np.where(hind_q > 1e-9, fcst / hind_q, 1.0)
    out = np.maximum(np.where(np.isfinite(obs_q * ratio), obs_q * ratio, obs_q), 0.0)
    valid = np.isfinite(obs).any(0) & np.isfinite(fcst).any(0)
    return np.where(valid[None, :], out, np.nan)


def bc_loyo(raw, obs_season, t, chunk=250):
    """Season QDM per year, that year left out of the calibration sample."""
    assert DEFAULT_KIND[VAR] == "multiplicative"
    x = np.where(raw < t, 0.0, raw) if t > 0 else raw
    Y, M, T, P = x.shape
    out = np.full(x.shape, np.nan, dtype="float32")
    for i in range(Y):
        keep = np.arange(Y) != i
        hind = x[keep].reshape(-1, P)
        obs = obs_season[keep].reshape(-1, P)
        fc = x[i].reshape(M * T, P)
        for p0 in range(0, P, chunk):
            s = slice(p0, min(p0 + chunk, P))
            out[i, :, :, s] = qdm_points(fc[:, s], hind[:, s], obs[:, s], "multiplicative").reshape(M, T, -1)
    return out


# --- Dry-spell statistics and the choice of t --------------------------------
def longest_run(dry):
    run = np.zeros(dry.shape[:-1], np.int16)
    best = np.zeros_like(run)
    for k in range(dry.shape[-1]):
        run = (run + 1) * dry[..., k]
        np.maximum(best, run, out=best)
    return best


def stats(x, idx, lengths):
    """Per year (axis 0) over points idx (and members); x = (year, [member,] lead, point)."""
    x = np.moveaxis(x, -1, -2)[..., idx, :]          # -> (year, [member,] point, lead)
    dry = x < DRY_MM
    L = longest_run(dry)
    ax = tuple(range(1, L.ndim))
    out = {f"s{k}": (L >= k).mean(axis=ax) for k in lengths}
    out["dry"] = dry.mean(axis=ax + (L.ndim,))
    out["nodry"] = (~dry.any(-1)).mean(axis=ax)
    out["total"] = np.nansum(x, -1).mean(axis=ax)
    return out


def mean_over(s, sel):
    return {k: v[sel].mean() for k, v in s.items()}


def loss(f, o, lengths):
    return sum(abs(f[f"s{k}"] - o[f"s{k}"]) / max(o[f"s{k}"], 1e-6) for k in lengths) + \
        abs(f["dry"] - o["dry"]) / o["dry"]


def pick(fstat, ostat, zone, sel, grid, lengths, total_tol, max_nodry):
    """Lowest-loss admissible t over the years in sel; 0 when none qualifies."""
    o = mean_over(ostat[zone], sel)
    base_nodry = mean_over(fstat[0.0][zone], sel)["nodry"]
    best, best_l = 0.0, np.inf
    for t in grid:
        f = mean_over(fstat[t][zone], sel)
        if abs(100 * (f["total"] / o["total"] - 1)) > total_tol or f["nodry"] - base_nodry > max_nodry:
            continue
        l = loss(f, o, lengths)
        if l < best_l:
            best, best_l = t, l
    return best


# --- Usecase YAML ---------------------------------------------------------------
def yaml_item(z, t):
    item = f"{z}={t:g}"
    return f'"{item}"' if z.startswith("*") else item   # a bare * starts a YAML alias


def write_config(path, table):
    """Replace (or append) the bc_wet_threshold block, keeping the rest of the file."""
    lines = Path(path).read_text().splitlines()
    out, skip = [], False
    for ln in lines:
        if re.match(r"^bc_wet_threshold\s*:", ln):
            skip = True
            continue
        if skip and re.match(r"^\s+-", ln):
            continue
        skip = False
        out.append(ln)
    out.append("bc_wet_threshold:                  # per-zone wet-day threshold (mm) applied before QDM "
               "(usecases/step0_fit_wet_threshold.py)")
    out += [f"  - {yaml_item(z, t)}" for z, t in table.items()]
    Path(path).write_text("\n".join(out) + "\n")


def default_window(init):
    """Second to fifth month of the forecast (Nov init -> 12-01:03-31)."""
    m0 = init % 12 + 1
    m1 = (init + 3) % 12 + 1
    last = (date(2001 + (m1 == 12), m1 % 12 + 1, 1) - timedelta(1)).day
    return f"{m0:02d}-01:{m1:02d}-{last:02d}"


def main():
    ap = argparse.ArgumentParser(description="Fit the per-zone wet-day threshold for a usecase")
    ap.add_argument("usecase", help="usecases/configs/<ISO3>/<config>.yml")
    ap.add_argument("--init", type=int, help="forecast init month (default: season_start_month - lead_months)")
    ap.add_argument("--window", help="MM-DD:MM-DD scored (default: 2nd-5th forecast month)")
    ap.add_argument("--calib-years", type=int, nargs=2, default=[1993, 2016],
                    help="production QDM calibration years")
    ap.add_argument("--grid", type=float, nargs="+", default=[0, 0.5, 1, 1.5, 2, 2.5, 3, 4, 5, 6])
    ap.add_argument("--lengths", type=int, nargs="+", default=[7, 10, 14], help="dry-spell lengths (days)")
    ap.add_argument("--total-tol", type=float, default=10.0, help="max |window total bias| (%%)")
    ap.add_argument("--max-nodry", type=float, default=0.01,
                    help="max rise in the share of member-seasons with no dry day")
    ap.add_argument("--min-points", type=int, default=20,
                    help="zones with fewer points get the all-points value (the '*' row)")
    ap.add_argument("--no-fetch", action="store_true", help="stop if data is missing")
    ap.add_argument("--write-config", action="store_true", help="write the block into the usecase YAML")
    a = ap.parse_args()

    uc = yaml.safe_load(open(a.usecase))
    init = a.init or (int(uc["season_start_month"]) - int(uc.get("lead_months", 0)) - 1) % 12 + 1
    window = a.window or default_window(init)
    years = list(range(a.calib_years[0], a.calib_years[1] + 1))
    grid = sorted({0.0, *map(float, a.grid)})
    lengths = tuple(a.lengths)
    conf = Config.load()

    pts = usecase_points(uc)
    dom = cache_domain(pts)
    zones = {z: np.where(pts.NAME_1.values == z)[0] for z in sorted(pts.NAME_1.dropna().unique())}
    log(f"{uc['country_code']}: {len(pts)} points, domain {dom}, init {init}, window {window}")
    log("points per zone:", {z: len(i) for z, i in zones.items()})

    miss_s5 = [y for y in years if not conf.seasonal_path("seas5", dom, VAR, init, y).exists()]
    obs_years = sorted({y + d for y in years for d in (0, 1)})
    miss_obs = [y for y in obs_years if not conf.harmonized_path(OBS_SOURCE, dom, VAR, y).exists()]
    log(f"missing: SEAS5 {len(miss_s5)} years, CHIRPS {len(miss_obs)} years")
    if (miss_s5 or miss_obs) and a.no_fetch:
        raise SystemExit("data missing and --no-fetch given")
    fetch_obs(conf, dom, miss_obs)
    fetch_seas5(conf, dom, init, miss_s5)

    raw, obs = build_cubes(conf, dom, pts, init, years)
    log(f"cubes: raw {raw.shape}, obs {obs.shape}")
    (m0, d0), (m1, d1) = [tuple(int(v) for v in s.split("-")) for s in window.split(":")]
    md = [(d.month, d.day) for d in pd.date_range(f"2001-{init:02d}-01", periods=raw.shape[2])]
    W = slice(md.index((m0, d0)), md.index((m1, d1)) + 1)

    small = [z for z, i in zones.items() if len(i) < a.min_points]
    groups = {z: i for z, i in zones.items() if z not in small}
    if small:
        groups["*"] = np.arange(len(pts))
    ostat = {g: stats(obs[..., W, :], i, lengths) for g, i in groups.items()}
    fstat = {}
    for t in grid:
        x = bc_loyo(raw, obs, t)[..., W, :]
        fstat[t] = {g: stats(x, i, lengths) for g, i in groups.items()}
        log(f"t = {t:g} mm done")

    allyears = np.ones(len(years), bool)
    table = {g: pick(fstat, ostat, g, allyears, grid, lengths, a.total_tol, a.max_nodry) for g in groups}
    loyo = pd.DataFrame([dict(year=y, zone=g, t_mm=pick(fstat, ostat, g, np.arange(len(years)) != k, grid,
                                                         lengths, a.total_tol, a.max_nodry))
                         for g in groups for k, y in enumerate(years)])
    rows = []
    for g in groups:
        o = mean_over(ostat[g], allyears)
        base_nodry = mean_over(fstat[0.0][g], allyears)["nodry"]
        rows.append(dict(zone=g, source="CHIRPS", t_mm=np.nan, **{f"spell_ge{k}": o[f"s{k}"] for k in lengths},
                         dry_days=o["dry"], nodry_share=o["nodry"], window_total_mm=o["total"]))
        for t in grid:
            f = mean_over(fstat[t][g], allyears)
            bias = 100 * (f["total"] / o["total"] - 1)
            rows.append(dict(zone=g, source="SEAS5 QDM", t_mm=t, **{f"spell_ge{k}": f[f"s{k}"] for k in lengths},
                             dry_days=f["dry"], nodry_share=f["nodry"], window_total_mm=f["total"],
                             total_bias_pct=bias, loss=loss(f, o, lengths),
                             admissible=abs(bias) <= a.total_tol and f["nodry"] - base_nodry <= a.max_nodry,
                             chosen=t == table[g]))
    fit = pd.DataFrame(rows)

    out = INPUTS / uc["country_code"] / f"wet_threshold_i{init:02d}__{uc['use_case_name']}"
    out.mkdir(parents=True, exist_ok=True)
    block = "bc_wet_threshold:\n" + "".join(f"  - {yaml_item(z, t)}\n" for z, t in table.items())
    (out / "wet_threshold.yml").write_text(block)
    fit.to_csv(out / "fit.csv", index=False)
    loyo.to_csv(out / "loyo.csv", index=False)

    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    f, axs = plt.subplots(1, 3, figsize=(13, 3.4))
    sf = fit[fit.source != "CHIRPS"]
    for g in groups:
        d = sf[sf.zone == g]
        axs[0].plot(d.t_mm, d.loss, "o-", label=f"{g} (t = {table[g]:g})")
        axs[1].plot(d.t_mm, d.total_bias_pct, "o-")
        axs[2].plot(d.t_mm, d.nodry_share * 100, "o-")
    axs[1].axhspan(-a.total_tol, a.total_tol, color="grey", alpha=.15, lw=0)
    for ax, lab in zip(axs, ("Error vs CHIRPS (sum of relative errors)", f"Rain total bias in {window} (%)",
                             "Member-seasons with no dry day (%)")):
        ax.set_xlabel("Threshold t (mm/day, raw SEAS5)")
        ax.set_ylabel(lab)
    axs[0].legend(fontsize=7)
    f.suptitle(f"{uc['country_code']} init {init}: wet-day threshold fit, {years[0]}-{years[-1]}", fontsize=10)
    f.tight_layout()
    f.savefig(out / "fit_vs_threshold.png", dpi=150)
    plt.close(f)

    stable = {g: f"{(loyo.t_mm[loyo.zone == g] == t).mean():.0%}" for g, t in table.items()}
    (out / "README.md").write_text(
        f"# Wet-day threshold: {uc['country_code']} init {init} ({uc['use_case_name']})\n\n"
        f"Usecase block (all years {years[0]}-{years[-1]}):\n\n```\n{block}```\n\n"
        f"- {len(pts)} points ({uc.get('resolution_km', 5)} km), cache domain {dom}, "
        f"{raw.shape[1]} hindcast members, score window {window}.\n"
        f"- Raw SEAS5 rain < t set to 0, then season QDM against CHIRPS v3, each year left out of its own "
        f"calibration. Candidates {grid} mm.\n"
        f"- Error inside the window vs CHIRPS: shares of point-member-seasons with a dry run (< {DRY_MM:g} mm) "
        f"of >= {', '.join(map(str, lengths))} days, plus the dry-day share (sum of relative errors).\n"
        f"- A t is ruled out when the window rain total moves by more than {a.total_tol:g}% or the share of "
        f"member-seasons with no dry day rises by more than {a.max_nodry:g}. No admissible t -> 0.\n"
        + (f"- Zones with fewer than {a.min_points} points ({', '.join(small)}) take the '*' row, "
           f"fitted on all points.\n" if small else "")
        + f"- Same t chosen when each year is left out of the choice (loyo.csv): "
        f"{', '.join(f'{z} {v}' for z, v in stable.items())}.\n\n"
        "Files: `wet_threshold.yml` (the block), `fit.csv` (statistics per zone and t, CHIRPS rows), "
        "`loyo.csv` (t chosen without each year), `fit_vs_threshold.png`.\n")
    commit = subprocess.run(["git", "-C", str(REPO), "rev-parse", "--short", "HEAD"],
                            capture_output=True, text=True).stdout.strip()
    (out / "manifest.json").write_text(json.dumps(dict(
        usecase=str(a.usecase), country=uc["country_code"], init=init, window=window,
        calib_years=a.calib_years, grid_mm=grid, lengths=list(lengths), total_tol_pct=a.total_tol,
        max_nodry=a.max_nodry, min_points=a.min_points, domain=dom, n_points=len(pts),
        small_zones=small, table=table, git_commit=commit,
        created=datetime.now(timezone.utc).isoformat(timespec="seconds")), indent=2))

    pd.set_option("display.width", 200)
    print(fit.round(3).to_string(index=False))
    print(f"\n{block}\nResults: {out}")
    if a.write_config:
        write_config(a.usecase, table)
        log(f"written into {a.usecase}")


if __name__ == "__main__":
    main()
