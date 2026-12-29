"use strict";

(function () {
  var filters = window.SchoolBellFilters;
  var search = window.SchoolBellSearch;

  var ROUTINE_STATUS_KEYS = ["active", "pending", "synced", "skipped"];
  var TAB_PHRASES = {
    active: "active routines",
    pending: "routines to review",
    synced: "added routines",
    skipped: "skipped routines"
  };

  function matchesRoutineStatus(status, sessionSkipped, filter) {
    if (filter === "active") return status !== "skipped" || sessionSkipped;
    if (filter === "pending") return status === "pending" || sessionSkipped;
    return status === filter;
  }

  function applyRoutineStatusFilter(filter) {
    var activeFilter = filter || "active";
    filters.syncPillGroup("[data-routine-status-filter]", "data-routine-status-filter", activeFilter);
    var selectedYears = filters.serverSelectedYears(document.querySelector("[data-default-years]"));
    var cards = document.querySelectorAll("[data-routine-list] [data-routine-status]");
    var visibleCount = 0;
    var matchCounts = { active: 0, skipped: 0 };
    for (var j = 0; j < cards.length; j += 1) {
      var status = cards[j].getAttribute("data-routine-status") || "pending";
      var sessionSkipped = cards[j].getAttribute("data-session-skipped") === "true";
      var yearMismatch = !filters.cardMatchesYears(cards[j], selectedYears);
      var inScope = !yearMismatch && search.matches(cards[j]);
      if (inScope) matchCounts[status === "skipped" ? "skipped" : "active"] += 1;
      var visible = matchesRoutineStatus(status, sessionSkipped, activeFilter) && inScope;
      cards[j].hidden = !visible;
      if (visible) visibleCount += 1;
    }
    var list = document.querySelector("[data-routine-list]");
    if (list) {
      var emptyState = list.querySelector("[data-routine-empty-filter]");
      if (emptyState) {
        emptyState.hidden = visibleCount > 0 || (cards.length === 0 && !search.isActive());
        // Pressing it here would change nothing.
        emptyState.querySelector("[data-routine-clear-filters]").hidden =
          activeFilter === "active" && selectedYears.length === 0;
      }
      syncRoutineList(list);
      search.refresh({
        list: list,
        emptyState: emptyState,
        visibleCount: visibleCount,
        tab: activeFilter,
        tabPhrase: TAB_PHRASES[activeFilter],
        noun: "routines",
        offers: ["active", "skipped"].filter(function (tab) {
          return tab !== activeFilter && matchCounts[tab] > 0;
        }).map(function (tab) { return { tab: tab, count: matchCounts[tab] }; }),
        yearsFiltered: selectedYears.length > 0,
        // Other years' routines aren't sent to the page, so there is no count.
        otherYears: selectedYears.length > 0 ? { label: "Search all year groups", tab: activeFilter } : null
      });
    }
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
    var ta = filters.cardTitle(a);
    var tb = filters.cardTitle(b);
    return ta < tb ? -1 : ta > tb ? 1 : 0;
  }

  function syncRoutineList(list) {
    filters.removeElements(list.querySelectorAll("[data-term-divider]"));

    var shown = Array.prototype.slice.call(list.querySelectorAll("[data-routine-status]"));
    var cards = filters.placeInOrder(list, shown, compareTermSortKeys, null);

    var lastKey = null;
    for (var j = 0; j < cards.length; j += 1) {
      var card = cards[j];
      if (card.hidden) continue;
      var key = card.getAttribute("data-term-key") || "no-term";
      if (key === lastKey) continue;
      lastKey = key;
      list.insertBefore(filters.buildDivider({
        label: card.getAttribute("data-term-label") || "No term set",
        range: card.getAttribute("data-term-range") || "",
        attr: "data-term-divider",
        value: key,
        current: card.getAttribute("data-term-current") === "true"
      }), card);
    }
  }

  function syncRoutineCounts() {
    var list = document.querySelector("[data-routine-list]");
    if (!list) return;
    var cards = list.querySelectorAll("[data-routine-status]");
    var selectedYears = filters.serverSelectedYears(document.querySelector("[data-default-years]"));
    var counts = {};
    ROUTINE_STATUS_KEYS.forEach(function (key) { counts[key] = 0; });
    for (var i = 0; i < cards.length; i += 1) {
      if (!filters.cardMatchesYears(cards[i], selectedYears) || !search.matches(cards[i])) continue;
      var st = cards[i].getAttribute("data-routine-status") || "pending";
      if (st !== "skipped") counts.active += 1;
      if (Object.prototype.hasOwnProperty.call(counts, st) && st !== "active") counts[st] += 1;
    }
    ROUTINE_STATUS_KEYS.forEach(function (key) {
      var el = document.querySelector('[data-routine-count="' + key + '"]');
      if (el) el.textContent = String(counts[key]);
    });
  }

  // BL-027 hash-reveal safety net: switch to the tab holding the
  // #routine-* target; a missing target means an other-year routine was
  // filtered out server-side, so reload with ?all=1.
  function revealRoutineHashTarget() {
    if (window.location.hash.indexOf("#routine-") !== 0) return;
    var target = document.getElementById(window.location.hash.slice(1));
    if (target && target.hidden) {
      applyRoutineStatusFilter(target.getAttribute("data-routine-status") || "pending");
    }
    if (!target || target.hidden) {
      filters.reloadShowingAllYears();
      return;
    }
    if (filters.scrollAndHighlight) filters.scrollAndHighlight(target);
  }

  // BL-028: reset to the default tab; if year filtering still hides every
  // routine, reload showing all year groups (dropping tab, keeping hash).
  function clearRoutineFilters() {
    applyRoutineStatusFilter("active");
    var visibleCards = document.querySelectorAll("[data-routine-list] [data-routine-status]:not([hidden])");
    if (visibleCards.length > 0 || typeof URLSearchParams === "undefined") return;
    var selectedYears = filters.serverSelectedYears(document.querySelector("[data-default-years]"));
    if (selectedYears.length === 0) return;
    var params = new URLSearchParams(window.location.search);
    params.delete("tab");
    params.set("all", "1");
    window.location.href = window.location.pathname + "?" + params.toString() + window.location.hash;
  }

  function initRoutines() {
    if (!document.querySelector("[data-routine-list]")) return;
    var clearBtn = document.querySelector("[data-routine-clear-filters]");
    if (clearBtn) clearBtn.addEventListener("click", clearRoutineFilters);
    syncRoutineCounts();
    var initialTab = filters.readTabParam(ROUTINE_STATUS_KEYS) || "active";
    applyRoutineStatusFilter(initialTab);
    revealRoutineHashTarget();
  }

  // A blank time with the box unticked would mean the usual time, so show it. Typing
  // a time unticks the box, which would otherwise win over it (BL-008).
  document.addEventListener("input", function (event) {
    var form = event.target.form;
    var time = form && form.elements.evening_time;
    if (!time) return;
    var none = form.elements.no_evening_reminder;
    if (event.target === time && time.value) none.checked = false;
    if (event.target !== none) return;
    if (none.checked) time.beforeTick = time.value;
    time.value = none.checked ? "" : time.beforeTick || time.defaultValue || time.getAttribute("data-usual-time");
  });

  // The week button just pressed is replaced along with its card, so go on from what
  // the new card says about its week (BL-008).
  var weekPressed = null;

  document.addEventListener("htmx:beforeRequest", function (event) {
    weekPressed = event.detail.elt.matches(".routine-week button") ? event.detail.target.id : null;
  });

  document.addEventListener("htmx:afterSettle", function (event) {
    if (!weekPressed || event.detail.elt.id !== weekPressed) return;
    weekPressed = null;
    var words = event.detail.elt.querySelector(".routine-week p, .routine-week span");
    if (!words) return;
    words.setAttribute("tabindex", "-1");
    words.focus();
  });

  window.SchoolBellRoutines = {
    applyRoutineStatusFilter: applyRoutineStatusFilter,
    initRoutines: initRoutines,
    syncRoutineCounts: syncRoutineCounts
  };
})();
