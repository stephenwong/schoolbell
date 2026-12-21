"use strict";

(function (global) {
  var STORAGE_KEY = "schoolbell:yearGroups";
  var DEFAULT_SIG_KEY = "schoolbell:defaultYearsSig";
  var statusFilter = "upcoming";
  var sortDir = "desc";
  var hidePastSkipped = false;

  function readDefaultYears(row) {
    if (!row) return [];
    var raw = row.getAttribute("data-default-years") || "";
    if (!raw) return [];
    return raw.split("|").filter(function (v) { return v.length > 0; });
  }

  function storedYears(defaults) {
    var raw = global.localStorage.getItem(STORAGE_KEY);
    if (raw === null) return defaults.slice();
    var parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? parsed : defaults.slice();
  }

  function sortCards(list) {
    var cards = Array.prototype.slice.call(list.querySelectorAll(".notice-card"));
    if (cards.length < 2) return;
    cards.sort(function (a, b) {
      var da = a.getAttribute("data-start-date") || "";
      var db = b.getAttribute("data-start-date") || "";
      if (!da && !db) return 0;
      if (!da) return 1;
      if (!db) return -1;
      var dateCmp = da < db ? -1 : da > db ? 1 : 0;
      if (dateCmp !== 0) return sortDir === "desc" ? -dateCmp : dateCmp;
      var ta = a.getAttribute("data-start-time") || "";
      var tb = b.getAttribute("data-start-time") || "";
      var timeCmp = ta < tb ? -1 : ta > tb ? 1 : 0;
      if (timeCmp !== 0) return timeCmp;
      var titleA = ((a.querySelector(".notice-title") || a.querySelector(".skipped-title")) || {}).textContent || "";
      var titleB = ((b.querySelector(".notice-title") || b.querySelector(".skipped-title")) || {}).textContent || "";
      titleA = titleA.trim();
      titleB = titleB.trim();
      return titleA < titleB ? -1 : titleA > titleB ? 1 : 0;
    });
    var emptyState = list.querySelector("[data-empty-filter]");
    for (var i = 0; i < cards.length; i += 1) {
      if (emptyState) {
        list.insertBefore(cards[i], emptyState);
      } else {
        list.appendChild(cards[i]);
      }
    }
  }

  function loadSavedYears() {
    var defaultsRow = document.querySelector("[data-default-years]");
    var defaults = readDefaultYears(defaultsRow);
    var sig = defaults.join("|");
    try {
      var savedSig = global.localStorage.getItem(DEFAULT_SIG_KEY);
      if (!defaultsRow) return storedYears(defaults);
      if (savedSig !== sig) {
        if (!sig && savedSig) {
          var rawWithEmptyRow = global.localStorage.getItem(STORAGE_KEY);
          if (rawWithEmptyRow !== null) {
            var parsedWithEmptyRow = JSON.parse(rawWithEmptyRow);
            if (Array.isArray(parsedWithEmptyRow)) return parsedWithEmptyRow;
          }
        }
        global.localStorage.setItem(DEFAULT_SIG_KEY, sig);
        global.localStorage.setItem(STORAGE_KEY, JSON.stringify(defaults));
        return defaults.slice();
      }
      return storedYears(defaults);
    } catch (_err) {
      return defaults.slice();
    }
  }

  function saveYears(years) {
    try {
      global.localStorage.setItem(STORAGE_KEY, JSON.stringify(years));
    } catch (_err) {
      // Ignore storage errors in restricted environments
    }
  }

  function getSelectedYears() {
    var chips = document.querySelectorAll('[data-year-chip][aria-pressed="true"]');
    var selected = [];
    for (var i = 0; i < chips.length; i += 1) {
      selected.push(chips[i].getAttribute("data-year-chip"));
    }
    return selected;
  }

  function cardMatchesYears(card, selectedYears) {
    if (selectedYears.length === 0) return true;
    var attr = card.getAttribute("data-year-groups") || "all";
    if (attr === "all") return true;
    var cardYears = attr.split("|");
    for (var i = 0; i < selectedYears.length; i += 1) {
      if (cardYears.indexOf(selectedYears[i]) !== -1) return true;
    }
    return false;
  }

  function setStatusFilter(nextStatus) {
    statusFilter = nextStatus || "upcoming";
    var btns = document.querySelectorAll("[data-status-filter]");
    for (var i = 0; i < btns.length; i += 1) {
      btns[i].setAttribute(
        "aria-pressed",
        btns[i].getAttribute("data-status-filter") === statusFilter ? "true" : "false"
      );
    }
  }

  function toggleSortDir() {
    sortDir = sortDir === "asc" ? "desc" : "asc";
    return sortDir;
  }

  function toggleHidePastSkipped() {
    hidePastSkipped = !hidePastSkipped;
    return hidePastSkipped;
  }

  function clearYearFilters() {
    var chips = document.querySelectorAll("[data-year-chip]");
    for (var i = 0; i < chips.length; i += 1) {
      chips[i].setAttribute("aria-pressed", "false");
    }
    saveYears([]);
  }

  function updateToolbarSummary(summary) {
    var countKeys = ["upcoming", "pending", "approved", "skipped", "past"];
    for (var i = 0; i < countKeys.length; i += 1) {
      var key = countKeys[i];
      var el = document.querySelector('[data-count="' + key + '"]');
      if (el) el.textContent = String(summary[key + "Count"]);
    }

    var actionEl = document.querySelector("[data-meta-action]");
    if (actionEl) {
      actionEl.textContent = summary.actionCount + " action needed";
      actionEl.hidden = summary.actionCount === 0;
    }

    var reviewEl = document.querySelector("[data-meta-review]");
    if (reviewEl) {
      reviewEl.textContent = summary.reviewCount + " to double-check";
      reviewEl.hidden = summary.reviewCount === 0;
    }

    var skipRemainingBtn = document.querySelector("[data-skip-remaining]");
    if (skipRemainingBtn) skipRemainingBtn.hidden = summary.pendingCount === 0;

    var clearSkippedBtn = document.querySelector("[data-clear-skipped]");
    if (clearSkippedBtn) clearSkippedBtn.hidden = statusFilter !== "skipped" || summary.skippedCount === 0;

    var hidePastSkippedBtn = document.querySelector("[data-hide-past-skipped]");
    if (hidePastSkippedBtn) {
      hidePastSkippedBtn.hidden = statusFilter !== "past";
      hidePastSkippedBtn.setAttribute("aria-pressed", hidePastSkipped ? "true" : "false");
      hidePastSkippedBtn.textContent = hidePastSkipped ? "Show skipped" : "Hide skipped";
    }

    var resetBtn = document.querySelector("[data-year-reset]");
    if (resetBtn) resetBtn.hidden = summary.selectedYearsCount === 0;

    var hintEl = document.querySelector("[data-year-hint]");
    if (hintEl) {
      if (summary.selectedYearsCount > 0 && summary.hiddenByYear > 0) {
        hintEl.textContent =
          "Hiding " + summary.hiddenByYear + " other-year " + (summary.hiddenByYear === 1 ? "event" : "events");
        hintEl.hidden = false;
      } else {
        hintEl.hidden = true;
      }
    }
  }

  function matchesStatusFilter(status, sessionSkipped, isPast, filter, hidePastSkipped) {
    if (filter === "upcoming") return !isPast && (status !== "skipped" || sessionSkipped);
    if (filter === "pending") return !isPast && (status === "pending" || sessionSkipped);
    if (filter === "approved") return !isPast && status === "approved";
    if (filter === "skipped") return !isPast && status === "skipped";
    if (filter === "past") return isPast && (!hidePastSkipped || status !== "skipped");
    return false;
  }

  function applyFilters() {
    var list = document.getElementById("notice-list");
    if (!list) return;

    sortCards(list);
    var cards = list.querySelectorAll(".notice-card");
    var selectedYears = getSelectedYears();
    var today = formatTodayInfo();
    var todayIso = today.iso;
    var visibleCount = 0;
    var hiddenByYear = 0;
    var upcomingCount = 0;
    var pendingCount = 0;
    var approvedCount = 0;
    var skippedCount = 0;
    var pastCount = 0;
    var actionCount = 0;
    var reviewCount = 0;

    for (var i = 0; i < cards.length; i += 1) {
      var card = cards[i];
      var status = card.getAttribute("data-status") || "pending";
      var sessionSkipped = card.getAttribute("data-session-skipped") === "true";
      var effectiveEndDate = card.getAttribute("data-end-date") || card.getAttribute("data-start-date") || "";
      var isPast = effectiveEndDate !== "" && effectiveEndDate < todayIso;

      if (isPast) {
        pastCount += 1;
      } else {
        if (status !== "skipped") {
          upcomingCount += 1;
          if (card.getAttribute("data-action-required") === "true") actionCount += 1;
          if (card.getAttribute("data-needs-review") === "true") reviewCount += 1;
        }
        if (status === "pending") pendingCount += 1;
        else if (status === "approved") approvedCount += 1;
        else if (status === "skipped") skippedCount += 1;
      }

      var matchesStatus = matchesStatusFilter(
        status, sessionSkipped, isPast, statusFilter, hidePastSkipped
      );

      var matchesYear = cardMatchesYears(card, selectedYears);
      if (matchesStatus && !matchesYear) hiddenByYear += 1;

      var visible = matchesStatus && matchesYear;
      card.hidden = !visible;
      if (visible) visibleCount += 1;
    }

    updateToolbarSummary({
      upcomingCount: upcomingCount,
      pendingCount: pendingCount,
      approvedCount: approvedCount,
      skippedCount: skippedCount,
      pastCount: pastCount,
      actionCount: actionCount,
      reviewCount: reviewCount,
      selectedYearsCount: selectedYears.length,
      hiddenByYear: hiddenByYear,
    });

    var emptyState = list.querySelector("[data-empty-filter]");
    if (emptyState) emptyState.hidden = visibleCount > 0 || cards.length === 0;
    syncWeekDividers(list);
    syncTodayMarker(list, today);
  }

  function parseIsoDate(value) {
    if (typeof value !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(value)) return null;
    var parts = value.split("-");
    var year = Number(parts[0]);
    var month = Number(parts[1]);
    var day = Number(parts[2]);
    var parsed = new Date(year, month - 1, day);
    if (parsed.getFullYear() !== year || parsed.getMonth() !== month - 1 || parsed.getDate() !== day) return null;
    return parsed;
  }

  function formatTodayInfo(isoOverride) {
    var isoValue = isoOverride;
    if (isoValue === undefined) {
      // Prefer the server-rendered calendar-timezone date snapshot; after midnight
      // it intentionally stays fixed until a swapped list refreshes the attribute.
      var list = document.getElementById("notice-list");
      isoValue = list ? (list.getAttribute("data-today-iso") || "") : "";
    }
    var now = parseIsoDate(isoValue) || new Date();
    var yyyy = now.getFullYear();
    var mm = String(now.getMonth() + 1).padStart(2, "0");
    var dd = String(now.getDate()).padStart(2, "0");
    var iso = yyyy + "-" + mm + "-" + dd;
    var days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    var months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    var mondayOffset = (now.getDay() + 6) % 7;
    var monday = new Date(yyyy, now.getMonth(), now.getDate() - mondayOffset);
    var weekKey =
      monday.getFullYear() +
      "-" +
      String(monday.getMonth() + 1).padStart(2, "0") +
      "-" +
      String(monday.getDate()).padStart(2, "0");
    return {
      iso: iso,
      weekKey: weekKey,
      label: "Today \u00b7 " + days[now.getDay()] + " " + now.getDate() + " " + months[now.getMonth()],
    };
  }

  function removeElements(container, selector) {
    var elements = container.querySelectorAll(selector);
    for (var i = 0; i < elements.length; i += 1) {
      elements[i].parentNode.removeChild(elements[i]);
    }
  }

  function syncTodayMarker(list, today) {
    removeElements(list, ".today-marker");
    var currentToday = today || formatTodayInfo();
    var dividers = list.querySelectorAll(".week-divider");
    for (var d = 0; d < dividers.length; d += 1) {
      if (dividers[d].getAttribute("data-week-divider") === currentToday.weekKey) {
        dividers[d].classList.add("is-current-week");
      } else {
        dividers[d].classList.remove("is-current-week");
      }
    }

    var cards = list.querySelectorAll(".notice-card");
    var datedCards = [];
    for (var j = 0; j < cards.length; j += 1) {
      var c = cards[j];
      if (!c.hidden && c.getAttribute("data-start-date")) {
        datedCards.push(c);
      }
    }
    if (datedCards.length === 0) return;

    var insertBeforeEl = null;
    for (var k = 0; k < datedCards.length; k += 1) {
      var cardDate = datedCards[k].getAttribute("data-start-date");
      if (sortDir === "desc" ? cardDate <= currentToday.iso : cardDate >= currentToday.iso) {
        insertBeforeEl = datedCards[k];
        break;
      }
    }

    if (insertBeforeEl && insertBeforeEl.previousElementSibling) {
      if (insertBeforeEl.previousElementSibling.classList.contains("week-divider")) {
        insertBeforeEl = insertBeforeEl.previousElementSibling;
      }
    }

    var marker = document.createElement("div");
    marker.className = "today-marker";
    marker.setAttribute("role", "separator");
    marker.setAttribute("aria-label", currentToday.label);

    var pill = document.createElement("span");
    pill.className = "today-marker-pill";
    pill.textContent = currentToday.label;
    marker.appendChild(pill);

    if (insertBeforeEl) {
      list.insertBefore(marker, insertBeforeEl);
    } else {
      var lastDated = datedCards[datedCards.length - 1];
      list.insertBefore(marker, lastDated.nextSibling);
    }
  }

  function syncWeekDividers(list) {
    removeElements(list, ".week-divider");

    var cards = list.querySelectorAll(".notice-card");
    var lastWeekKey = null;
    for (var j = 0; j < cards.length; j += 1) {
      var card = cards[j];
      if (card.hidden) continue;

      var weekKey = card.getAttribute("data-week-key") || "tbd";
      if (weekKey === lastWeekKey) continue;
      lastWeekKey = weekKey;

      var label = card.getAttribute("data-week-label") || "Date TBC";
      var range = card.getAttribute("data-week-range") || "";

      var divider = document.createElement("div");
      divider.className = "week-divider";
      divider.setAttribute("role", "separator");
      divider.setAttribute("aria-label", label);
      divider.setAttribute("data-week-divider", weekKey);

      var labelEl = document.createElement("span");
      labelEl.className = "week-divider-label";
      labelEl.textContent = label;
      divider.appendChild(labelEl);

      if (range) {
        var rangeEl = document.createElement("span");
        rangeEl.className = "week-divider-range";
        rangeEl.textContent = range;
        divider.appendChild(rangeEl);
      }

      list.insertBefore(divider, card);
    }
  }

  function initFilters() {
    var savedYears = loadSavedYears();
    var chips = document.querySelectorAll("[data-year-chip]");
    for (var i = 0; i < chips.length; i += 1) {
      var year = chips[i].getAttribute("data-year-chip");
      if (savedYears.indexOf(year) !== -1) {
        chips[i].setAttribute("aria-pressed", "true");
      }
    }
    applyFilters();
  }

  global.SchoolBellFilters = {
    applyFilters: applyFilters,
    clearYearFilters: clearYearFilters,
    getSelectedYears: getSelectedYears,
    initFilters: initFilters,
    saveYears: saveYears,
    setStatusFilter: setStatusFilter,
    toggleHidePastSkipped: toggleHidePastSkipped,
    toggleSortDir: toggleSortDir,
  };
})(window);
