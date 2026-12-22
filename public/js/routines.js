"use strict";

(function () {
  var filters = window.SchoolBellFilters;

  var ROUTINE_STATUS_KEYS = ["all", "pending", "synced", "skipped"];

  function applyRoutineStatusFilter(filter) {
    filters.syncPillGroup("[data-routine-status-filter]", "data-routine-status-filter", filter);
    var selectedYears = filters.serverSelectedYears(document.querySelector("[data-default-years]"));
    var cards = document.querySelectorAll("[data-routine-list] [data-routine-status]");
    for (var j = 0; j < cards.length; j += 1) {
      var status = cards[j].getAttribute("data-routine-status");
      var yearMismatch = !filters.cardMatchesYears(cards[j], selectedYears);
      cards[j].hidden = (filter !== "all" && status !== filter) || yearMismatch;
    }
    var list = document.querySelector("[data-routine-list]");
    if (list) syncRoutineList(list);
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
    counts.all = 0;
    for (var i = 0; i < cards.length; i += 1) {
      if (!filters.cardMatchesYears(cards[i], selectedYears)) continue;
      counts.all += 1;
      var st = cards[i].getAttribute("data-routine-status");
      if (Object.prototype.hasOwnProperty.call(counts, st) && st !== "all") counts[st] += 1;
    }
    ROUTINE_STATUS_KEYS.forEach(function (key) {
      var el = document.querySelector('[data-routine-count="' + key + '"]');
      if (el) el.textContent = String(counts[key]);
    });
  }

  window.SchoolBellRoutines = {
    applyRoutineStatusFilter: applyRoutineStatusFilter,
    syncRoutineCounts: syncRoutineCounts
  };
})();
