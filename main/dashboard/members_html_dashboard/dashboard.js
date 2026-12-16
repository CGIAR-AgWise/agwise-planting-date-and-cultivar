// Members dashboard, browser version of members_dashboard_app/app.R for one run.
// Data: the JSON block written by build_members_html_dashboard.R (option
// statistics, member yields, season outlook, district and region tables).
(function () {
  "use strict";
  const D = JSON.parse(document.getElementById("dashboard-data").textContent);
  const DAY = 86400000;
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const fmtD = (d) => { const x = new Date(d * DAY); return x.getUTCDate() + " " + MONTHS[x.getUTCMonth()]; };
  const ms = (d) => d * DAY;
  const kg = (x) => (x == null || isNaN(x)) ? "-" : Math.round(x).toLocaleString("en-US");
  const pct = (x) => Math.round(100 * x);
  const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
  const shortZone = (z) => z.replace(/ Region$/, "");
  const median = (a) => { const s = a.filter((v) => v != null && !isNaN(v)).sort((x, y) => x - y);
    if (!s.length) return NaN; const k = (s.length - 1) / 2; return (s[Math.floor(k)] + s[Math.ceil(k)]) / 2; };

  // ------------------------------------------------------------------ constants
  // short: one plain phrase; about: the same in simple statistical terms ({n} = forecast members,
  // {k} = the worst 10% of them); yield/yield_label: the yield shown on the yield map and box plots
  const STRATEGIES = {
    yield_max: { label: "Yield-maximising farmer", short: "the biggest harvest on average", metric: "mean",
                 metric_label: "Mean yield (kg/ha)", yield: "mean", yield_label: "Mean yield (kg/ha)",
                 keys: [["mean", -1], ["p10", -1]],
                 about: "the option with the highest average (mean) yield over the {n} forecasts." },
    careful: { label: "Careful farmer", short: "a good harvest even in a 1-in-10 bad year", metric: "p10",
               metric_label: "P10 yield (kg/ha)", yield: "p10", yield_label: "P10 yield (kg/ha)",
               keys: [["p10", -1], ["mean", -1]],
               about: "the option with the highest 10th-percentile yield (P10): the yield that 9 out of 10 forecasts reach or exceed." },
    expected_shortfall: { label: "Expected-shortfall farmer", short: "the best harvest across the worst years", metric: "es10",
                          metric_label: "Mean of worst 10% (kg/ha)", yield: "es10", yield_label: "Mean of worst 10% (kg/ha)",
                          keys: [["es10", -1], ["mean", -1]],
                          about: "the option with the highest average yield over the worst 10% of the forecasts (the worst {k} of {n})." },
    safety_first: { label: "Safety-first farmer", short: "as few poor harvests as possible", metric: "p_shortfall",
                    metric_label: "Chance of a poor season (%)", yield: "mean", yield_label: "Mean yield (kg/ha)",
                    keys: [["p_shortfall", 1], ["mean", -1]],
                    about: "a poor season is a forecast whose yield is below 50% of the location's best median yield (the highest " +
                           "median yield among its options). The option with the lowest share of poor seasons over the {n} forecasts " +
                           "wins; ties go to the higher average yield." },
  };
  const SIDES = { L: "Left", R: "Right" };
  const SIDE_COLORS = { L: "#2a78d6", R: "#eb6834" };
  // Fill of the bars of each side in the regional plots: left solid, right hatched
  const SIDE_PATTERN = { shape: { L: "", R: "/" }, fillmode: "overlay", fgcolor: "#ffffff", fgopacity: 0.85, size: 7, solidity: 0.35 };
  const AGREEMENT = [["Same option", "#c8c8c8"], ["Same cultivar, other date", "#eda100"], ["Other cultivar", "#e34948"]];
  const OL_COLORS = { start: "#1baf7a", stop: "#eda100", rain: "#2a78d6", dry: "#eb6834" };
  const MAX_RANK = 8;
  const MARKS = { yield_max: ["star", "#2a78d6", "mean"], careful: ["diamond", "#eb6834", "p10"],
                  expected_shortfall: ["square", "#1baf7a", "es10"], safety_first: ["triangle-up", "#6250d6", "mean"] };
  const PALETTES = {
    pdat: ["#313695", "#4575b4", "#74add1", "#abd9e9", "#e0f3f8", "#ffffbf", "#fee090", "#fdae61", "#f46d43", "#d73027", "#a50026"],
    yield: ["#ffffcc", "#ffeda0", "#fed976", "#feb24c", "#fd8d3c", "#fc4e2a", "#e31a1c", "#bd0026", "#800026"],
    reds: ["#fff5f0", "#fee0d2", "#fcbba1", "#fc9272", "#fb6a4a", "#ef3b2c", "#cb181d", "#a50f15", "#67000d"],
    purples: ["#fcfbfd", "#efedf5", "#dadaeb", "#bcbddc", "#9e9ac8", "#807dba", "#6a51a3", "#54278f", "#3f007d"],
    start: ["#fde725", "#b5de2b", "#6ece58", "#35b779", "#1f9e89", "#26828e", "#31688e", "#3e4989", "#482878", "#440154"],
  };
  const CV = D.cultivars;
  const CV_COLORS = D.cultivar_colors;

  function scale(stops, lo, hi) {
    const rgb = stops.map((h) => [1, 3, 5].map((k) => parseInt(h.slice(k, k + 2), 16)));
    const f = (v) => {
      if (v == null || isNaN(v)) return "transparent";
      let t = hi > lo ? (v - lo) / (hi - lo) : 0.5;
      t = Math.min(1, Math.max(0, t)) * (rgb.length - 1);
      const i = Math.min(rgb.length - 2, Math.floor(t)), u = t - i;
      const c = rgb[i].map((x, k) => Math.round(x + (rgb[i + 1][k] - x) * u));
      return "rgb(" + c.join(",") + ")";
    };
    f.stops = stops; f.lo = lo; f.hi = hi;
    return f;
  }

  // ------------------------------------------------------------------ data prep
  const UNIT_KEYS = Object.keys(D.units);
  const HOWS = [...new Set(UNIT_KEYS.filter((k) => k.includes("/")).map((k) => k.split("/")[0]))];
  const AREA_HOWS = [...new Set(Object.keys(D.areas).map((k) => k.split("/")[0]))];
  const key = (lat, lon) => lat.toFixed(4) + "_" + lon.toFixed(4);

  for (const name of UNIT_KEYS) {
    const u = D.units[name];
    u.name = name;
    u.district = name !== "points";
    u.nLoc = u.locs.lat.length;
    u.nOpt = u.opt.loc.length;
    u.keys = u.locs.lat.map((la, i) => key(la, u.locs.lon[i]));
    u.locOf = new Map(u.keys.map((k, i) => [k, i]));
    u.locOpts = Array.from({ length: u.nLoc }, () => []);
    u.opt.loc.forEach((l, i) => u.locOpts[l].push(i));
    const group = (tab) => {
      const out = Array.from({ length: u.nLoc }, () => []);
      if (tab) tab.loc.forEach((l, i) => out[l].push(i));
      return out;
    };
    u.siteOf = group(u.site); u.weekOf = group(u.weekly); u.plantOf = group(u.planting);
    const p = u.opt.pdat;
    u.pdatRange = [Math.min(...p), Math.max(...p)];
    u.maxWeek = Math.max(...u.opt.week);
    const vals = [].concat(u.opt.mean, u.opt.p10, u.opt.es10).filter((v) => v != null);
    u.yieldRange = [Math.min(...vals), Math.max(...vals)];
  }
  function yields(u) {
    if (!u.Y) {
      const bin = atob(u.yields), buf = new ArrayBuffer(bin.length), b = new Uint8Array(buf);
      for (let i = 0; i < bin.length; i++) b[i] = bin.charCodeAt(i);
      u.Y = u.yields_bytes === 4 ? new Int32Array(buf) : new Int16Array(buf);
    }
    return u.Y;
  }
  const districtFeature = new Map();
  if (D.geo.districts) for (const f of D.geo.districts.features) districtFeature.set(f.properties.district, f);

  // ------------------------------------------------------------------ state + controls
  const S = { strat: { L: "yield_max", R: "careful" }, unit: "points", how: HOWS[0] || null, zones: new Set(D.zones),
              mask: false, dateMode: "all", pdate: null, pweek: 0, rank: 1, clicked: null, tab: "rec" };
  const $ = (id) => document.getElementById(id);
  function radios(el, name, choices, selected, onChange) {
    el.innerHTML = choices.map(([v, l]) =>
      `<label><input type="radio" name="${name}" value="${esc(v)}"${String(v) === String(selected) ? " checked" : ""}> ${esc(l)}</label>`).join("");
    el.querySelectorAll("input").forEach((i) => i.addEventListener("change", () => onChange(i.value)));
  }
  const ds = () => S.unit === "points" ? D.units.points
    : (D.units[S.how + "/" + (S.mask ? "crop_mask" : "all")] || D.units[S.how + "/all"]);
  const districtMode = () => S.unit === "districts";
  // The rains start is searched from the forecast start: when most forecasts start them in its first
  // week, the rains are likely already under way and the start quartiles are cut off
  const UNDERWAY_SHARE = 0.5;
  const underway = (p) => p != null && p >= UNDERWAY_SHARE;
  // Onset-based runs: a district date is the median of its points' dates for that planting week
  const relDist = (u) => D.info.rel_weeks && !!u.district;
  const dateText = (u, i) => fmtD(u.opt.pdat[i]);
  const unitWord = () => districtMode() ? "districts" : "locations";
  const strat = (s) => STRATEGIES[S.strat[s]];

  function initControls() {
    const info = D.info;
    $("page-title").textContent = `${info.country} ${info.crop.toLowerCase()}: planting-date and cultivar recommendations from forecast members`;
    $("page-sub").textContent = `Forecast of ${info.init} · ${info.n_members} members · built ${info.built}`;
    $("about-run").textContent = info.run_description;
    $("about-wet").textContent = info.wet_sentence || "";
    $("run-footer").textContent = `Run name: ${info.run}`;
    const nm = info.n_members, worst = Math.ceil(0.1 * nm);
    $("about-strategies").innerHTML = Object.values(STRATEGIES).map((st) => `<li><b>${esc(st.label.replace(" farmer", ""))}: </b>` +
      `aims for ${esc(st.short)}. In statistical terms: ${esc(st.about.replace(/\{n\}/g, nm).replace(/\{k\}/g, worst))}</li>`).join("");
    const sc = Object.entries(STRATEGIES).map(([k, v]) => [k, v.label]);
    for (const s of ["L", "R"]) radios($("strat-" + s), "strat-" + s, sc, S.strat[s], (v) => { S.strat[s] = v; update(); });
    if (HOWS.length) {
      radios($("unit"), "unit", [["points", "Points"], ["districts", "Districts"]], S.unit, (v) => {
        S.unit = v; S.clicked = null; $("how-control").classList.toggle("hidden", v !== "districts" || HOWS.length < 2);
        $("unit-note").classList.toggle("hidden", v !== "districts"); resetDateControls(); update(); updatePoint();
      });
      $("how").innerHTML = HOWS.map((h) => `<option>${h}</option>`).join("");
      $("how").addEventListener("change", (e) => { S.how = e.target.value; S.clicked = null; update(); updatePoint(); });
      $("unit-note").textContent = `District values: for each forecast member, the ${HOWS[0]} over the district's points ` +
        "(crop-mask points only when the crop mask is ticked); every statistic, chance and ranking is then worked out " +
        "from those district values, as for a single point." + (D.info.rel_weeks
        ? " The rains start on different dates across a district, so its points are compared by planting week " +
          "(first, second, ... date at each point); district dates are approximate: the median of its points' " +
          "dates for that week." : "");
    } else $("unit-control").classList.add("hidden");
    $("zones").innerHTML = D.zones.map((z) => `<label><input type="checkbox" value="${esc(z)}" checked> ${esc(z)}</label>`).join("");
    $("zones").querySelectorAll("input").forEach((i) => i.addEventListener("change", () => {
      i.checked ? S.zones.add(i.value) : S.zones.delete(i.value); update();
    }));
    $("mask").addEventListener("change", (e) => { S.mask = e.target.checked; if (districtMode()) S.clicked = null; update(); updatePoint(); });
    radios($("date-mode"), "date-mode", [["all", "Best over all dates"], ["calendar", "Calendar week"], ["week", "Weeks after first date"]],
           S.dateMode, (v) => { S.dateMode = v; $("pdate-box").classList.toggle("hidden", v !== "calendar");
                                $("pweek-box").classList.toggle("hidden", v !== "week"); update(); });
    $("pdate").addEventListener("input", (e) => { S.pdate = +e.target.value; $("pdate-label").textContent = fmtD(S.pdate); update(); });
    $("pweek").addEventListener("input", (e) => { S.pweek = +e.target.value; $("pweek-label").textContent = S.pweek; update(); });
    resetDateControls();
    document.querySelectorAll(".tab").forEach((b) => b.addEventListener("click", () => {
      document.querySelectorAll(".tab").forEach((x) => x.classList.toggle("active", x === b));
      S.tab = b.dataset.tab;
      $("tab-rec").classList.toggle("hidden", S.tab !== "rec");
      $("tab-outlook").classList.toggle("hidden", S.tab !== "outlook");
      update();
    }));
    $("clear-point").addEventListener("click", () => { S.clicked = null; update(); updatePoint(); });
  }
  function resetDateControls() {
    const u = ds(), r = u.pdatRange;
    const pd = $("pdate"); pd.min = r[0]; pd.max = Math.max(r[0], r[1] - 6); pd.value = S.pdate = r[0];
    $("pdate-label").textContent = fmtD(S.pdate);
    const pw = $("pweek"); pw.min = 0; pw.max = u.maxWeek; pw.value = S.pweek = 0; $("pweek-label").textContent = "0";
  }

  // ------------------------------------------------------------------ view: filter + rank
  function rankLists(u, lists) {
    const R = {};
    for (const [id, st] of Object.entries(STRATEGIES)) {
      const r = new Int16Array(u.nOpt);
      for (const list of lists) {
        list.slice().sort((a, b) => {
          for (const [k, dir] of st.keys) { const d = (u.opt[k][a] - u.opt[k][b]) * dir; if (d) return d; }
          return a - b;
        }).forEach((i, j) => { r[i] = j + 1; });
      }
      R[id] = r;
    }
    return R;
  }
  function computeView() {
    const u = ds(), o = u.opt;
    const byLoc = new Map();
    for (let l = 0; l < u.nLoc; l++) {
      if (!S.zones.has(D.zones[u.locs.zone[l]]) || (S.mask && !u.locs.mask[l])) continue;
      let list = u.locOpts[l];
      if (S.dateMode === "calendar") list = list.filter((i) => o.pdat[i] >= S.pdate && o.pdat[i] <= S.pdate + 6);
      else if (S.dateMode === "week") list = list.filter((i) => o.week[i] === S.pweek);
      if (list.length) byLoc.set(l, list);
    }
    const R = rankLists(u, [...byLoc.values()]);
    let maxRank = 1;
    byLoc.forEach((list) => { maxRank = Math.max(maxRank, list.length); });
    const nRank = Math.min(MAX_RANK, maxRank);
    if (S.rank > nRank) S.rank = 1;
    const shown = {}, recs = [];
    for (const s of ["L", "R"]) shown[s] = [];
    byLoc.forEach((list, l) => {
      const pick = {};
      for (const s of ["L", "R"]) {
        const r = R[S.strat[s]];
        for (const i of list) {
          if (r[i] === S.rank) shown[s].push(i);
          if (r[i] === 1) pick[s] = i;
        }
      }
      const a = pick.L, b = pick.R;
      const sameCv = o.cv[a] === o.cv[b], sameChoice = sameCv && o.pdat[a] === o.pdat[b];
      recs.push({ loc: l, L: a, R: b, agreement: sameChoice ? 0 : sameCv ? 1 : 2,
                  pBest: S.dateMode === "all" ? o.p_best[a] : pbestInView(u, list, a) });
    });
    return { u, byLoc, R, nRank, shown, recs };
  }
  // Share of members in which `target` is the best option in view at its location (ties split)
  function pbestInView(u, list, target) {
    const Y = yields(u), M = u.n_members;
    let s = 0, n = 0;
    for (let m = 0; m < M; m++) {
      let best = -1, cnt = 0;
      for (const i of list) { const v = Y[i * M + m]; if (v > best) { best = v; cnt = 1; } else if (v === best && v >= 0) cnt++; }
      if (best < 0) continue;
      n++;
      if (Y[target * M + m] === best) s += 1 / cnt;
    }
    return n ? s / n : NaN;
  }
  const metricText = (u, i, st) => st.metric === "p_shortfall"
    ? `${pct(u.opt.p_shortfall[i])}% chance of a poor season, mean ${kg(u.opt.mean[i])} kg/ha`
    : `${kg(u.opt[st.metric][i])} kg/ha`;
  const yieldValue = (u, i, st) => u.opt[st.yield][i];
  const optionText = (u, i, st) => `${CV[u.opt.cv[i]]}, ${dateText(u, i)}, ${metricText(u, i, st)}`;
  const hover = (u, l, txt) => u.district ? `${esc(u.locs.district[l])}: ${txt}` : txt;

  // ------------------------------------------------------------------ maps
  const maps = {};
  function dataBounds() {
    const u = D.units.points;
    const la = u.locs.lat, lo = u.locs.lon;
    return [[Math.min(...la) - 0.2, Math.min(...lo) - 0.2], [Math.max(...la) + 0.2, Math.max(...lo) + 0.2]];
  }
  function getMap(id) {
    if (maps[id]) return maps[id];
    const m = L.map(id, { preferCanvas: true, zoomSnap: 0.25, attributionControl: false });
    const plain = { interactive: false };
    if (D.geo.world) L.geoJSON(D.geo.world, { ...plain, style: { fillColor: "#f0efe9", fillOpacity: 1, color: "#cfcabf", weight: 0.5 } }).addTo(m);
    if (D.geo.lakes) L.geoJSON(D.geo.lakes, { ...plain, style: { fillColor: "#a6cee3", fillOpacity: 1, color: "#a6cee3", weight: 0.5 } }).addTo(m);
    if (D.geo.outline) L.geoJSON(D.geo.outline, { ...plain, style: { fill: false, color: "black", weight: 1, opacity: 0.6 } }).addTo(m);
    m.fitBounds(dataBounds());
    m.units = L.layerGroup().addTo(m);
    m.selected = L.layerGroup().addTo(m);
    m.renderer = L.canvas({ padding: 0.5 });
    maps[id] = m;
    return m;
  }
  function select(k) { S.clicked = k; updatePoint(); if (S.tab === "outlook") updateOutlook(); }
  // Locations as dots, or districts as filled polygons; a click selects the location either way
  function drawUnits(m, u, locs, colour, label) {
    m.units.clearLayers();
    locs.forEach((l, j) => {
      const k = u.keys[l], tip = label(l, j), col = colour(l, j);
      let layer;
      if (u.district) {
        const f = districtFeature.get(u.locs.district[l]);
        if (!f) return;
        layer = L.geoJSON(f, { style: { fillColor: col, fillOpacity: 0.85, color: "white", weight: 1 } });
        layer.on("mouseover", (e) => e.layer.setStyle({ weight: 3, color: "#333333" }));
        layer.on("mouseout", (e) => e.layer.setStyle({ weight: 1, color: "white" }));
      } else {
        layer = L.circleMarker([u.locs.lat[l], u.locs.lon[l]], { renderer: m.renderer, radius: 5, stroke: false,
                                                                 fillOpacity: 0.85, fillColor: col });
      }
      layer.bindTooltip(tip, { sticky: true });
      layer.on("click", () => select(k));
      m.units.addLayer(layer);
    });
  }
  function setLegend(m, html) {
    if (m.legend) m.removeControl(m.legend);
    m.legend = L.control({ position: "bottomright" });
    m.legend.onAdd = () => { const d = L.DomUtil.create("div", "legend"); d.innerHTML = html; return d; };
    m.legend.addTo(m);
  }
  const legendCat = (title, items) => `<div class="title">${esc(title)}</div>` +
    items.map(([c, l]) => `<div><i style="background:${c}"></i>${esc(l)}</div>`).join("");
  const legendNum = (title, f, fmt) => `<div class="title">${esc(title)}</div>
    <div class="bar" style="background:linear-gradient(to right,${f.stops.join(",")})"></div>
    <div class="ends"><span>${fmt(f.lo)}</span><span>${fmt((f.lo + f.hi) / 2)}</span><span>${fmt(f.hi)}</span></div>`;

  // ------------------------------------------------------------------ plots
  const PLOT_CFG = { displaylogo: false, responsive: true, modeBarButtonsToRemove: ["lasso2d", "select2d"] };
  const baseLayout = (extra) => Object.assign({ margin: { l: 55, r: 15, t: 25, b: 45 }, font: { size: 11 },
                                                 paper_bgcolor: "white", plot_bgcolor: "white" }, extra);
  const plot = (id, traces, layout) => Plotly.react(id, traces, baseLayout(layout), PLOT_CFG);
  const empty = (id, msg) => plot(id, [], { xaxis: { visible: false }, yaxis: { visible: false },
    annotations: [{ text: msg || "", showarrow: false, font: { color: "#888" } }] });

  function sideHeader(s, what) {
    return `<h5><span class="side-tag ${s}">${SIDES[s]}</span>${esc(strat(s).label)}
      <span class="sub">${esc(what || "(" + strat(s).short + ")")}</span></h5>`;
  }

  // ------------------------------------------------------------------ recommendations tab
  let V = null;
  function update() {
    V = computeView();
    renderRank();
    document.querySelectorAll(".hdr[data-side]").forEach((h) => { h.innerHTML = sideHeader(h.dataset.side, h.dataset.what); });
    if (S.tab === "rec") updateRec(); else updateOutlook();
  }
  function renderRank() {
    radios($("rank"), "rank", Array.from({ length: V.nRank }, (_, i) => [i + 1, i + 1]), S.rank,
           (v) => { S.rank = +v; update(); });
  }

  function updateRec() {
    const { u, shown, recs } = V;
    for (const s of ["L", "R"]) {
      $("card-" + s).innerHTML = `<div><span class="side-tag ${s}">${SIDES[s]}</span><b>${esc(strat(s).label)}</b></div>
        <div><b>Strategy:</b> aims for ${esc(strat(s).short)}</div>`;
    }
    const when = S.dateMode === "all" ? "best option over all planting dates"
      : S.dateMode === "calendar" ? `planting ${fmtD(S.pdate)} - ${fmtD(S.pdate + 6)}`
      : `planting ${S.pweek} week(s) after each location's first date`;
    const nSame = recs.filter((r) => r.agreement === 0).length, nCv = recs.filter((r) => r.agreement <= 1).length;
    const p = (x) => recs.length ? Math.round(100 * x / recs.length) : 0;
    $("status-line").textContent = `${D.info.crop}, ${D.info.country}, ${when}: ${kg(recs.length)} ${unitWord()}. ` +
      `The two sides pick the same option at ${kg(nSame)} (${p(nSame)}%) and the same cultivar at ${kg(nCv)} (${p(nCv)}%).`;

    const pdPal = scale(PALETTES.pdat, u.pdatRange[0], u.pdatRange[1]);
    const yPal = scale(PALETTES.yield, u.yieldRange[0], u.yieldRange[1]);
    for (const s of ["L", "R"]) {
      const idx = shown[s], st = strat(s), locs = idx.map((i) => u.opt.loc[i]);
      const lab = (l, j) => hover(u, l, optionText(u, idx[j], st));
      let m = getMap("map_cv_" + s);
      drawUnits(m, u, locs, (l, j) => CV_COLORS[CV[u.opt.cv[idx[j]]]], lab);
      setLegend(m, legendCat("Cultivar", CV.map((c) => [CV_COLORS[c], c])));
      m = getMap("map_pd_" + s);
      drawUnits(m, u, locs, (l, j) => pdPal(u.opt.pdat[idx[j]]), lab);
      setLegend(m, legendNum("Planting date", pdPal, (d) => fmtD(Math.round(d))));
      m = getMap("map_y_" + s);
      drawUnits(m, u, locs, (l, j) => yPal(yieldValue(u, idx[j], st)), lab);
      setLegend(m, legendNum(st.yield_label, yPal, (v) => kg(v)));
    }
    // Agreement and confidence
    const rl = recs.map((r) => r.loc);
    let m = getMap("map_diff");
    drawUnits(m, u, rl, (l, j) => AGREEMENT[recs[j].agreement][1],
              (l, j) => hover(u, l, `Left: ${optionText(u, recs[j].L, strat("L"))}<br>Right: ${optionText(u, recs[j].R, strat("R"))}`));
    setLegend(m, legendCat("Left vs right", AGREEMENT.map(([l, c]) => [c, l])));
    const cPal = scale(PALETTES.purples, 0, 100);
    m = getMap("map_conf");
    drawUnits(m, u, rl, (l, j) => cPal(100 * recs[j].pBest),
              (l, j) => hover(u, l, `${CV[u.opt.cv[recs[j].L]]}, ${dateText(u, recs[j].L)}, best in ${pct(recs[j].pBest)}% of forecasts`));
    setLegend(m, legendNum("Members (%)", cPal, (v) => Math.round(v)));

    // Box plots: one y range when both sides show the same yield measure
    const sameMetric = strat("L").yield === strat("R").yield;
    let yr = null;
    if (sameMetric) {
      const v = ["L", "R"].flatMap((s) => shown[s].map((i) => yieldValue(u, i, strat(s))));
      if (v.length) { const lo = Math.min(...v), hi = Math.max(...v), pad = 0.05 * (hi - lo); yr = [lo - pad, hi + pad]; }
    }
    for (const s of ["L", "R"]) {
      const idx = shown[s], st = strat(s);
      if (!idx.length) { empty("box_" + s); empty("pdat_" + s); continue; }
      const traces = CV.filter((c) => idx.some((i) => CV[u.opt.cv[i]] === c)).map((c) => {
        const ii = idx.filter((i) => CV[u.opt.cv[i]] === c);
        return { type: "box", x: ii.map(() => c), y: ii.map((i) => yieldValue(u, i, st)), name: c, boxpoints: "all",
                 jitter: 0.4, pointpos: 0, fillcolor: "rgba(0,0,0,0)", line: { color: "rgba(0,0,0,0)" },
                 marker: { color: CV_COLORS[c], size: 4 }, hoverinfo: "text",
                 text: ii.map((i) => hover(u, u.opt.loc[i], `${dateText(u, i)}, ${kg(yieldValue(u, i, st))} kg/ha`)) };
      });
      plot("box_" + s, traces, { showlegend: false, xaxis: { title: "Cultivar" },
                                 yaxis: { title: st.yield_label, range: yr || undefined } });
      const hist = CV.filter((c) => idx.some((i) => CV[u.opt.cv[i]] === c)).map((c) => ({
        type: "histogram", name: c, marker: { color: CV_COLORS[c] },
        x: idx.filter((i) => CV[u.opt.cv[i]] === c).map((i) => ms(u.opt.pdat[i])),
        xbins: { start: ms(u.pdatRange[0]) - DAY / 2, size: 7 * DAY } }));
      plot("pdat_" + s, hist, { barmode: "stack", xaxis: { title: relDist(u) ? "Planting date (district median of each planting week)" : "Planting date", type: "date", tickformat: "%d %b",
                                                            range: [ms(u.pdatRange[0] - 4), ms(u.pdatRange[1] + 4)] },
                                yaxis: { title: unitWord()[0].toUpperCase() + unitWord().slice(1) }, legend: { orientation: "h", y: -0.3 } });
    }

    // Regional summaries of the rank-1 choices of each side
    const sideLab = (s) => `${SIDES[s]}<br>${strat(s).label.replace(" farmer", "")}`;
    const cnt = new Map();
    for (const r of recs) for (const s of ["L", "R"]) {
      const k = `${s}|${D.zones[u.locs.zone[r.loc]]}|${CV[u.opt.cv[r[s]]]}`;
      cnt.set(k, (cnt.get(k) || 0) + 1);
    }
    const xs = [];
    for (const s of ["L", "R"]) for (const z of D.zones) if (S.zones.has(z)) xs.push([s, z]);
    if (recs.length) {
      plot("bar_cultivar", CV.map((c) => ({ type: "bar", name: c,
        marker: { color: CV_COLORS[c], pattern: { ...SIDE_PATTERN, shape: xs.map(([s]) => SIDE_PATTERN.shape[s]) } },
        x: xs.map(([s, z]) => `${sideLab(s)}<br><i>${shortZone(z)}</i>`), y: xs.map(([s, z]) => cnt.get(`${s}|${z}|${c}`) || 0) })),
        { barmode: "stack", title: { text: "Recommended cultivar", font: { size: 13 } }, margin: { l: 55, r: 15, t: 35, b: 70 },
          xaxis: { tickfont: { size: 9 } }, yaxis: { title: unitWord()[0].toUpperCase() + unitWord().slice(1) } });
      const weeks = Array.from({ length: u.maxWeek + 1 }, (_, i) => i);
      plot("bar_week", ["L", "R"].map((s) => ({ type: "bar", name: sideLab(s).replace("<br>", " · "),
        marker: { color: SIDE_COLORS[s], pattern: { ...SIDE_PATTERN, shape: SIDE_PATTERN.shape[s] } },
        x: weeks, y: weeks.map((w) => recs.filter((r) => u.opt.week[r[s]] === w).length) })),
        { barmode: "group", title: { text: "Recommended planting date", font: { size: 13 } }, margin: { l: 55, r: 15, t: 35, b: 70 },
          xaxis: { title: "Weeks after the first planting date", dtick: 1 },
          yaxis: { title: unitWord()[0].toUpperCase() + unitWord().slice(1) }, legend: { orientation: "h", y: -0.3 } });
    } else { empty("bar_cultivar"); empty("bar_week"); }

    renderTable();
  }

  // ------------------------------------------------------------------ point drill-down
  function updatePoint() {
    const u = ds(), l = S.clicked == null ? undefined : u.locOf.get(S.clicked);
    for (const id of Object.keys(maps)) if (id !== "map_ol") markSelected(maps[id], u, l);
    if (l === undefined) {
      $("point-note").textContent = "Click a point or district on any map.";
      empty("point_ribbon", "Click a location on a map"); empty("point_box", "");
      return;
    }
    const list = u.locOpts[l], R = rankLists(u, [list]), o = u.opt;
    const where = u.district ? `${u.locs.district[l]} district (${D.zones[u.locs.zone[l]]}, ${u.locs.n_points[l]} points)`
      : `${D.zones[u.locs.zone[l]]} (${u.locs.lat[l].toFixed(3)}, ${u.locs.lon[l].toFixed(3)})`;
    const best = (id) => list.find((i) => R[id][i] === 1);
    $("point-note").innerHTML = `${esc(where)}. Choices of every strategy: ` + Object.entries(STRATEGIES).map(([id, st]) => {
      const b = best(id); return `${st.label.replace(" farmer", "")}: <b>${CV[o.cv[b]]}</b> on ${fmtD(o.pdat[b])}`;
    }).join("; ") + ".";
    const ymax = Math.max(...list.map((i) => o.p90[i])) * 1.05;
    const traces = [];
    for (const c of CV) {
      const ii = list.filter((i) => CV[o.cv[i]] === c).sort((a, b) => o.pdat[a] - o.pdat[b]);
      if (!ii.length) continue;
      const x = ii.map((i) => ms(o.pdat[i])), col = CV_COLORS[c];
      traces.push({ x, y: ii.map((i) => o.p90[i]), mode: "lines", line: { width: 0 }, legendgroup: c, showlegend: false, hoverinfo: "skip" });
      traces.push({ x, y: ii.map((i) => o.p10[i]), mode: "lines", fill: "tonexty", fillcolor: hexA(col, 0.18), line: { width: 0 },
                    legendgroup: c, name: `${c} P10-P90`, hoverinfo: "skip" });
      traces.push({ x, y: ii.map((i) => o.mean[i]), mode: "lines", line: { color: col, width: 2 }, legendgroup: c, name: `${c} mean` });
      traces.push({ x, y: ii.map((i) => o.p10[i]), mode: "lines", line: { color: col, width: 1, dash: "dot" }, legendgroup: c, name: `${c} P10` });
    }
    for (const [id, mk] of Object.entries(MARKS)) {
      const b = best(id);
      traces.push({ x: [ms(o.pdat[b])], y: [o[mk[2]][b]], mode: "markers", name: `${STRATEGIES[id].label} choice`,
                    marker: { symbol: mk[0], size: 13, color: mk[1] } });
    }
    plot("point_ribbon", traces, { xaxis: { title: "Planting date", type: "date", tickformat: "%d %b" },
                                   yaxis: { title: "Yield (kg/ha)", range: [0, ymax] }, legend: { orientation: "h", y: -0.25, font: { size: 9 } },
                                   margin: { l: 55, r: 15, t: 25, b: 110 } });
    const Y = yields(u), M = u.n_members;
    const dates = [...new Set(list.map((i) => o.pdat[i]))].sort((a, b) => a - b);
    plot("point_box", CV.filter((c) => list.some((i) => CV[o.cv[i]] === c)).map((c) => {
      const x = [], y = [];
      for (const i of list) if (CV[o.cv[i]] === c) for (let m = 0; m < M; m++) {
        const v = Y[i * M + m]; if (v >= 0) { x.push(fmtD(o.pdat[i])); y.push(v); }
      }
      return { type: "box", name: c, x, y, marker: { color: CV_COLORS[c] }, line: { color: CV_COLORS[c] } };
    }), { boxmode: "group", xaxis: { title: "Planting date", categoryorder: "array", categoryarray: dates.map(fmtD) },
          yaxis: { title: "Yield per member (kg/ha)", range: [0, ymax] }, legend: { orientation: "h", y: -0.25 } });
  }
  function hexA(h, a) { return `rgba(${[1, 3, 5].map((k) => parseInt(h.slice(k, k + 2), 16)).join(",")},${a})`; }
  // Ring round the selected location, or outline of the selected district
  function markSelected(m, u, l) {
    m.selected.clearLayers();
    if (l === undefined) return;
    if (u.district) {
      const f = districtFeature.get(u.locs.district[l]);
      if (f) m.selected.addLayer(L.geoJSON(f, { interactive: false, style: { fill: false, color: "black", weight: 3 } }));
    } else {
      m.selected.addLayer(L.circleMarker([u.locs.lat[l], u.locs.lon[l]], { interactive: false, radius: 10, color: "black",
                                                                         weight: 2, fill: false }));
    }
  }

  // ------------------------------------------------------------------ table
  const T = { sort: null, dir: 1, page: 0, size: 15, search: "" };
  function tableRows() {
    const { u, recs } = V, o = u.opt;
    const head = u.district ? ["Region", "District", "Points"] : ["Region", "Latitude", "Longitude"];
    const cols = head.slice();
    for (const s of ["L", "R"]) cols.push(`${s} cultivar`, relDist(u) ? `${s} date (approx.)` : `${s} date`, `${s} mean`, `${s} P10`, `${s} worst-10% mean`, `${s} poor-season chance (%)`);
    cols.push("Agreement");
    const rows = recs.map((r) => {
      const l = r.loc;
      const row = u.district ? [D.zones[u.locs.zone[l]], u.locs.district[l], u.locs.n_points[l]]
        : [D.zones[u.locs.zone[l]], +u.locs.lat[l].toFixed(3), +u.locs.lon[l].toFixed(3)];
      for (const s of ["L", "R"]) {
        const i = r[s];
        row.push(CV[o.cv[i]], dateText(u, i), o.mean[i], o.p10[i], o.es10[i], pct(o.p_shortfall[i]));
      }
      row.push(AGREEMENT[r.agreement][0]);
      row.sortDate = { L: o.pdat[r.L], R: o.pdat[r.R] };
      return row;
    });
    return { cols, rows };
  }
  function renderTable() {
    const { cols, rows } = tableRows();
    $("table-note").innerHTML = `Columns starting with L are the <span class="side-tag L">Left</span>${esc(strat("L").label)}; ` +
      `R are the <span class="side-tag R">Right</span>${esc(strat("R").label)}.`;
    let r = rows;
    if (T.search) { const q = T.search.toLowerCase(); r = r.filter((x) => x.some((v) => String(v).toLowerCase().includes(q))); }
    if (T.sort != null) {
      const k = T.sort, isDate = / date$/.test(cols[k]);
      r = r.slice().sort((a, b) => {
        const va = isDate ? a.sortDate[cols[k][0]] : a[k], vb = isDate ? b.sortDate[cols[k][0]] : b[k];
        return (va > vb ? 1 : va < vb ? -1 : 0) * T.dir;
      });
    }
    const pages = Math.max(1, Math.ceil(r.length / T.size));
    T.page = Math.min(T.page, pages - 1);
    const pageRows = r.slice(T.page * T.size, (T.page + 1) * T.size);
    $("table").innerHTML = "<thead><tr>" + cols.map((c, k) =>
      `<th data-k="${k}">${esc(c)}${T.sort === k ? (T.dir > 0 ? " ▲" : " ▼") : ""}</th>`).join("") + "</tr></thead><tbody>" +
      pageRows.map((x) => "<tr>" + x.map((v) => typeof v === "number" ? `<td class="num">${v.toLocaleString("en-US")}</td>`
                                                                         : `<td>${esc(v)}</td>`).join("") + "</tr>").join("") + "</tbody>";
    $("table").querySelectorAll("th").forEach((th) => th.addEventListener("click", () => {
      const k = +th.dataset.k; T.dir = T.sort === k ? -T.dir : 1; T.sort = k; renderTable();
    }));
    $("table-pager").innerHTML = `<button class="btn" id="pg-prev">Previous</button> Page ${T.page + 1} of ${pages}
      (${r.length} rows) <button class="btn" id="pg-next">Next</button>`;
    $("pg-prev").onclick = () => { T.page = Math.max(0, T.page - 1); renderTable(); };
    $("pg-next").onclick = () => { T.page = Math.min(pages - 1, T.page + 1); renderTable(); };
  }
  function downloadCsv() {
    const { cols, rows } = tableRows();
    const q = (v) => /[",\n]/.test(String(v)) ? `"${String(v).replace(/"/g, '""')}"` : String(v);
    const csv = [cols, ...rows].map((r) => r.map(q).join(",")).join("\n");
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([csv], { type: "text/csv" }));
    a.download = `${D.info.usecase}__${D.info.crop}_recommendations.csv`;
    a.click();
  }

  // ------------------------------------------------------------------ season outlook
  function olArea() {
    const how = districtMode() ? S.how : AREA_HOWS[0];
    const set = D.areas[how + "/" + (S.mask ? "crop_mask" : "all")];
    if (!set) return null;
    const present = new Set(D.units.points.locs.zone.map((z) => D.zones[z]));
    const label = D.zones.filter((z) => S.zones.has(z) && present.has(z)).sort().join("|");
    return set[label] || null;
  }
  function olKeys(u) {
    const out = [];
    for (let l = 0; l < u.nLoc; l++) if (S.zones.has(D.zones[u.locs.zone[l]]) && (!S.mask || u.locs.mask[l])) out.push(l);
    return out;
  }
  function rowOf(tab, i) { const r = {}; for (const k of Object.keys(tab)) r[k] = tab[k][i]; return r; }
  function colsOf(tab, idx) { const r = {}; for (const k of Object.keys(tab)) r[k] = idx.map((i) => tab[k][i]); return r; }
  function olView() {
    const u = ds();
    const l = S.clicked == null ? undefined : u.locOf.get(S.clicked);
    if (l !== undefined && u.site && u.siteOf[l].length) {
      const pl = u.plantOf[l];
      return { u, l, site: rowOf(u.site, u.siteOf[l][0]), week: colsOf(u.weekly, u.weekOf[l]),
               plant: pl.length ? colsOf(u.planting, pl) : null };
    }
    const a = olArea();
    return a ? { u, l: undefined, site: a.site, week: a.weekly, plant: null } : { u, l: undefined, site: null };
  }
  function updateOutlook() {
    const v = olView(), u = v.u, info = D.info;
    const how = districtMode() ? S.how : AREA_HOWS[0];
    $("ol-intro").innerHTML = `<p>The simulations on this page all use the same ${info.n_members} seasonal forecasts
      (forecast members) issued in ${esc(info.init_long)}, so the rain outlook below is the same whichever farmer strategy is
      chosen. Percentages are the share of those ${info.n_members} forecasts that show each outcome.</p><p>Without a selection, the page shows the regions in view as one area: for each forecast, the
      ${esc(how || "median")} over all their points, then the chances over the forecasts. Click one of the ${unitWord()} to see
      its own outlook and the planting dates used for it.</p>`;
    $("ol-dry-note").textContent = `Chance (% of forecasts) of a dry spell (${(D.ol_def.dry_spell || "7 or more days in a row without rain").toLowerCase()}) in each week, after the rains have started. ${info.dry_spell_note}`;
    $("ol-govt-note").classList.toggle("hidden", !info.govt_band);
    const keys = u.site ? olKeys(u) : [];
    // Map coloured by the most likely start date
    const m = getMap("map_ol");
    if (u.site) {
      const locs = keys.filter((l) => u.siteOf[l].length);
      const start = (l) => u.site.start_p50[u.siteOf[l][0]], stop = (l) => u.site.end_p50[u.siteOf[l][0]];
      const startText = (l) => start(l) == null ? "-" : underway(u.site.p_start_first_week[u.siteOf[l][0]])
        ? `by ${fmtD(u.weekly.week_start[u.weekOf[l][0]] + 6)} (likely already under way)` : fmtD(start(l));
      const vals = locs.map(start).filter((x) => x != null);
      const pal = scale(PALETTES.start, Math.min(...vals), Math.max(...vals));
      drawUnits(m, u, locs, (l) => start(l) == null ? "#bbbbbb" : pal(start(l)),
                (l) => hover(u, l, `Rains start ${startText(l)}, stop ${stop(l) == null ? "-" : fmtD(stop(l))}`));
      setLegend(m, legendNum("Rains start", pal, (d) => fmtD(Math.round(d))));
    }
    markSelected(m, u, v.l);
    if (!v.site) {
      $("ol-where").textContent = ""; $("ol-summary").innerHTML = "No season outlook for this selection.";
      ["ol_startstop", "ol_rain", "ol_dry", "ol_plant_rain", "ol_plant_dry"].forEach((id) => empty(id));
      return;
    }
    $("ol-where").textContent = v.l === undefined
      ? `${D.zones.filter((z) => S.zones.has(z)).map(shortZone).join(", ")} (${kg(keys.length)} ${unitWord()} in view)`
      : u.district ? `${u.locs.district[v.l]} district (${D.zones[u.locs.zone[v.l]]}, ${u.locs.n_points[v.l]} points)`
      : `Location near ${u.locs.lat[v.l].toFixed(3)}, ${u.locs.lon[v.l].toFixed(3)} (${D.zones[u.locs.zone[v.l]]})`;
    const s = v.site, w = v.week;
    const searchEnd = w.week_start[0] + 91;
    const firstWeek = `${pct(s.p_start_first_week)}% of forecasts start them in its first week (by ${fmtD(w.week_start[0] + 6)})`;
    const top = w.week.map((_, i) => i).filter((i) => w.p_dry[i] >= 0.2).sort((a, b) => w.p_dry[b] - w.p_dry[a]).slice(0, 3)
      .sort((a, b) => a - b);
    const items = [
      `<b>Rains start: </b>` + (underway(s.p_start_first_week)
        ? `likely already under way when the forecast begins on ${fmtD(w.week_start[0])}: ${firstWeek}.`
        : `most likely around ${fmtD(s.start_p50)}; 50% chance between ${fmtD(s.start_p25)} and ${fmtD(s.start_p75)}.`) +
        (s.p_no_start >= 0.1 ? ` ${pct(s.p_no_start)}% chance they have not started by ${fmtD(searchEnd)}.` : ""),
      D.info.govt_band && s.govt_onset_start != null ? `<b>Government onset outlook: </b>${fmtD(s.govt_onset_start)} to ${fmtD(s.govt_onset_end)}.` : null,
      `<b>Rain from ${fmtD(w.week_start[0])} to ${fmtD(s.total_to)}: </b>about ${kg(s.total_p50)} mm; 80% chance between ${kg(s.total_p10)} and ${kg(s.total_p90)} mm.`,
      `<b>Rains stop: </b>` + (s.p_no_end >= 0.5 ? `${pct(s.p_no_end)}% chance the rains are still going on ${fmtD(s.last_day)}.`
        : `most likely around ${fmtD(s.end_p50)}; 50% chance between ${fmtD(s.end_p25)} and ${fmtD(s.end_p75)}.`),
      `<b>Dry spells: </b>` + (!top.length ? "7 or more days without rain is unlikely in any week (below 20% chance)."
        : `most likely in the week${top.length > 1 ? "s" : ""} of ${top.map((i) => fmtD(w.week_start[i])).join(", ")} (up to ${pct(Math.max(...top.map((i) => w.p_dry[i])))}% chance).`),
      v.plant ? `<b>Planting dates used: </b>${v.plant.pdat.map(fmtD).join(", ")}.` : null,
    ].filter(Boolean);
    $("ol-summary").innerHTML = `<div class="outlook-summary"><ul>${items.map((x) => `<li>${x}</li>`).join("")}</ul></div>`;

    // Government onset band and, for a selected location, its planting dates
    const shapes = [], ann = [];
    if (D.info.govt_band && s.govt_onset_start != null) {
      shapes.push({ type: "rect", x0: ms(s.govt_onset_start), x1: ms(s.govt_onset_end + 1), yref: "paper", y0: 0, y1: 1,
                    layer: "below", fillcolor: "rgba(120,120,120,0.18)", line: { width: 0 } });
      ann.push({ x: ms(s.govt_onset_start + (s.govt_onset_end + 1 - s.govt_onset_start) / 2), y: -0.12, yref: "paper",
                 text: "Govt onset", showarrow: false, font: { size: 9, color: "#555555" } });
    }
    if (v.plant) v.plant.pdat.forEach((d, i) => {
      shapes.push({ type: "line", x0: ms(d), x1: ms(d), yref: "paper", y0: 0, y1: 1, line: { dash: "dash", color: "#555555", width: 1 } });
      ann.push({ x: ms(d), y: 1.04, yref: "paper", text: `Plant ${i + 1}`, showarrow: false, font: { size: 9, color: "#555555" } });
    });
    let last = Math.max(s.end_p75 || 0, v.plant ? Math.max(...v.plant.pdat) + 35 : 0) + 7;
    last = Math.min(last, Math.max(...w.week_start) + 9);
    const xaxis = { type: "date", tickformat: "%d %b", dtick: 14 * DAY, tick0: ms(w.week_start[0]),
                    range: [ms(w.week_start[0] - 2), ms(last)] };
    if (underway(s.p_start_first_week))
      ann.push({ x: ms(w.week_start[0] + 1.5), y: 1, yref: "paper", xanchor: "left", text: "  first week: rains likely already under way",
                 showarrow: false, font: { size: 9, color: "#555555" } });
    const lay = (extra) => Object.assign({ xaxis, shapes, annotations: ann, margin: { l: 55, r: 15, t: 30, b: 45 } }, extra);
    const wk = (i) => fmtD(w.week_start[i]);
    const I = w.week.map((_, i) => i);
    plot("ol_startstop", [
      { type: "bar", name: "Rains start", x: I.map((i) => ms(w.week_start[i] + 1.5)), y: I.map((i) => 100 * w.p_start[i]), width: 3 * DAY,
        marker: { color: OL_COLORS.start }, hoverinfo: "text", textposition: "none",
        text: I.map((i) => `Week of ${wk(i)}: ${pct(w.p_start[i])}% chance the rains start` + (i ? "" : " (or are already under way)")) },
      { type: "bar", name: "Rains stop", x: I.map((i) => ms(w.week_start[i] + 4.5)), y: I.map((i) => 100 * w.p_end[i]), width: 3 * DAY,
        marker: { color: OL_COLORS.stop }, hoverinfo: "text", text: I.map((i) => `Week of ${wk(i)}: ${pct(w.p_end[i])}% chance the rains stop`), textposition: "none" },
    ], lay({ barmode: "overlay", yaxis: { title: "Chance (%)" }, legend: { orientation: "h", y: 1.15 } }));
    plot("ol_rain", [{ type: "bar", x: I.map((i) => ms(w.week_start[i] + 3)), y: w.rain_p50, width: 6 * DAY, marker: { color: OL_COLORS.rain },
      error_y: { type: "data", symmetric: false, array: I.map((i) => w.rain_p90[i] - w.rain_p50[i]),
                 arrayminus: I.map((i) => w.rain_p50[i] - w.rain_p10[i]), color: "#8a8984", thickness: 1, width: 0 },
      hoverinfo: "text", textposition: "none",
      text: I.map((i) => `Week of ${wk(i)}: about ${kg(w.rain_p50[i])} mm (80% chance between ${kg(w.rain_p10[i])} and ${kg(w.rain_p90[i])} mm)`) }],
      lay({ yaxis: { title: "Rain in the week (mm)" }, showlegend: false }));
    plot("ol_dry", [{ type: "bar", x: I.map((i) => ms(w.week_start[i] + 3)), y: I.map((i) => 100 * w.p_dry[i]), width: 6 * DAY,
      marker: { color: OL_COLORS.dry }, hoverinfo: "text", textposition: "none",
      text: I.map((i) => `Week of ${wk(i)}: ${pct(w.p_dry[i])}% chance of a dry spell`) }],
      lay({ yaxis: { title: "Chance (%)", range: [0, 100] }, showlegend: false }));

    if (!v.plant) {
      $("ol-plant-note").textContent = `Click one of the ${unitWord()} to see its planting dates.`;
      empty("ol_plant_rain", "Click a location"); empty("ol_plant_dry", "");
      return;
    }
    $("ol-plant-note").textContent = `For each planting date used here: the rain in the ${D.ol_def.after_planting_days || 30} days after ` +
      "planting, and the chance (% of forecasts) of 7 or more days in a row without rain at any point in those 4 weeks " +
      "(so it is higher than the chance in any single week above).";
    const p = v.plant, x = p.pdat.map(fmtD), P = p.pdat.map((_, i) => i);
    plot("ol_plant_rain", [{ type: "bar", x, y: p.rain30_p50, marker: { color: OL_COLORS.rain },
      error_y: { type: "data", symmetric: false, array: P.map((i) => p.rain30_p90[i] - p.rain30_p50[i]),
                 arrayminus: P.map((i) => p.rain30_p50[i] - p.rain30_p10[i]), color: "#8a8984", thickness: 1, width: 0 },
      hoverinfo: "text", textposition: "none",
      text: P.map((i) => `Planted ${x[i]}: about ${kg(p.rain30_p50[i])} mm in the first 4 weeks (80% chance between ${kg(p.rain30_p10[i])} and ${kg(p.rain30_p90[i])} mm)`) }],
      { title: { text: "Rain in the first 4 weeks", font: { size: 13 } }, xaxis: { title: "Planting date", type: "category" },
        yaxis: { title: "Rain (mm)" }, margin: { l: 55, r: 15, t: 35, b: 45 } });
    plot("ol_plant_dry", [{ type: "bar", x, y: p.p_dry30.map((v2) => 100 * v2), marker: { color: OL_COLORS.dry },
      hoverinfo: "text", textposition: "none", text: P.map((i) => `Planted ${x[i]}: ${pct(p.p_dry30[i])}% chance of a dry spell in the first 4 weeks`) }],
      { title: { text: "Chance of a dry spell in the first 4 weeks", font: { size: 13 } }, xaxis: { title: "Planting date", type: "category" },
        yaxis: { title: "Chance (%)", range: [0, 100] }, margin: { l: 55, r: 15, t: 35, b: 45 } });
  }

  // ------------------------------------------------------------------ start
  initControls();
  $("table-search").addEventListener("input", (e) => { T.search = e.target.value; T.page = 0; renderTable(); });
  $("table-csv").addEventListener("click", downloadCsv);
  update();
  updatePoint();
  // Maps created while their tab was hidden need their size recomputed once shown
  document.querySelectorAll(".tab").forEach((b) => b.addEventListener("click", () =>
    setTimeout(() => Object.values(maps).forEach((m) => m.invalidateSize()), 50)));
  // Expose for testing
  window.__dashboard = { D, S, computeView, ds, update, select };
})();
