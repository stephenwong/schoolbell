"use strict";

(function () {
  var STORAGE_KEY = "schoolbell:yearGroups";
  var DEFAULT_YEARS = ["Year 1", "Year 5"];
  var statusFilter = "all";
  var sortDir = "asc";

  function sortCards(list) {
    var cards = Array.prototype.slice.call(list.querySelectorAll(".notice-card"));
    if (cards.length < 2) return;
    cards.sort(function (a, b) {
      var da = a.getAttribute("data-start-date") || "9999-99-99";
      var db = b.getAttribute("data-start-date") || "9999-99-99";
      var ta = a.getAttribute("data-start-time") || "";
      var tb = b.getAttribute("data-start-time") || "";
      var cmp = da.localeCompare(db) || ta.localeCompare(tb);
      return sortDir === "desc" ? -cmp : cmp;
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

  document.addEventListener("htmx:configRequest", function (event) {
    var meta = document.querySelector('meta[name="csrf-token"]');
    if (meta && meta.content) {
      event.detail.headers["X-CSRF-Token"] = meta.content;
    }
  });

  function loadSavedYears() {
    try {
      var raw = window.localStorage.getItem(STORAGE_KEY);
      if (raw === null) return DEFAULT_YEARS.slice();
      var parsed = JSON.parse(raw);
      return Array.isArray(parsed) ? parsed : DEFAULT_YEARS.slice();
    } catch (_err) {
      return DEFAULT_YEARS.slice();
    }
  }

  function saveYears(years) {
    try {
      window.localStorage.setItem(STORAGE_KEY, JSON.stringify(years));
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
    statusFilter = nextStatus || "all";
    var btns = document.querySelectorAll("[data-status-filter]");
    for (var i = 0; i < btns.length; i += 1) {
      btns[i].setAttribute(
        "aria-pressed",
        btns[i].getAttribute("data-status-filter") === statusFilter ? "true" : "false"
      );
    }
  }

  function clearYearFilters() {
    var chips = document.querySelectorAll("[data-year-chip]");
    for (var i = 0; i < chips.length; i += 1) {
      chips[i].setAttribute("aria-pressed", "false");
    }
    saveYears([]);
  }

  function updateToolbarSummary(summary) {
    var pendingEl = document.querySelector('[data-count="pending"]');
    var allEl = document.querySelector('[data-count="all"]');
    if (pendingEl) pendingEl.textContent = String(summary.pendingCount);
    if (allEl) allEl.textContent = String(summary.totalCount);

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

  function applyFilters() {
    var list = document.getElementById("notice-list");
    if (!list) return;

    sortCards(list);
    var cards = list.querySelectorAll(".notice-card");
    var selectedYears = getSelectedYears();
    var visibleCount = 0;
    var hiddenByYear = 0;
    var pendingCount = 0;
    var actionCount = 0;
    var reviewCount = 0;

    for (var i = 0; i < cards.length; i += 1) {
      var card = cards[i];
      var status = card.getAttribute("data-status") || "pending";
      if (status === "pending") pendingCount += 1;
      if (status !== "skipped") {
        if (card.getAttribute("data-action-required") === "true") actionCount += 1;
        if (card.getAttribute("data-needs-review") === "true") reviewCount += 1;
      }

      var matchesStatus = statusFilter === "all" || status === "pending";
      var matchesYear = cardMatchesYears(card, selectedYears);
      if (matchesStatus && !matchesYear) hiddenByYear += 1;

      var visible = matchesStatus && matchesYear;
      card.hidden = !visible;
      if (visible) visibleCount += 1;
    }

    updateToolbarSummary({
      totalCount: cards.length,
      pendingCount: pendingCount,
      actionCount: actionCount,
      reviewCount: reviewCount,
      selectedYearsCount: selectedYears.length,
      hiddenByYear: hiddenByYear,
    });

    var emptyState = list.querySelector("[data-empty-filter]");
    if (emptyState) emptyState.hidden = visibleCount > 0 || cards.length === 0;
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

  document.addEventListener("click", function (event) {
    var sortBtn = event.target.closest("[data-sort-toggle]");
    if (sortBtn) {
      sortDir = sortDir === "asc" ? "desc" : "asc";
      sortBtn.setAttribute("data-sort-dir", sortDir);
      sortBtn.textContent = sortDir === "asc" ? "Date: Soonest \u2191" : "Date: Latest \u2193";
      applyFilters();
      return;
    }

    var editBtn = event.target.closest("[data-edit-toggle]");
    if (editBtn) {
      var card = editBtn.closest(".notice-card");
      var drawer = card && card.querySelector("[data-edit-drawer]");
      if (drawer) {
        var opening = drawer.hidden;
        drawer.hidden = !opening;
        editBtn.setAttribute("aria-expanded", opening ? "true" : "false");
      }
      return;
    }

    var statusBtn = event.target.closest("[data-status-filter]");
    if (statusBtn) {
      setStatusFilter(statusBtn.getAttribute("data-status-filter"));
      applyFilters();
      return;
    }

    var yearChip = event.target.closest("[data-year-chip]");
    if (yearChip) {
      var pressed = yearChip.getAttribute("aria-pressed") === "true";
      yearChip.setAttribute("aria-pressed", pressed ? "false" : "true");
      saveYears(getSelectedYears());
      applyFilters();
      return;
    }

    if (event.target.closest("[data-year-reset]")) {
      clearYearFilters();
      applyFilters();
      return;
    }

    if (event.target.closest("[data-clear-all-filters]")) {
      setStatusFilter("all");
      clearYearFilters();
      applyFilters();
    }
  });

  document.addEventListener("DOMContentLoaded", initFilters);
  document.addEventListener("htmx:afterSwap", applyFilters);
})();
