(() => {
  const header = document.querySelector(".site-header");
  const menuToggle = document.querySelector(".menu-toggle");
  const mobileNav = document.querySelector(".mobile-nav");
  const year = document.querySelector("#year");
  const rideList = document.querySelector("#ride-list");
  const sportFilter = document.querySelector("#sport-filter");
  const countryList = document.querySelector("#country-list");
  const photoGrid = document.querySelector("#photo-grid");
  const mapHint = document.querySelector("#map-hint");
  const syncStamp = document.querySelector("#sync-stamp");

  let stravaData = null;
  let map = null;
  let routeLayer = null;
  let allLayers = [];

  if (year) year.textContent = String(new Date().getFullYear());

  const onScroll = () => {
    header?.classList.toggle("is-scrolled", window.scrollY > 24);
  };
  window.addEventListener("scroll", onScroll, { passive: true });
  onScroll();

  const closeMenu = () => {
    if (!menuToggle || !mobileNav) return;
    menuToggle.setAttribute("aria-expanded", "false");
    menuToggle.setAttribute("aria-label", "Open menu");
    mobileNav.hidden = true;
    document.body.style.overflow = "";
  };

  const openMenu = () => {
    if (!menuToggle || !mobileNav) return;
    menuToggle.setAttribute("aria-expanded", "true");
    menuToggle.setAttribute("aria-label", "Close menu");
    mobileNav.hidden = false;
    document.body.style.overflow = "hidden";
  };

  menuToggle?.addEventListener("click", () => {
    const expanded = menuToggle.getAttribute("aria-expanded") === "true";
    if (expanded) closeMenu();
    else openMenu();
  });
  mobileNav?.querySelectorAll("a").forEach((link) => link.addEventListener("click", closeMenu));

  const km = (meters) => (meters / 1000).toFixed(1);
  const hours = (seconds) => Math.round(seconds / 3600);
  const speedKmh = (mps) => (mps * 3.6).toFixed(1);
  const formatDate = (iso) => {
    if (!iso) return "";
    const d = new Date(iso);
    return d.toLocaleDateString("en-GB", { day: "2-digit", month: "short", year: "numeric" });
  };

  const animateCount = (el, target) => {
    const duration = 1100;
    const start = performance.now();
    const tick = (now) => {
      const progress = Math.min((now - start) / duration, 1);
      const eased = 1 - Math.pow(1 - progress, 3);
      el.textContent = String(Math.round(target * eased));
      if (progress < 1) requestAnimationFrame(tick);
    };
    requestAnimationFrame(tick);
  };

  const decodePolyline = (encoded) => {
    if (!encoded) return [];
    if (window.polyline?.decode) return window.polyline.decode(encoded);
    // minimal fallback decoder
    let index = 0;
    const coordinates = [];
    let lat = 0;
    let lng = 0;
    while (index < encoded.length) {
      let b;
      let shift = 0;
      let result = 0;
      do {
        b = encoded.charCodeAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      lat += result & 1 ? ~(result >> 1) : result >> 1;
      shift = 0;
      result = 0;
      do {
        b = encoded.charCodeAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      lng += result & 1 ? ~(result >> 1) : result >> 1;
      coordinates.push([lat / 1e5, lng / 1e5]);
    }
    return coordinates;
  };

  const initMap = () => {
    const el = document.getElementById("route-map");
    if (!el || !window.L) return;
    map = L.map(el, { scrollWheelZoom: false, zoomControl: true });
    L.tileLayer(
      "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/{z}/{y}/{x}",
      {
        attribution: "Tiles &copy; Esri",
        maxZoom: 16,
      }
    ).addTo(map);
    map.setView([13.0827, 80.2707], 10);
    routeLayer = L.layerGroup().addTo(map);
  };

  const plotActivities = (activities) => {
    if (!map || !routeLayer) return;
    routeLayer.clearLayers();
    allLayers = [];
    const bounds = [];

    activities.forEach((a) => {
      let pts = Array.isArray(a.latlng) && a.latlng.length ? a.latlng : decodePolyline(a.polyline);
      if (!pts || pts.length < 2) return;
      const line = L.polyline(pts, {
        color: "#ffe14a",
        weight: 2.5,
        opacity: 0.55,
        className: `route-${a.id}`,
      });
      line.bindPopup(
        `<strong>${a.name}</strong><br>${km(a.distance_m)} km · ${a.country || ""}<br><a href="${a.strava_url}" target="_blank" rel="noopener">Open on Strava</a>`
      );
      line.on("click", () => highlightRide(a.id));
      routeLayer.addLayer(line);
      allLayers.push({ id: a.id, layer: line, pts });
      pts.forEach((p) => bounds.push(p));
    });

    if (bounds.length) {
      map.fitBounds(bounds, { padding: [28, 28] });
      mapHint.textContent = `${allLayers.length} routes plotted from Strava GPS.`;
    } else {
      mapHint.textContent = "No GPS polylines in synced data yet.";
    }
  };

  const highlightRide = (id) => {
    allLayers.forEach(({ id: rid, layer, pts }) => {
      if (rid === id) {
        layer.setStyle({ color: "#ffffff", weight: 4, opacity: 1 });
        layer.bringToFront();
        if (pts?.length) map.fitBounds(pts, { padding: [40, 40], maxZoom: 13 });
      } else {
        layer.setStyle({ color: "#ffe14a", weight: 2.5, opacity: 0.35 });
      }
    });
    document.querySelectorAll(".ride").forEach((el) => {
      el.classList.toggle("is-active", el.dataset.id === String(id));
    });
  };

  const renderCountries = (countries) => {
    if (!countryList) return;
    if (!countries?.length) {
      countryList.innerHTML = `<p class="empty-note">Country rollup appears after sync.</p>`;
      return;
    }
    countryList.innerHTML = countries
      .map(
        (c) => `
      <div class="country-row">
        <div>
          <div class="country-name">${c.country}</div>
          <div class="country-meta">${c.rides} rides · ${hours(c.moving_time_s)} hrs · ${Math.round(c.elevation_m).toLocaleString()} m elev</div>
        </div>
        <div class="country-km">${km(c.distance_m)} <span>kilometers</span></div>
      </div>`
      )
      .join("");
  };

  let catalogPhotos = [];
  let filteredPhotos = [];
  let photoShown = 0;
  let lightboxIndex = 0;
  const PHOTO_STEP = 24;
  const photoMoreWrap = document.querySelector("#photo-more-wrap");
  const photoMoreBtn = document.querySelector("#photo-more");
  const galleryCount = document.querySelector("#gallery-count");
  const filterCountry = document.querySelector("#photo-filter-country");
  const filterSport = document.querySelector("#photo-filter-sport");
  const filterRide = document.querySelector("#photo-filter-ride");
  const filterSearch = document.querySelector("#photo-filter-search");
  const filterReset = document.querySelector("#photo-filter-reset");
  const lightbox = document.querySelector("#lightbox");
  const lightboxImage = document.querySelector("#lightbox-image");
  const lightboxTitle = document.querySelector("#lightbox-title");
  const lightboxMeta = document.querySelector("#lightbox-meta");
  const lightboxCounter = document.querySelector("#lightbox-counter");

  const escapeHtml = (str) =>
    String(str || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");

  const enrichPhotos = (photos, activities) => {
    const byId = new Map((activities || []).map((a) => [String(a.id), a]));
    return (photos || []).map((p, index) => {
      const act = byId.get(String(p.activityId));
      return {
        ...p,
        index,
        country: act?.country || "Unknown",
        type: act?.type || act?.sport || "Ride",
        activityName: p.activityName || act?.name || "Ride photo",
        date: p.created || act?.date || "",
      };
    });
  };

  const truncateLabel = (text, max = 42) => {
    const value = String(text || "");
    if (value.length <= max) return value;
    return `${value.slice(0, max - 1).trimEnd()}…`;
  };

  const fillSelect = (select, values, allLabel) => {
    if (!select) return;
    const current = select.value || "all";
    select.innerHTML = `<option value="all">${allLabel}</option>`;
    values.forEach((v) => {
      const opt = document.createElement("option");
      opt.value = v;
      opt.textContent = truncateLabel(v);
      opt.title = v;
      select.appendChild(opt);
    });
    if ([...select.options].some((o) => o.value === current)) select.value = current;
  };

  const setupGalleryFilters = (photos) => {
    const countries = [...new Set(photos.map((p) => p.country).filter(Boolean))].sort();
    const sports = [...new Set(photos.map((p) => p.type).filter(Boolean))].sort();
    const rides = [...new Set(photos.map((p) => p.activityName).filter(Boolean))].sort((a, b) =>
      a.localeCompare(b)
    );
    fillSelect(filterCountry, countries, "All countries");
    fillSelect(filterSport, sports, "All sports");
    fillSelect(filterRide, rides, "All rides");
  };

  const getFilteredPhotos = () => {
    const country = filterCountry?.value || "all";
    const sport = filterSport?.value || "all";
    const ride = filterRide?.value || "all";
    const q = (filterSearch?.value || "").trim().toLowerCase();
    return catalogPhotos.filter((p) => {
      if (country !== "all" && p.country !== country) return false;
      if (sport !== "all" && p.type !== sport) return false;
      if (ride !== "all" && p.activityName !== ride) return false;
      if (q) {
        const hay = `${p.activityName} ${p.caption || ""} ${p.country} ${p.type}`.toLowerCase();
        if (!hay.includes(q)) return false;
      }
      return true;
    });
  };

  const appendPhotos = (slice, startIndex) => {
    const html = slice
      .map((p, i) => {
        const abs = startIndex + i;
        return `
      <button type="button" class="photo-card" data-photo-index="${abs}" aria-label="View ${escapeHtml(p.activityName)}">
        <img src="${escapeHtml(p.local)}" alt="${escapeHtml(p.caption || p.activityName || "Ride photo")}" loading="lazy" />
        <span class="photo-card-view">View</span>
        <figcaption>${escapeHtml(p.activityName || "")}${p.country ? ` · ${escapeHtml(p.country)}` : ""}</figcaption>
      </button>`;
      })
      .join("");
    photoGrid.insertAdjacentHTML("beforeend", html);
    photoGrid.querySelectorAll(".photo-card[data-photo-index]").forEach((btn) => {
      if (btn.dataset.bound) return;
      btn.dataset.bound = "1";
      btn.addEventListener("click", () => openLightbox(Number(btn.dataset.photoIndex)));
    });
  };

  const renderPhotoGrid = (reset = true) => {
    if (!photoGrid) return;
    filteredPhotos = getFilteredPhotos();
    if (galleryCount) {
      galleryCount.textContent = `${filteredPhotos.length} photo${filteredPhotos.length === 1 ? "" : "s"}`;
    }
    if (reset) {
      photoShown = 0;
      photoGrid.innerHTML = "";
    }
    if (!filteredPhotos.length) {
      photoGrid.innerHTML = `<p class="empty-note">No photos match these filters.</p>`;
      if (photoMoreWrap) photoMoreWrap.hidden = true;
      return;
    }
    const next = filteredPhotos.slice(photoShown, photoShown + PHOTO_STEP);
    appendPhotos(next, photoShown);
    photoShown += next.length;
    if (photoMoreWrap) photoMoreWrap.hidden = photoShown >= filteredPhotos.length;
  };

  const renderPhotos = (photos, activities) => {
    catalogPhotos = enrichPhotos(photos, activities);
    setupGalleryFilters(catalogPhotos);
    renderPhotoGrid(true);
  };

  const showLightboxSlide = (index) => {
    if (!filteredPhotos.length) return;
    lightboxIndex = ((index % filteredPhotos.length) + filteredPhotos.length) % filteredPhotos.length;
    const p = filteredPhotos[lightboxIndex];
    if (lightboxImage) {
      lightboxImage.src = p.local;
      lightboxImage.alt = p.caption || p.activityName || "Ride photo";
    }
    if (lightboxTitle) lightboxTitle.textContent = p.activityName || "Ride photo";
    if (lightboxMeta) {
      const bits = [p.country, p.type, formatDate(p.date), p.caption].filter(Boolean);
      lightboxMeta.textContent = bits.join(" · ");
    }
    if (lightboxCounter) lightboxCounter.textContent = `${lightboxIndex + 1} / ${filteredPhotos.length}`;
  };

  const openLightbox = (index) => {
    if (!lightbox || !filteredPhotos.length) return;
    showLightboxSlide(index);
    lightbox.hidden = false;
    lightbox.setAttribute("aria-hidden", "false");
    document.body.style.overflow = "hidden";
  };

  const closeLightbox = () => {
    if (!lightbox) return;
    lightbox.hidden = true;
    lightbox.setAttribute("aria-hidden", "true");
    document.body.style.overflow = "";
  };

  photoMoreBtn?.addEventListener("click", () => renderPhotoGrid(false));
  filterCountry?.addEventListener("change", () => renderPhotoGrid(true));
  filterSport?.addEventListener("change", () => renderPhotoGrid(true));
  filterRide?.addEventListener("change", () => renderPhotoGrid(true));
  filterSearch?.addEventListener("input", () => renderPhotoGrid(true));
  filterReset?.addEventListener("click", () => {
    if (filterCountry) filterCountry.value = "all";
    if (filterSport) filterSport.value = "all";
    if (filterRide) filterRide.value = "all";
    if (filterSearch) filterSearch.value = "";
    renderPhotoGrid(true);
  });

  document.querySelectorAll("[data-lightbox-close]").forEach((el) => {
    el.addEventListener("click", closeLightbox);
  });
  document.getElementById("lightbox-prev")?.addEventListener("click", () => showLightboxSlide(lightboxIndex - 1));
  document.getElementById("lightbox-next")?.addEventListener("click", () => showLightboxSlide(lightboxIndex + 1));
  document.getElementById("lightbox-prev-sm")?.addEventListener("click", () => showLightboxSlide(lightboxIndex - 1));
  document.getElementById("lightbox-next-sm")?.addEventListener("click", () => showLightboxSlide(lightboxIndex + 1));

  document.addEventListener("keydown", (e) => {
    if (!lightbox || lightbox.hidden) return;
    if (e.key === "Escape") closeLightbox();
    if (e.key === "ArrowLeft") showLightboxSlide(lightboxIndex - 1);
    if (e.key === "ArrowRight") showLightboxSlide(lightboxIndex + 1);
  });

  // touch swipe on lightbox image
  let touchX = null;
  lightboxImage?.addEventListener(
    "touchstart",
    (e) => {
      touchX = e.changedTouches[0].screenX;
    },
    { passive: true }
  );
  lightboxImage?.addEventListener(
    "touchend",
    (e) => {
      if (touchX == null) return;
      const dx = e.changedTouches[0].screenX - touchX;
      if (Math.abs(dx) > 40) {
        if (dx > 0) showLightboxSlide(lightboxIndex - 1);
        else showLightboxSlide(lightboxIndex + 1);
      }
      touchX = null;
    },
    { passive: true }
  );

  const RIDE_PAGE_SIZE = 8;
  let ridePage = 1;
  let filteredRides = [];
  const ridePagination = document.querySelector("#ride-pagination");
  const ridePages = document.querySelector("#ride-pages");
  const ridePageStatus = document.querySelector("#ride-page-status");
  const ridePrev = document.querySelector("#ride-prev");
  const rideNext = document.querySelector("#ride-next");

  const paintRidePage = () => {
    if (!rideList) return;
    const totalPages = Math.max(1, Math.ceil(filteredRides.length / RIDE_PAGE_SIZE));
    ridePage = Math.min(Math.max(1, ridePage), totalPages);
    const start = (ridePage - 1) * RIDE_PAGE_SIZE;
    const pageItems = filteredRides.slice(start, start + RIDE_PAGE_SIZE);

    rideList.innerHTML = pageItems
      .map((a) => {
        const dateLabel = formatDate(a.date);
        const desc = a.description
          ? a.description.slice(0, 120)
          : `${a.country || "—"} · ${a.type || a.sport || "Ride"}`;
        return `
        <li class="ride" data-id="${a.id}">
          <time datetime="${a.date || ""}">${dateLabel}</time>
          <div class="ride-body">
            <h3>${a.name || "Untitled"}</h3>
            <p>${desc}</p>
            <div class="ride-actions">
              <button type="button" data-map="${a.id}">Show on map</button>
              <a href="${a.strava_url}" target="_blank" rel="noopener noreferrer">Strava</a>
            </div>
          </div>
          <dl class="ride-metrics">
            <div><dt>Dist</dt><dd>${km(a.distance_m)} km</dd></div>
            <div><dt>Elev</dt><dd>${Math.round(a.elevation_m || 0)} m</dd></div>
            <div><dt>Avg</dt><dd>${speedKmh(a.average_speed_mps || 0)} km/h</dd></div>
          </dl>
        </li>`;
      })
      .join("");

    rideList.querySelectorAll("[data-map]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const id = Number(btn.getAttribute("data-map"));
        document.getElementById("map")?.scrollIntoView({ behavior: "smooth", block: "start" });
        setTimeout(() => highlightRide(id), 350);
      });
    });

    if (ridePagination) {
      ridePagination.hidden = filteredRides.length <= RIDE_PAGE_SIZE;
    }
    if (ridePages) {
      ridePages.innerHTML = "";
      for (let p = 1; p <= totalPages; p++) {
        const b = document.createElement("button");
        b.type = "button";
        b.className = `page-btn${p === ridePage ? " is-active" : ""}`;
        b.textContent = String(p);
        b.addEventListener("click", () => {
          ridePage = p;
          paintRidePage();
          document.getElementById("rides")?.scrollIntoView({ behavior: "smooth", block: "start" });
        });
        ridePages.appendChild(b);
      }
    }
    if (ridePageStatus) {
      const from = filteredRides.length ? start + 1 : 0;
      const to = Math.min(start + RIDE_PAGE_SIZE, filteredRides.length);
      ridePageStatus.textContent = `Showing ${from}–${to} of ${filteredRides.length} rides · page ${ridePage}/${totalPages}`;
    }
    if (ridePrev) ridePrev.disabled = ridePage <= 1;
    if (rideNext) rideNext.disabled = ridePage >= totalPages;
  };

  const renderRides = (activities) => {
    if (!rideList) return;
    if (!activities?.length) {
      rideList.innerHTML = `<li class="empty-note">No subscription needed: request a free Strava archive, then run <code>import-strava-export.ps1 -Path path\\to\\export.zip</code>.</li>`;
      if (ridePagination) ridePagination.hidden = true;
      return;
    }

    const sports = [...new Set(activities.map((a) => a.type || a.sport).filter(Boolean))].sort();
    if (sportFilter && sportFilter.options.length <= 1) {
      sports.forEach((s) => {
        const opt = document.createElement("option");
        opt.value = s;
        opt.textContent = s;
        sportFilter.appendChild(opt);
      });
    }

    const selected = sportFilter?.value || "all";
    filteredRides =
      selected === "all" ? activities.slice() : activities.filter((a) => (a.type || a.sport) === selected);
    ridePage = 1;
    paintRidePage();
  };

  ridePrev?.addEventListener("click", () => {
    ridePage -= 1;
    paintRidePage();
  });
  rideNext?.addEventListener("click", () => {
    ridePage += 1;
    paintRidePage();
  });

  const applyData = (data) => {
    stravaData = data;
    const a = data.athlete || {};
    const t = data.totals || {};

    // Keep curated Alton rider photo (do not overwrite with lower-res profile).
    const img = document.getElementById("athlete-photo");
    if (img) img.src = "assets/rider-alton.jpg";
    if (a.bio && a.bio.trim()) {
      const bio = document.getElementById("athlete-bio");
      // Only replace if export bio is meaningful (not empty)
      if (bio && a.bio.length > 40) bio.textContent = a.bio;
    }
    if (a.strava_url) {
      const link = document.getElementById("athlete-strava");
      if (link) {
        link.href = a.strava_url;
        link.textContent = `${a.firstname || ""} ${a.lastname || ""}`.trim() || "Strava profile";
      }
    }

    const distKm = Math.round((t.distance_m || 0) / 1000);
    const hrs = hours(t.moving_time_s || 0);
    const elev = Math.round(t.elevation_m || 0);
    const rides = t.activities || 0;

    const lede = document.getElementById("stats-lede");
    if (lede) {
      lede.textContent = data.synced_at
        ? `Live from Strava · last synced ${new Date(data.synced_at).toLocaleString()} · ${t.countries || 0} countries · ${t.photos || 0} photos`
        : "Synced Strava totals.";
    }

    animateCount(document.getElementById("stat-distance"), distKm);
    animateCount(document.getElementById("stat-hours"), hrs);
    animateCount(document.getElementById("stat-elev"), elev);
    animateCount(document.getElementById("stat-rides"), rides);

    if (syncStamp) {
      syncStamp.textContent = `Synced from Strava · ${rides} activities · ID ${a.id || "117895728"}`;
    }

    renderCountries(data.countries || []);
    renderPhotos(data.photos || [], data.activities || []);
    renderRides(data.activities || []);
    plotActivities(data.activities || []);
  };

  sportFilter?.addEventListener("change", () => {
    ridePage = 1;
    if (stravaData) renderRides(stravaData.activities || []);
  });

  initMap();

  fetch("data/strava.json")
    .then((r) => {
      if (!r.ok) throw new Error("no data");
      return r.json();
    })
    .then(applyData)
    .catch(() => {
      if (mapHint) {
        mapHint.textContent =
          "No data yet. Request a free Strava archive (Settings → My Account → Download), then run import-strava-export.ps1.";
      }
    });
})();
