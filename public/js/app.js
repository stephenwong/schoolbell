"use strict";

(function () {
  var search = window.SchoolBellSearch;
  var filters = window.SchoolBellFilters;
  var routines = window.SchoolBellRoutines;
  var bulk = window.SchoolBellBulkSelect;
  var queue = window.SchoolBellOneAtATime;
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

    // A slow form stays in view, because its button says that it is working.
    var actionItem = event.target.closest("[data-toolbar-action-item]:not([data-busy-form])");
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

    if (event.target.closest("[data-show-done]")) {
      filters.toggleShowDone();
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
      document.querySelectorAll("[data-session-done]").forEach(function (card) {
        card.removeAttribute("data-session-done");
      });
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
      var selecting = mergeToggle.getAttribute("aria-pressed") !== "true";
      bulk.setMode(selecting);
      // The menu closes around the button, which would lose the keyboard's place.
      if (selecting) document.querySelector("[data-merge-bar]").focus();
      else focusActions(event);
      return;
    }

    if (event.target.closest("[data-merge-cancel]")) {
      bulk.setMode(false);
      focusActions(event);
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

  // A tap leaves the page where it is (a key press has no detail).
  function focusActions(event) {
    document.querySelector("[data-toolbar-actions] > summary").focus({ preventScroll: event.detail > 0 });
  }

  // Add moves the focus to Stop, and Cancel moves it to Actions. A key held down
  // would go on repeating there.
  document.addEventListener("keydown", function (event) {
    if (event.repeat && event.target.closest("[data-bulk-stop], [data-toolbar-actions] > summary")) event.preventDefault();
  });

  document.addEventListener("change", function (event) {
    // An event can't start at 7 pm and last all day. Taking the time out again
    // puts back the tick that typing it removed.
    var startTime = event.target.closest("[data-edit-drawer] [name=start_time]");
    var allDay = startTime && startTime.form.elements.all_day;
    if (allDay && startTime.value && allDay.checked) {
      allDay.checked = false;
      allDay.setAttribute("data-unticked-by-time", "");
    } else if (allDay && !startTime.value && allDay.hasAttribute("data-unticked-by-time")) {
      allDay.checked = true;
      allDay.removeAttribute("data-unticked-by-time");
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
    bulk.keepMatching(search.matches);
  }

  document.addEventListener("DOMContentLoaded", function () {
    search.init(applySearch, bulk.forgetUnticked);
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

  // A card ticked for merging stays ticked when a saved edit replaces it.
  var tickedCard = null;
  // Likewise a card just ticked done, which stays on the To-do tab.
  var doneCard = null;
  // A card that isn't showing, as in most of a run, doesn't appear once it is skipped.
  var hiddenCard = null;

  document.addEventListener("htmx:beforeSwap", function (event) {
    var box = event.detail.target.querySelector(":scope.notice-card [data-merge-select]:checked");
    tickedCard = box && box.closest(".notice-card").id;
    hiddenCard = event.detail.target.hidden ? event.detail.target.id : null;
    doneCard = event.detail.target.hasAttribute("data-session-done") ? event.detail.target.id : null;
  });

  function keepTick(card) {
    var box = tickedCard && card && card.id === tickedCard && card.querySelector("[data-merge-select]");
    if (box) box.checked = true;
  }

  // htmx puts the server's classes on a new card only once the swap settles.
  document.addEventListener("htmx:afterSettle", function (event) {
    var box = event.detail.elt.querySelector(":scope.notice-card [data-merge-select]");
    if (box) box.closest(".notice-card").classList.toggle("is-merge-selected", box.checked);
  });

  // An event merged away while it was being added comes back as the one that was
  // kept, which can already have a card on the page.
  function dropOlderCopies(card) {
    if (!card || !card.id || !card.classList.contains("notice-card")) return;
    document.querySelectorAll('[id="' + card.id + '"]').forEach(function (copy) {
      if (copy !== card) copy.remove();
    });
  }

  function runPostSwapCleanup(event) {
    var target = event && event.detail && (event.detail.elt || event.target);
    keepTick(target);
    dropOlderCopies(target);
    // Only a card just skipped by its own button stays in place with Undo.
    if (target && target.classList && isSkippedCard(target) && target.id !== hiddenCard) {
      target.setAttribute("data-session-skipped", "true");
    }
    var path = event.detail.pathInfo && event.detail.pathInfo.requestPath;
    var justTicked = path && /\/to_do_done$/.test(path);
    if (target.id && (justTicked || target.id === doneCard) && target.getAttribute("data-todo-state") === "done") {
      target.setAttribute("data-session-done", "true");
    }
    applyPageFilters();
    var mergeToggle = document.querySelector("[data-merge-mode-toggle]");
    bulk.setMode(!!mergeToggle && mergeToggle.getAttribute("aria-pressed") === "true");
    if (target && target.id === "notice-list") {
      merge.closeDialog();
      bulk.setMode(false);
    }
  }

  // An error on a button that is no longer on the page never reaches the document.
  function passOnError(event) {
    if (event.target.isConnected) return;
    document.dispatchEvent(new CustomEvent(event.type, { detail: event.detail }));
  }

  // The merge dialog can replace the list while a card is still saving. That
  // card's reply then belongs to its new copy, or to the event it was merged into.
  // An open form is left alone, because the reply would replace what is typed there.
  document.addEventListener("htmx:beforeRequest", function (event) {
    var detail = event.detail;
    ["htmx:responseError", "htmx:sendError"].forEach(function (name) {
      detail.elt.addEventListener(name, passOnError);
    });
    detail.xhr.addEventListener("readystatechange", function () {
      if (detail.target.isConnected) return;
      var sent = /<article id="([^"]+)"/.exec(detail.xhr.responseText);
      var card = document.getElementById(detail.target.id) || (sent && document.getElementById(sent[1]));
      if (card && !card.querySelector("[data-edit-drawer]:not([hidden])")) detail.target = card;
    });
  });

  // A slower reply can carry an older copy of Getting started than the page has.
  document.addEventListener("htmx:oobBeforeSwap", function (event) {
    if (event.detail.target.querySelector(".guide-finish")) event.detail.shouldSwap = false;
  });

  // htmx switches a card's buttons and boxes off while it saves, which takes the
  // focus away. When the save is refused they are still there, so give it back.
  document.addEventListener("htmx:beforeRequest", function (event) {
    var focused = document.activeElement;
    event.detail.xhr.addEventListener("loadend", function () {
      if (document.activeElement === document.body) focused.focus({ preventScroll: true });
    });
  });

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
    // With the last card gone, the server has more to say than an empty list does.
    // Not while a new routine is being typed, because a reload would lose it.
    if (!document.querySelector(".notice-card, #add-routine-drawer:not([hidden])")) {
      window.location.reload();
      return;
    }
    clearHtmxErrors();
    applyPageFilters();
  });

  // On the card whose button was pressed, because the top of the page can be a
  // long way off the screen. Another tab or a search may have hidden that card
  // since, and then the top of the list is where the parent will see it.
  function showHtmxError(message, target, signedOut) {
    var banner = filters.createAlert(message, "data-htmx-error", "true");
    if (signedOut) banner.append(" ", signInLink());
    if (queue.holdError(banner, target)) return;
    clearHtmxErrors();
    var dialog = document.getElementById("merge-dialog");
    var dialogBody = dialog && dialog.open ? dialog.querySelector("[data-merge-dialog-body]") : null;
    var card = dialogBody ? null : target && target.isConnected && target.closest(".notice-card");
    if (card && !card.hidden) {
      var fromRun = card.querySelectorAll("[data-bulk-error]");
      if (fromRun.length > 0) {
        // Show why still leads here, so the new reason has to last as long.
        filters.removeElements(fromRun);
        banner.removeAttribute("data-htmx-error");
        banner.setAttribute("data-bulk-error", "");
      }
      banner.classList.add("notice-alert");
      card.appendChild(banner);
    } else {
      var container = dialogBody || document.getElementById("notice-list") || document.querySelector("main");
      container.insertBefore(banner, container.firstChild);
    }
    banner.scrollIntoView({ block: "nearest" });
  }

  function signInLink() {
    var link = document.createElement("a");
    link.className = "btn btn-secondary btn-sm";
    link.href = "/auth/login";
    link.textContent = "Sign in again";
    return link;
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
    showHtmxError(message, event.detail.target, status === 401);
  });

  document.addEventListener("htmx:sendError", function (event) {
    showHtmxError("Network error. Please check your connection and try again.", event.detail.target);
  });
})();
