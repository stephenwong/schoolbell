"use strict";

(function () {
  var search = window.SchoolBellSearch;
  var filters = window.SchoolBellFilters;
  var routines = window.SchoolBellRoutines;
  var merge = window.SchoolBellMerge;

  function isPlainTextResponse(text) {
    return (text || "").trim().charAt(0) !== "<";
  }

  // BL-027/BL-030: expandable per-newsletter riso cards on /newsletters.
  // The pill is a native <button>; this one function routes the pill click,
  // header-grid clicks, and the #nl-<sha> force-open so .is-open,
  // aria-expanded, panel visibility, and the pill label always agree.
  function toggleNewsletterRow(btn, forceOpen) {
    if (!btn) return;
    var panel = document.getElementById(btn.getAttribute("data-newsletter-toggle"));
    if (!panel) return;
    var open = typeof forceOpen === "boolean" ? forceOpen : panel.hidden;
    panel.hidden = !open;
    btn.setAttribute("aria-expanded", open ? "true" : "false");
    var card = btn.closest ? btn.closest(".nl-card") : null;
    if (card) card.classList.toggle("is-open", open);
    var label = btn.querySelector(".nl-expand-label");
    var count = btn.getAttribute("data-item-count");
    if (label && count) {
      label.textContent = open ? "Hide" : count + " item" + (count === "1" ? "" : "s");
    }
  }

  function initNewsletters() {
    if (window.location.hash.indexOf("#nl-") !== 0) return;
    var row = document.getElementById(window.location.hash.slice(1));
    if (!row) return;
    toggleNewsletterRow(row.querySelector("[data-newsletter-toggle]"), true);
    filters.scrollAndHighlight(row);
  }

  document.addEventListener("htmx:beforeSwap", function (event) {
    var detail = event && event.detail;
    var xhr = detail && detail.xhr;
    if (!detail || !xhr || xhr.status < 400) return;
    var response = typeof detail.serverResponse === "string" ? detail.serverResponse : (xhr.responseText || "");
    var trimmed = response.trim();
    var lower = trimmed.toLowerCase();
    // Only server-rendered HTMX error partials may swap (partials-only invariant; never raw halt text or full pages).
    if (isPlainTextResponse(response) || lower.indexOf("<!doctype") === 0 || lower.indexOf("<html") === 0) return;
    detail.shouldSwap = true;
    detail.isError = false;
  });

  document.addEventListener("htmx:configRequest", function (event) {
    var meta = document.querySelector('meta[name="csrf-token"]');
    if (meta && meta.content) {
      event.detail.headers["X-CSRF-Token"] = meta.content;
    }
  });

  document.addEventListener("click", function (event) {
    // First, because most of the handlers below stop here once they match.
    var openMenus = document.querySelectorAll("[data-toolbar-actions][open]");
    for (var m = 0; m < openMenus.length; m += 1) {
      if (!openMenus[m].contains(event.target)) openMenus[m].removeAttribute("open");
    }

    var actionItem = event.target.closest("[data-toolbar-action-item]");
    if (actionItem) {
      var parentMenu = actionItem.closest("[data-toolbar-actions]");
      if (parentMenu) parentMenu.removeAttribute("open");
    }

    var sortBtn = event.target.closest("[data-sort-toggle]");
    if (sortBtn) {
      var sortDir = filters.toggleSortDir();
      sortBtn.setAttribute("data-sort-dir", sortDir);
      var sortLabel = sortBtn.getAttribute(sortDir === "asc" ? "data-label-asc" : "data-label-desc");
      sortBtn.textContent = sortLabel || (sortDir === "asc" ? "Date: Soonest \u2191" : "Date: Latest \u2193");
      filters.applyFilters();
      return;
    }

    if (event.target.closest("[data-hide-past-skipped]")) {
      filters.toggleHidePastSkipped();
      filters.applyFilters();
      return;
    }

    var nlToggle = event.target.closest("[data-newsletter-toggle]");
    if (nlToggle) {
      toggleNewsletterRow(nlToggle);
      return;
    }

    // BL-030: only header-grid clicks toggle — the tray now lives inside
    // the card, so a bare card match would collapse it on tray clicks.
    var nlHeader = event.target.closest(".nl-header-grid");
    var nlCard = nlHeader && nlHeader.closest('.nl-card[data-has-items="true"]');
    if (nlCard && !event.target.closest("a, button, form, input, label, summary")) {
      toggleNewsletterRow(nlCard.querySelector("[data-newsletter-toggle]"));
      return;
    }

    var editBtn = event.target.closest("[data-edit-toggle]");
    if (editBtn) {
      var targetId = editBtn.getAttribute("aria-controls");
      var container = editBtn.closest(".notice-card, .toolbar");
      var drawer = (targetId && document.getElementById(targetId)) || (container && container.querySelector("[data-edit-drawer]"));
      if (drawer) {
        var opening = drawer.hidden;
        drawer.hidden = !opening;
        editBtn.setAttribute("aria-expanded", opening ? "true" : "false");
      }
      return;
    }

    var routineStatusBtn = event.target.closest("[data-routine-status-filter]");
    if (routineStatusBtn) {
      var routineSessionSkipped = document.querySelectorAll("[data-routine-list] [data-session-skipped]");
      for (var r = 0; r < routineSessionSkipped.length; r += 1) {
        routineSessionSkipped[r].removeAttribute("data-session-skipped");
      }
      routines.applyRoutineStatusFilter(routineStatusBtn.getAttribute("data-routine-status-filter"));
      if (search.isActive()) search.syncAddress();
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
      if (search.isActive()) search.syncAddress();
      return;
    }

    // "Show 2 in Past" under an empty search. Past counts include skipped
    // events, so they must be showing before the tab opens.
    var searchTabBtn = event.target.closest("[data-search-tab]");
    if (searchTabBtn) {
      var tabPill = search.pillFor(searchTabBtn.getAttribute("data-search-tab"));
      filters.showPastSkipped();
      tabPill.click();
      tabPill.focus();
      return;
    }

    if (event.target.closest("[data-clear-all-filters]")) {
      filters.setStatusFilter("upcoming");
      filters.applyFilters();
      var anyVisible = document.querySelector("#notice-list .notice-card:not([hidden])");
      if (!anyVisible && filters.getSelectedYears().length > 0) {
        window.location.href = window.location.pathname + "?all=1";
      }
      return;
    }

    var mergeToggle = event.target.closest("[data-merge-mode-toggle]");
    if (mergeToggle) {
      merge.setMode(mergeToggle.getAttribute("aria-pressed") !== "true");
      return;
    }

    if (event.target.closest("[data-merge-cancel]")) {
      merge.setMode(false);
      return;
    }

    if (event.target.closest("[data-merge-open]")) {
      merge.openDialog();
      return;
    }

    if (event.target.closest("[data-merge-dialog-close]")) {
      merge.closeDialog();
    }
  });

  document.addEventListener("change", function (event) {
    var checkbox = event.target.closest("[data-merge-select]");
    if (checkbox) {
      var card = checkbox.closest(".notice-card");
      if (card) card.classList.toggle("is-merge-selected", checkbox.checked);
      merge.updateBar();
    }
  });

  // BL-030: the newsletter pill is a native <button>, so Enter/Space fire
  // click natively (handled above) — no bespoke key handlers remain here.
  document.addEventListener("keydown", function (event) {
    if (event.key !== "Escape") return;
    var openMenus = document.querySelectorAll("[data-toolbar-actions][open]");
    for (var i = 0; i < openMenus.length; i += 1) {
      openMenus[i].removeAttribute("open");
    }
  });

  function applyPageFilters() {
    filters.applyFilters();
    routines.syncRoutineCounts();
    var activeRoutinePill = document.querySelector('[data-routine-status-filter][aria-pressed="true"]');
    if (activeRoutinePill && document.querySelector("[data-routine-list]")) {
      routines.applyRoutineStatusFilter(activeRoutinePill.getAttribute("data-routine-status-filter"));
    }
  }

  function applySearch() {
    applyPageFilters();
    merge.keepMatching(search.matches);
  }

  document.addEventListener("DOMContentLoaded", function () {
    search.init(applySearch, merge.forgetUnticked);
    filters.initFilters();
    routines.initRoutines();
    search.syncLinks();
    initNewsletters();
  });

  function clearHtmxErrors() {
    filters.removeElements(document.querySelectorAll("[data-htmx-error]"));
  }

  // Reads the status, not the class: htmx gives a new card the old card's
  // class until the swap settles, which is after this runs.
  function isSkippedCard(element) {
    var status = element.getAttribute("data-status") || element.getAttribute("data-routine-status");
    return element.classList.contains("notice-card") && status === "skipped";
  }

  function runPostSwapCleanup(event) {
    var target = event && event.detail && (event.detail.elt || event.target);
    var swapped = target && target.classList && isSkippedCard(target) ? target : null;
    if (!swapped && target && target.querySelectorAll) {
      var cards = target.querySelectorAll(".notice-card");
      if (cards.length === 1 && isSkippedCard(cards[0])) {
        swapped = cards[0];
      }
    }
    if (swapped) {
      swapped.setAttribute("data-session-skipped", "true");
    }
    applyPageFilters();
    // layout.erb loads merge-dialog.js before app.js, so SchoolBellMerge is always available here.
    var mergeToggle = document.querySelector("[data-merge-mode-toggle]");
    merge.setMode(!!mergeToggle && mergeToggle.getAttribute("aria-pressed") === "true");
    if (target && target.id === "notice-list") {
      merge.closeDialog();
      merge.setMode(false);
    }
  }

  document.addEventListener("htmx:afterSwap", function (event) {
    var xhr = event && event.detail && event.detail.xhr;
    if (xhr && xhr.status < 400) clearHtmxErrors();
    runPostSwapCleanup(event);
  });

  // Empty-body deletes (2xx, "") never fire afterSwap under HTMX outerHTML
  // swaps, so refresh the page's counts from afterRequest instead. Not the full
  // swap cleanup: here the event names the whole list, which would end a merge.
  document.addEventListener("htmx:afterRequest", function (event) {
    var xhr = event && event.detail && event.detail.xhr;
    if (!xhr || xhr.status < 200 || xhr.status >= 300) return;
    if (xhr.responseText.trim() !== "") return;
    clearHtmxErrors();
    applyPageFilters();
    merge.updateBar();
  });

  function showHtmxError(message) {
    clearHtmxErrors();
    var banner = filters.createAlert(message, "data-htmx-error", "true");
    var dialog = document.getElementById("merge-dialog");
    var dialogBody = dialog && dialog.open ? dialog.querySelector("[data-merge-dialog-body]") : null;
    if (dialogBody) {
      dialogBody.insertBefore(banner, dialogBody.firstChild);
      return;
    }
    var list = document.getElementById("notice-list");
    var container = list || document.querySelector("main");
    if (!container) return;
    container.insertBefore(banner, container.firstChild);
  }

  document.addEventListener("htmx:responseError", function (event) {
    var xhr = event && event.detail && event.detail.xhr;
    var status = xhr ? xhr.status : 0;
    var plainText = xhr && xhr.responseText ? xhr.responseText.trim() : "";
    var message;
    if (plainText && isPlainTextResponse(plainText)) {
      message = plainText;
    } else if (status >= 400) {
      message = "Action failed (HTTP " + status + "). Please refresh and try again.";
    } else {
      message = "Action failed. Please try again.";
    }
    showHtmxError(message);
  });

  document.addEventListener("htmx:sendError", function () {
    showHtmxError("Network error. Please check your connection and try again.");
  });
})();
