"use strict";

(function () {
  var filters = window.SchoolBellFilters;

  document.addEventListener("htmx:beforeSwap", function (event) {
    var detail = event && event.detail;
    var xhr = detail && detail.xhr;
    if (!detail || !xhr || xhr.status < 400) return;
    var response = typeof detail.serverResponse === "string" ? detail.serverResponse : (xhr.responseText || "");
    var trimmed = response.trim();
    var lower = trimmed.toLowerCase();
    if (trimmed.charAt(0) !== "<" || lower.indexOf("<!doctype") === 0 || lower.indexOf("<html") === 0) return;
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
      applyRoutineStatusFilter(routineStatusBtn.getAttribute("data-routine-status-filter"));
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
      window.SchoolBellMerge.setMode(mergeToggle.getAttribute("aria-pressed") !== "true");
      return;
    }

    if (event.target.closest("[data-merge-cancel]")) {
      window.SchoolBellMerge.setMode(false);
      return;
    }

    if (event.target.closest("[data-merge-open]")) {
      window.SchoolBellMerge.openDialog();
      return;
    }

    if (event.target.closest("[data-merge-dialog-close]")) {
      window.SchoolBellMerge.closeDialog();
    }
  });

  document.addEventListener("change", function (event) {
    var checkbox = event.target.closest("[data-merge-select]");
    if (checkbox) {
      var card = checkbox.closest(".notice-card");
      if (card) card.classList.toggle("is-merge-selected", checkbox.checked);
      window.SchoolBellMerge.updateBar();
    }
  });

  document.addEventListener("DOMContentLoaded", filters.initFilters);
  document.addEventListener("submit", function (event) {
    var submitForm = event.target;
    if (submitForm && submitForm.querySelector && submitForm.querySelector('input[name="days_of_week[]"]')) {
      var checkedDays = submitForm.querySelectorAll('input[name="days_of_week[]"]:checked');
      if (checkedDays.length === 0) {
        event.preventDefault();
        event.stopPropagation();
        showRoutineWeekdayError(submitForm);
        return;
      }
    }
    var form = event.target.closest("[data-busy-form]");
    if (!form) return;
    if (form.getAttribute("data-busy-active") === "true") {
      event.preventDefault();
      event.stopPropagation();
      return;
    }
    form.setAttribute("data-busy-active", "true");

    var activeBtn = event.submitter || form.querySelector('button[type="submit"]');
    var label = form.getAttribute("data-busy-label");
    if (activeBtn) {
      if (!activeBtn.hasAttribute("data-original-label")) {
        activeBtn.setAttribute("data-original-label", activeBtn.textContent);
      }
      if (label) {
        activeBtn.textContent = label;
      }
      activeBtn.classList.add("is-busy");
      activeBtn.setAttribute("aria-busy", "true");
    }

    var submitButtons = document.querySelectorAll('[data-busy-form] button[type="submit"]');
    for (var i = 0; i < submitButtons.length; i += 1) {
      submitButtons[i].disabled = true;
    }

    var banner = document.querySelector("[data-ingest-status]");
    if (banner) {
      banner.hidden = false;
      var prefersReduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
      if (banner.scrollIntoView) {
        banner.scrollIntoView({ behavior: prefersReduced ? "auto" : "smooth", block: "nearest" });
      }
    }
  }, true);

  window.addEventListener("pageshow", function () {
    var busyForms = document.querySelectorAll('[data-busy-form][data-busy-active="true"]');
    for (var i = 0; i < busyForms.length; i += 1) {
      busyForms[i].removeAttribute("data-busy-active");
    }

    var submitButtons = document.querySelectorAll('[data-busy-form] button[type="submit"]');
    for (var j = 0; j < submitButtons.length; j += 1) {
      var btn = submitButtons[j];
      btn.disabled = false;
      btn.classList.remove("is-busy");
      btn.removeAttribute("aria-busy");
      if (btn.hasAttribute("data-original-label")) {
        btn.textContent = btn.getAttribute("data-original-label");
      }
    }

    var banner = document.querySelector("[data-ingest-status]");
    if (banner) {
      banner.hidden = true;
    }
  });

  function clearHtmxErrors() {
    var banners = document.querySelectorAll("[data-htmx-error]");
    for (var i = 0; i < banners.length; i += 1) {
      if (banners[i].parentNode) banners[i].parentNode.removeChild(banners[i]);
    }
  }

  function showRoutineWeekdayError(form) {
    var existing = form.querySelector("[data-routine-weekday-error]");
    if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
    var banner = document.createElement("div");
    banner.className = "alert alert-danger";
    banner.setAttribute("role", "alert");
    banner.setAttribute("data-routine-weekday-error", "true");
    banner.textContent = "Select at least one weekday for the routine";
    form.insertBefore(banner, form.firstChild);
    var fieldset = form.querySelector(".day-picker-fieldset") || form.querySelector("fieldset");
    if (fieldset) {
      fieldset.setAttribute("tabindex", "-1");
      if (fieldset.focus) fieldset.focus();
    }
  }

  function runPostSwapCleanup(event) {
    var target = event && event.detail && (event.detail.elt || event.target);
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
    syncRoutineCounts();
    var activeRoutinePill = document.querySelector('[data-routine-status-filter][aria-pressed="true"]');
    if (activeRoutinePill && document.querySelector("[data-routine-list]")) {
      applyRoutineStatusFilter(activeRoutinePill.getAttribute("data-routine-status-filter"));
    }
    // layout.erb loads merge-dialog.js before app.js, so SchoolBellMerge is always available here.
    var mergeToggle = document.querySelector("[data-merge-mode-toggle]");
    window.SchoolBellMerge.setMode(!!mergeToggle && mergeToggle.getAttribute("aria-pressed") === "true");
    if (target && target.id === "notice-list") {
      window.SchoolBellMerge.closeDialog();
      window.SchoolBellMerge.setMode(false);
    }
  }

  document.addEventListener("htmx:afterSwap", function (event) {
    var xhr = event && event.detail && event.detail.xhr;
    if (xhr && xhr.status < 400) clearHtmxErrors();
    runPostSwapCleanup(event);
  });

  // Empty-body deletes (2xx, "") never fire afterSwap under HTMX outerHTML
  // swaps, so rerun the same cleanup from afterRequest for those responses.
  document.addEventListener("htmx:afterRequest", function (event) {
    var xhr = event && event.detail && event.detail.xhr;
    if (!xhr || xhr.status < 200 || xhr.status >= 300) return;
    if (!xhr.responseText || xhr.responseText.trim() !== "") return;
    clearHtmxErrors();
    runPostSwapCleanup(event);
  });

  function showHtmxError(message) {
    clearHtmxErrors();
    var banner = document.createElement("div");
    banner.className = "alert alert-danger";
    banner.setAttribute("role", "alert");
    banner.setAttribute("data-htmx-error", "true");
    banner.textContent = message;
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
    if (plainText && plainText.charAt(0) !== "<") {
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

  function routineDefaultYears() {
    var row = document.querySelector("[data-default-years]");
    if (!row || row.getAttribute("data-show-all-years") === "true") return [];
    var raw = row.getAttribute("data-default-years") || "";
    return raw.split("|").filter(function (value) { return value.length > 0; });
  }

  function routineCardMatchesYears(card, selectedYears) {
    if (!selectedYears || selectedYears.length === 0) return true;
    var attr = card.getAttribute("data-year-groups") || "all";
    if (attr === "all") return true;
    var cardYears = attr.split("|");
    for (var i = 0; i < selectedYears.length; i += 1) {
      if (cardYears.indexOf(selectedYears[i]) !== -1) return true;
    }
    return false;
  }

  function applyRoutineStatusFilter(filter) {
    var btns = document.querySelectorAll("[data-routine-status-filter]");
    for (var i = 0; i < btns.length; i += 1) {
      btns[i].setAttribute("aria-pressed", btns[i].getAttribute("data-routine-status-filter") === filter ? "true" : "false");
    }
    var selectedYears = routineDefaultYears();
    var cards = document.querySelectorAll("[data-routine-list] [data-routine-status]");
    for (var j = 0; j < cards.length; j += 1) {
      var status = cards[j].getAttribute("data-routine-status");
      var yearMismatch = !routineCardMatchesYears(cards[j], selectedYears);
      cards[j].hidden = (filter !== "all" && status !== filter) || yearMismatch;
    }
    var list = document.querySelector("[data-routine-list]");
    if (list) syncRoutineList(list);
  }

  function routineCardTitle(card) {
    var el = card.querySelector(".notice-title") || card.querySelector(".skipped-title");
    return el ? el.textContent.trim().toLowerCase() : "";
  }

  function parseTermSortKey(key) {
    var first = key.indexOf("|");
    var last = key.lastIndexOf("|");
    if (first < 0 || last <= first) return { bucket: 9, middle: key, tail: 0 };
    return {
      bucket: parseInt(key.slice(0, first), 10) || 0,
      middle: key.slice(first + 1, last),
      tail: parseInt(key.slice(last + 1), 10) || 0
    };
  }

  function compareTermSortKeys(a, b) {
    var pa = parseTermSortKey(a.getAttribute("data-term-sort-key") || "");
    var pb = parseTermSortKey(b.getAttribute("data-term-sort-key") || "");
    if (pa.bucket !== pb.bucket) return pa.bucket - pb.bucket;
    if (pa.middle !== pb.middle) return pa.middle < pb.middle ? -1 : 1;
    if (pa.tail !== pb.tail) return pa.tail - pb.tail;
    var ta = routineCardTitle(a);
    var tb = routineCardTitle(b);
    return ta < tb ? -1 : ta > tb ? 1 : 0;
  }

  function syncRoutineList(list) {
    var dividers = list.querySelectorAll("[data-term-divider]");
    for (var d = 0; d < dividers.length; d += 1) {
      dividers[d].parentNode.removeChild(dividers[d]);
    }

    var cards = Array.prototype.slice.call(list.querySelectorAll("[data-routine-status]"));
    cards.sort(compareTermSortKeys);
    for (var i = 0; i < cards.length; i += 1) {
      list.appendChild(cards[i]);
    }

    var lastKey = null;
    for (var j = 0; j < cards.length; j += 1) {
      var card = cards[j];
      if (card.hidden) continue;
      var key = card.getAttribute("data-term-key") || "no-term";
      if (key === lastKey) continue;
      lastKey = key;
      list.insertBefore(buildTermDivider(card, key), card);
    }
  }

  function buildTermDivider(card, key) {
    var label = card.getAttribute("data-term-label") || "No term set";
    var divider = document.createElement("div");
    divider.className =
      "week-divider" + (card.getAttribute("data-term-current") === "true" ? " is-current-week" : "");
    divider.setAttribute("role", "separator");
    divider.setAttribute("aria-label", label);
    divider.setAttribute("data-term-divider", key);

    var labelEl = document.createElement("span");
    labelEl.className = "week-divider-label";
    labelEl.textContent = label;
    divider.appendChild(labelEl);

    var range = card.getAttribute("data-term-range") || "";
    if (range) {
      var rangeEl = document.createElement("span");
      rangeEl.className = "week-divider-range";
      rangeEl.textContent = range;
      divider.appendChild(rangeEl);
    }
    return divider;
  }

  var ROUTINE_STATUS_KEYS = ["all", "pending", "synced", "skipped"];

  function syncRoutineCounts() {
    var list = document.querySelector("[data-routine-list]");
    if (!list) return;
    var cards = list.querySelectorAll("[data-routine-status]");
    var selectedYears = routineDefaultYears();
    var counts = {};
    ROUTINE_STATUS_KEYS.forEach(function (key) { counts[key] = 0; });
    counts.all = 0;
    for (var i = 0; i < cards.length; i += 1) {
      if (!routineCardMatchesYears(cards[i], selectedYears)) continue;
      counts.all += 1;
      var st = cards[i].getAttribute("data-routine-status");
      if (Object.prototype.hasOwnProperty.call(counts, st) && st !== "all") counts[st] += 1;
    }
    ROUTINE_STATUS_KEYS.forEach(function (key) {
      var el = document.querySelector('[data-routine-count="' + key + '"]');
      if (el) el.textContent = String(counts[key]);
    });
  }
})();
