"use strict";

(function () {
  var filters = window.SchoolBellFilters;

  document.addEventListener("htmx:configRequest", function (event) {
    var meta = document.querySelector('meta[name="csrf-token"]');
    if (meta && meta.content) {
      event.detail.headers["X-CSRF-Token"] = meta.content;
    }
  });

  document.addEventListener("click", function (event) {
    var sortBtn = event.target.closest("[data-sort-toggle]");
    if (sortBtn) {
      var sortDir = filters.toggleSortDir();
      sortBtn.setAttribute("data-sort-dir", sortDir);
      sortBtn.textContent = sortDir === "asc" ? "Date: Soonest \u2191" : "Date: Latest \u2193";
      filters.applyFilters();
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
      var sessionSkippedCards = document.querySelectorAll("[data-session-skipped]");
      for (var i = 0; i < sessionSkippedCards.length; i += 1) {
        sessionSkippedCards[i].removeAttribute("data-session-skipped");
      }
      filters.setStatusFilter(statusBtn.getAttribute("data-status-filter"));
      filters.applyFilters();
      return;
    }

    var yearChip = event.target.closest("[data-year-chip]");
    if (yearChip) {
      var pressed = yearChip.getAttribute("aria-pressed") === "true";
      yearChip.setAttribute("aria-pressed", pressed ? "false" : "true");
      filters.saveYears(filters.getSelectedYears());
      filters.applyFilters();
      return;
    }

    if (event.target.closest("[data-year-reset]")) {
      filters.clearYearFilters();
      filters.applyFilters();
      return;
    }

    if (event.target.closest("[data-clear-all-filters]")) {
      filters.setStatusFilter("upcoming");
      filters.clearYearFilters();
      filters.applyFilters();
    }
  });

  document.addEventListener("DOMContentLoaded", filters.initFilters);
  document.addEventListener("htmx:afterSwap", function (event) {
    var target = event && event.detail && event.detail.target;
    var swapped = target && target.classList && target.classList.contains("notice-card-skipped") ? target : null;
    if (!swapped && target && target.querySelectorAll) {
      var cards = target.querySelectorAll(".notice-card");
      if (cards.length === 1 && cards[0].classList.contains("notice-card-skipped")) {
        swapped = cards[0];
      }
    }
    if (swapped) {
      swapped.setAttribute("data-session-skipped", "true");
    }
    filters.applyFilters();
  });
})();
