"use strict";

// Data-attr contract (frozen; server renderers own these keys/values and
// views/layout.erb owns script order — search.js, then filters.js):
// this file reads data-default-years, data-show-all-years, data-year-groups,
// data-status-filter, data-count, data-meta-review, data-show-done,
// data-todo-state, data-due-date, data-session-done, data-has-reminder,
// data-bulk-action, data-skip-remaining, data-clear-skipped, data-hide-past-skipped,
// data-status, data-session-skipped, data-end-date, data-start-date,
// data-start-time, data-needs-review,
// data-empty-filter, data-today-iso, data-week-key, data-week-label,
// data-week-range, and data-week-divider. Later-loaded scripts
// (bulk-select.js, routines.js, busy-forms.js, app.js) reuse the SchoolBellFilters exports
// below instead of re-reading that contract themselves.

(function (global) {
  var search = global.SchoolBellSearch;
  var statusFilter = "upcoming";
  var sortDir = "desc";
  var hidePastSkipped = false;
  var showDone = false;
  var selectedYears = [];
  var STATUS_FILTERS = ["upcoming", "todo", "pending", "approved", "skipped", "past"];
  // Together these three hold every event; To review and Added repeat Upcoming.
  var SEPARATE_TABS = ["upcoming", "skipped", "past"];
  var TAB_PHRASES = {
    upcoming: "upcoming events",
    todo: "to-dos",
    pending: "events to review",
    approved: "added events",
    skipped: "skipped events",
    past: "past events"
  };

  function readDefaultYears(row) {
    if (!row) return [];
    var raw = row.getAttribute("data-default-years") || "";
    if (!raw) return [];
    return raw.split("|").filter(function (v) { return v.length > 0; });
  }

  function cardTitle(card) {
    var el = card.querySelector(".notice-title") || card.querySelector(".skipped-title");
    return ((el || {}).textContent || "").trim().toLowerCase();
  }

  // Moving a card interrupts anyone typing in it and loses a keyboard user's
  // place. So nothing moves when the order is right already, and otherwise the
  // other cards move around the one in use.
  function placeInOrder(list, cards, compare, end) {
    var sorted = cards.slice().sort(compare);
    if (sorted.every(function (card, index) { return card === cards[index]; })) return sorted;
    var inUse = sorted.findIndex(function (card) { return card.contains(document.activeElement); });
    sorted.forEach(function (card, index) {
      if (index !== inUse) list.insertBefore(card, index < inUse ? sorted[inUse] : end);
    });
    return sorted;
  }

  // Soonest due first, which puts overdue ones at the top. Undated ones are last.
  function compareDue(a, b) {
    var da = a.getAttribute("data-due-date") || "9999";
    var db = b.getAttribute("data-due-date") || "9999";
    if (da !== db) return da < db ? -1 : 1;
    var titleA = cardTitle(a);
    var titleB = cardTitle(b);
    return titleA < titleB ? -1 : titleA > titleB ? 1 : 0;
  }

  function sortCards(list) {
    var cards = Array.prototype.slice.call(list.querySelectorAll(".notice-card"));
    placeInOrder(list, cards, statusFilter === "todo" ? compareDue : function (a, b) {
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
      var titleA = cardTitle(a);
      var titleB = cardTitle(b);
      return titleA < titleB ? -1 : titleA > titleB ? 1 : 0;
    }, list.querySelector("[data-empty-filter]"));
  }

  function serverSelectedYears(row) {
    if (!row || row.getAttribute("data-show-all-years") === "true") return [];
    return readDefaultYears(row);
  }

  function getSelectedYears() {
    return selectedYears.slice();
  }

  function cardMatchesYears(card, selectedYears) {
    if (!selectedYears || selectedYears.length === 0) return true;
    var attr = card.getAttribute("data-year-groups") || "all";
    if (attr === "all") return true;
    var cardYears = attr.split("|");
    for (var i = 0; i < selectedYears.length; i += 1) {
      if (cardYears.indexOf(selectedYears[i]) !== -1) return true;
    }
    return false;
  }

  function syncPillGroup(selector, attr, value) {
    var btns = document.querySelectorAll(selector);
    for (var i = 0; i < btns.length; i += 1) {
      btns[i].setAttribute(
        "aria-pressed",
        btns[i].getAttribute(attr) === value ? "true" : "false"
      );
    }
  }

  function setStatusFilter(nextStatus) {
    statusFilter = nextStatus || "upcoming";
    syncPillGroup("[data-status-filter]", "data-status-filter", statusFilter);
  }

  function toggleSortDir() {
    sortDir = sortDir === "asc" ? "desc" : "asc";
    return sortDir;
  }

  function toggleHidePastSkipped() {
    hidePastSkipped = !hidePastSkipped;
    return hidePastSkipped;
  }

  function toggleShowDone() {
    showDone = !showDone;
    return showDone;
  }

  function showPastSkipped() {
    hidePastSkipped = false;
  }

  // The events that Skip remaining ("pending") and Clear skipped ("skipped") are
  // about. The server keeps a skipped event that is still in Google Calendar, so
  // its card has no Delete button.
  function bulkCards(status) {
    var cards = document.querySelectorAll('#notice-list .notice-card[data-status="' + status + '"]');
    return Array.prototype.filter.call(cards, function (card) {
      if (status === "skipped" && !card.querySelector('[hx-post$="/delete"]')) return false;
      if (status === "pending" && card.getAttribute("data-has-reminder") === "true") return false;
      return cardMatchesYears(card, selectedYears) &&
        !isPastEvent(card.getAttribute("data-start-date"), card.getAttribute("data-end-date"));
    });
  }

  function updateToolbarSummary(summary) {
    var countKeys = STATUS_FILTERS;
    for (var i = 0; i < countKeys.length; i += 1) {
      var key = countKeys[i];
      var el = document.querySelector('[data-count="' + key + '"]');
      if (el) el.textContent = String(summary[key + "Count"]);
    }

    var reviewEl = document.querySelector("[data-meta-review]");
    if (reviewEl) {
      reviewEl.textContent = summary.reviewCount + " to double-check";
      reviewEl.hidden = summary.reviewCount === 0;
    }

    // Bulk actions reach every event in the year groups, not just the matches,
    // so they are out of reach during a search.
    var searching = search.isActive();
    var bulkActions = document.querySelectorAll("[data-bulk-action]");
    for (var b = 0; b < bulkActions.length; b += 1) bulkActions[b].hidden = searching;

    var skipRemainingBtn = document.querySelector("[data-skip-remaining]");
    if (skipRemainingBtn) skipRemainingBtn.hidden = searching || bulkCards("pending").length === 0;

    var clearSkippedBtn = document.querySelector("[data-clear-skipped]");
    if (clearSkippedBtn) {
      var clearable = bulkCards("skipped").length;
      clearSkippedBtn.hidden = searching || clearable === 0;
      clearSkippedBtn.setAttribute(
        "hx-confirm",
        "Permanently delete all " + clearable + " skipped " + (clearable === 1 ? "event" : "events") + "?"
      );
    }

    var actionsMenu = document.querySelector("[data-toolbar-actions]");
    if (actionsMenu) {
      var items = actionsMenu.querySelectorAll("[data-toolbar-action-item]");
      var anyVisible = false;
      for (var j = 0; j < items.length; j += 1) {
        if (!items[j].hidden) {
          anyVisible = true;
          break;
        }
      }
      actionsMenu.hidden = !anyVisible;
      if (!anyVisible) actionsMenu.removeAttribute("open");
    }

    var showDoneBtn = document.querySelector("[data-show-done]");
    if (showDoneBtn) {
      showDoneBtn.hidden = statusFilter !== "todo" || summary.doneCount === 0;
      showDoneBtn.textContent = showDone ? "Hide done" : "Show done";
      showDoneBtn.setAttribute("aria-pressed", showDone ? "true" : "false");
    }

    // The To-do tab has one order.
    var sortBtn = document.querySelector("[data-sort-toggle]");
    if (sortBtn) sortBtn.hidden = statusFilter === "todo";

    var hidePastSkippedBtn = document.querySelector("[data-hide-past-skipped]");
    if (hidePastSkippedBtn) {
      hidePastSkippedBtn.hidden = statusFilter !== "past";
      hidePastSkippedBtn.textContent = hidePastSkipped ? "Show skipped" : "Hide skipped";
    }
  }

  function isOpenToDo(state) {
    return state === "open" || state === "overdue";
  }

  // A card just ticked or skipped here stays, with its way back.
  function matchesToDo(card) {
    var state = card.getAttribute("data-todo-state");
    return isOpenToDo(state) || (state === "done" && (showDone || card.hasAttribute("data-session-done"))) ||
      card.getAttribute("data-session-skipped") === "true";
  }

  function matchesStatusFilter(status, sessionSkipped, isPast, filter, hidePastSkipped) {
    if (filter === "upcoming") return !isPast && (status !== "skipped" || sessionSkipped);
    if (filter === "pending") return !isPast && (status === "pending" || sessionSkipped);
    if (filter === "approved") return !isPast && status === "approved";
    if (filter === "skipped") return !isPast && status === "skipped";
    if (filter === "past") return isPast && (!hidePastSkipped || status !== "skipped");
    return false;
  }

  function tabCounts() {
    return { upcoming: 0, todo: 0, pending: 0, approved: 0, skipped: 0, past: 0 };
  }

  function tallyTabs(counts, status, isPast) {
    if (isPast) {
      counts.past += 1;
      return;
    }
    if (status !== "skipped") counts.upcoming += 1;
    if (status === "pending" || status === "approved" || status === "skipped") counts[status] += 1;
  }

  // The link reloads the page, so it opens this tab if it has a match there,
  // or else the first that does.
  function otherYearsOffer(counts) {
    var total = SEPARATE_TABS.reduce(function (sum, tab) { return sum + counts[tab]; }, 0);
    if (total === 0) return null;
    var tab = [statusFilter].concat(SEPARATE_TABS).filter(function (name) { return counts[name] > 0; })[0];
    return { label: "Show " + total + " in other year groups", tab: tab };
  }

  function refreshSearch(list, emptyState, visibleCount, counts, otherYearCounts) {
    search.refresh({
      list: list,
      emptyState: emptyState,
      visibleCount: visibleCount,
      tab: statusFilter,
      tabPhrase: TAB_PHRASES[statusFilter],
      noun: "events",
      offers: SEPARATE_TABS.filter(function (tab) {
        return counts[tab] > 0 && (tab !== statusFilter || (tab === "past" && hidePastSkipped));
      }).map(function (tab) { return { tab: tab, count: counts[tab] }; }),
      yearsFiltered: selectedYears.length > 0,
      otherYears: otherYearsOffer(otherYearCounts)
    });
  }

  function applyFilters() {
    var list = document.getElementById("notice-list");
    if (!list) return;

    sortCards(list);
    var cards = list.querySelectorAll(".notice-card");
    var years = getSelectedYears();
    var today = formatTodayInfo();
    var visibleCount = 0;
    var counts = tabCounts();
    var otherYearCounts = tabCounts();
    var reviewCount = 0;
    var doneCount = 0;

    for (var i = 0; i < cards.length; i += 1) {
      var card = cards[i];
      var status = card.getAttribute("data-status") || "pending";
      var sessionSkipped = card.getAttribute("data-session-skipped") === "true";
      var isPast = isPastEvent(card.getAttribute("data-start-date"), card.getAttribute("data-end-date"));

      var matchesYear = cardMatchesYears(card, years);
      var matchesSearch = search.matches(card);

      var state = card.getAttribute("data-todo-state");
      if (matchesSearch) tallyTabs(matchesYear ? counts : otherYearCounts, status, isPast);
      if (matchesSearch && matchesYear && isOpenToDo(state)) counts.todo += 1;
      if (matchesSearch && matchesYear && state === "done") doneCount += 1;
      if (matchesSearch && matchesYear && !isPast && status !== "skipped") {
        if (card.getAttribute("data-needs-review") === "true") reviewCount += 1;
      }

      var matchesStatus = statusFilter === "todo"
        ? matchesToDo(card)
        : matchesStatusFilter(status, sessionSkipped, isPast, statusFilter, hidePastSkipped);

      var visible = matchesStatus && matchesYear && matchesSearch;
      card.hidden = !visible;
      if (visible) visibleCount += 1;
    }

    updateToolbarSummary({
      upcomingCount: counts.upcoming,
      todoCount: counts.todo,
      pendingCount: counts.pending,
      approvedCount: counts.approved,
      skippedCount: counts.skipped,
      pastCount: counts.past,
      reviewCount: reviewCount,
      doneCount: doneCount,
    });

    var emptyState = list.querySelector("[data-empty-filter]");
    if (emptyState) {
      emptyState.hidden = visibleCount > 0 || (cards.length === 0 && !search.isActive());
      // Pressing it here would change nothing.
      emptyState.querySelector("[data-clear-all-filters]").hidden = statusFilter === "upcoming" && years.length === 0;
    }
    // Weeks follow the event's date, so the To-do tab has no dividers.
    if (statusFilter === "todo") {
      removeElements(list.querySelectorAll(".week-divider, .today-marker"));
    } else {
      syncWeekDividers(list);
      syncTodayMarker(list, today);
    }
    global.SchoolBellBulkSelect.refreshBar();
    refreshSearch(list, emptyState, visibleCount, counts, otherYearCounts);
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

  function removeElements(elements) {
    for (var i = 0; i < elements.length; i += 1) {
      if (elements[i].parentNode) elements[i].parentNode.removeChild(elements[i]);
    }
  }

  function createAlert(message, attrName, attrValue) {
    var banner = document.createElement("div");
    banner.className = "alert alert-danger";
    banner.setAttribute("role", "alert");
    if (attrName) banner.setAttribute(attrName, attrValue);
    banner.textContent = message;
    return banner;
  }

  function buildDivider(options) {
    var divider = document.createElement("div");
    divider.className = "week-divider" + (options.current ? " is-current-week" : "");
    divider.setAttribute(options.attr, options.value);

    var labelEl = document.createElement("span");
    labelEl.className = "week-divider-label";
    // Not on the whole heading: screen readers can pass over a button inside a separator.
    labelEl.setAttribute("role", "separator");
    labelEl.setAttribute("aria-label", options.label);
    labelEl.textContent = options.label;
    divider.appendChild(labelEl);

    if (options.range) {
      var rangeEl = document.createElement("span");
      rangeEl.className = "week-divider-range";
      rangeEl.textContent = options.range;
      divider.appendChild(rangeEl);
    }
    return divider;
  }

  function isPastEvent(startDate, endDate) {
    var lastDay = endDate || startDate || "";
    return lastDay !== "" && lastDay < formatTodayInfo().iso;
  }

  function syncTodayMarker(list, today) {
    removeElements(list.querySelectorAll(".today-marker"));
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

    // BL-028: no visible card crosses today — suppress the marker rather than
    // leaving it dangling at the end of the list.
    if (!insertBeforeEl) return;

    if (insertBeforeEl.previousElementSibling) {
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

    list.insertBefore(marker, insertBeforeEl);
  }

  // The dates too, because several weeks in a row can be School Holidays.
  function buildWeekButton(weekKey, label, range) {
    var button = document.createElement("button");
    button.type = "button";
    button.className = "btn btn-ghost btn-sm week-divider-select";
    button.setAttribute("data-select-week", weekKey);
    button.setAttribute("aria-label", "Select week, " + label + (range && ", " + range));
    button.textContent = "Select week";
    return button;
  }

  function syncWeekDividers(list) {
    // Only the signed-in Events page has the bar that acts on ticked events.
    var selectable = document.querySelector("[data-merge-bar]") !== null;
    var focusedWeek = document.activeElement.getAttribute("data-select-week");
    removeElements(list.querySelectorAll(".week-divider"));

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

      var divider = buildDivider({
        label: label,
        range: range,
        attr: "data-week-divider",
        value: weekKey,
        current: false
      });
      var button = selectable && buildWeekButton(weekKey, label, range);
      if (button) divider.appendChild(button);

      list.insertBefore(divider, card);
      if (button && weekKey === focusedWeek) button.focus({ preventScroll: true });
    }
  }

  // BL-027: read (and validate) the ?tab= deep-link parameter so a link
  // from the newsletters dropdown lands on the tab holding the card.
  function readTabParam(allowed) {
    if (typeof URLSearchParams === "undefined") return null;
    var val = new URLSearchParams(window.location.search).get("tab");
    return val && allowed.indexOf(val) !== -1 ? val : null;
  }

  function scrollAndHighlight(el) {
    if (!el || !el.scrollIntoView) return;
    var reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    el.scrollIntoView({ behavior: reduced ? "auto" : "smooth", block: "center" });
    el.classList.add("is-target-highlight");
    window.setTimeout(function () {
      el.classList.remove("is-target-highlight");
    }, 2400);
  }

  // Reload showing every year group (preserving tab + hash) when the
  // deep-linked card belongs to another year group. One-shot:
  // after the reload all=1 is present, so this cannot loop.
  function reloadShowingAllYears() {
    if (typeof URLSearchParams === "undefined") return;
    var params = new URLSearchParams(window.location.search);
    if (params.get("all") === "1") return;
    params.set("all", "1");
    window.location.href = window.location.pathname + "?" + params.toString() + window.location.hash;
  }

  // BL-027 hash-reveal safety net: switch to whichever tab actually holds
  // the #notice-* target (status may have drifted since the link was
  // rendered); if it is still hidden, the year gate is the cause, so reload
  // with every year group. Clearing the filter here instead would leave the
  // server's year label and delete count wrong.
  function revealHashTarget() {
    if (window.location.hash.indexOf("#notice-") !== 0) return;
    var target = document.getElementById(window.location.hash.slice(1));
    if (!target) return;
    if (target.hidden) {
      var status = target.getAttribute("data-status") || "pending";
      if (isPastEvent(target.getAttribute("data-start-date"), target.getAttribute("data-end-date"))) {
        setStatusFilter("past");
      } else if (STATUS_FILTERS.indexOf(status) !== -1) {
        setStatusFilter(status);
      }
      applyFilters();
      if (target.hidden) {
        reloadShowingAllYears();
        return;
      }
    }
    if (!target.hidden) scrollAndHighlight(target);
  }

  // For a card that a search or another tab has hidden.
  function showCard(card) {
    if (!search.matches(card)) document.querySelector("[data-search-clear]").click();
    if (!card.hidden) return;
    var past = isPastEvent(card.getAttribute("data-start-date"), card.getAttribute("data-end-date"));
    search.pillFor(past ? "past" : card.getAttribute("data-status")).click();
  }

  function initFilters() {
    selectedYears = serverSelectedYears(document.querySelector("[data-default-years]"));
    var initialStatus = readTabParam(STATUS_FILTERS);
    if (initialStatus) setStatusFilter(initialStatus);
    applyFilters();
    revealHashTarget();
  }

  global.SchoolBellFilters = {
    applyFilters: applyFilters,
    buildDivider: buildDivider,
    bulkCards: bulkCards,
    cardMatchesYears: cardMatchesYears,
    cardTitle: cardTitle,
    createAlert: createAlert,
    getSelectedYears: getSelectedYears,
    initFilters: initFilters,
    isPastEvent: isPastEvent,
    placeInOrder: placeInOrder,
    readTabParam: readTabParam,
    reloadShowingAllYears: reloadShowingAllYears,
    removeElements: removeElements,
    scrollAndHighlight: scrollAndHighlight,
    serverSelectedYears: serverSelectedYears,
    setStatusFilter: setStatusFilter,
    showCard: showCard,
    showPastSkipped: showPastSkipped,
    syncPillGroup: syncPillGroup,
    toggleHidePastSkipped: toggleHidePastSkipped,
    toggleShowDone: toggleShowDone,
    toggleSortDir: toggleSortDir,
  };
})(window);
