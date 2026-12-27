(function () {
  "use strict";

  // Adds the chosen events to Google Calendar one at a time (BL-005). Each goes
  // through the Add button on its own card, so it is added, or refused, there.

  var bulk = window.SchoolBellBulkSelect;
  var filters = window.SchoolBellFilters;
  var search = window.SchoolBellSearch;
  // Lost connection, signed out, out-of-date page, too many at once: the next
  // event would only fail in the same way.
  var STOP_AFTER = [0, 401, 403, 429];
  var SWITCHED_OFF = "#notice-list, .toolbar, [data-bulk-controls]";
  var UNSURE = "Something went wrong. Refresh the page to see if this event was added.";
  var run = null;

  function isRunning() {
    return run !== null;
  }

  function start(cards) {
    if (run || window.SchoolBellOwnChanges.keepTyping(cards)) return;
    run = {
      waiting: cards.map(function (card) { return card.id; }),
      total: cards.length,
      added: 0,
      failed: [],
      errors: {},
      button: null,
      stopping: false
    };
    // Whatever goes wrong on the way, finish() gives the page back.
    Promise.resolve().then(begin).then(addNext).catch(function (error) { console.error(error); }).then(finish);
  }

  function begin() {
    filters.removeElements(document.querySelectorAll("[data-bulk-result], [data-htmx-error]"));
    bulk.showNote("");
    showProgress();
    document.querySelector("[data-bulk-run]").hidden = false;
    document.querySelector("[data-bulk-stop]").focus();
    switchOff(true);
    window.addEventListener("beforeunload", warn);
  }

  function addNext() {
    if (run.stopping || run.waiting.length === 0) return null;
    showProgress();
    return send(run.waiting[0]).then(function (xhr) {
      record(run.waiting[0], xhr);
      run.waiting.shift();
      return addNext();
    });
  }

  // Gives the reply, or null if there wasn't one, once htmx has finished with it.
  function send(id) {
    // Looked up now, because each reply replaces a card.
    var card = cardFor(id);
    var button = card && card.querySelector('[hx-post$="/approve"]:not([disabled])');
    if (!button) return Promise.resolve(null);
    run.button = button;

    return new Promise(function (resolve) {
      var xhr = null;
      function end() { resolve(xhr); }
      button.addEventListener("htmx:afterRequest", function (event) { xhr = event.detail.xhr; }, { once: true });
      // After an error of its own, htmx never settles its promise. By then the
      // button may be off the page, where the document wouldn't hear of it.
      button.addEventListener("htmx:onLoadError", end, { once: true });
      window.htmx.ajax("POST", button.getAttribute("hx-post"), { source: button }).then(end, end);
    });
  }

  function record(id, xhr) {
    var reply = xhr && cardIn(xhr.responseText);
    if (xhr && STOP_AFTER.indexOf(xhr.status) !== -1) run.stopping = true;
    // A 200 can also bring back an event that isn't in the calendar.
    if (reply && xhr.status === 200 && reply.getAttribute("data-status") === "approved" && !wasDeleted(reply)) {
      run.added += 1;
      bulk.untick(reply.id);
      return;
    }
    run.failed.push(id);
    // A card that comes back shows the reason itself.
    if (!reply && !run.errors[id]) run.errors[id] = filters.createAlert(UNSURE, "data-htmx-error", "true");
  }

  // The other parent added it, then deleted it in Google Calendar.
  function wasDeleted(card) {
    return card.querySelector('[hx-post$="/recreate"]') !== null;
  }

  function cardIn(html) {
    return new DOMParser().parseFromString(html, "text/html").querySelector(".notice-card");
  }

  // Each later reply would clear an error message, so a run keeps them until it ends.
  function holdError(banner, target) {
    var card = run && target && target.closest(".notice-card");
    if (!card) return false;
    run.errors[card.id] = banner;
    return true;
  }

  function finish() {
    var ended = run;
    run = null;
    window.removeEventListener("beforeunload", warn);
    switchOff(false);
    document.querySelector("[data-bulk-run]").hidden = true;

    Object.keys(ended.errors).forEach(function (id) { showError(id, ended.errors[id]); });
    if (bulk.tickedCards().length === 0) bulk.setMode(false);
    else bulk.refreshBar();
    showResult(ended);
  }

  function showError(id, banner) {
    var card = cardFor(id);
    if (!card) return;
    filters.removeElements(card.querySelectorAll("[data-bulk-error]"));
    // The next reply to any other button clears [data-htmx-error].
    banner.removeAttribute("data-htmx-error");
    banner.setAttribute("data-bulk-error", "");
    // Read out when the parent gets to it, not over the result of the whole run.
    banner.removeAttribute("role");
    banner.classList.add("notice-alert");
    card.appendChild(banner);
  }

  // Above the list, like the message after a skip, so it can be read whether or
  // not anything is still ticked.
  function showResult(ended) {
    var list = document.getElementById("notice-list");
    var message = document.createElement("div");
    message.className = "alert alert-info";
    message.setAttribute("role", "status");
    message.setAttribute("tabindex", "-1");
    message.setAttribute("data-bulk-result", "");
    message.textContent = resultText(ended);
    if (ended.failed.some(cardFor)) message.appendChild(buildReasonButton(ended.failed));
    list.insertBefore(message, list.firstChild);
    message.focus();
  }

  function resultText(ended) {
    var parts = [ended.added === 0 ? "No events were added." :
      "Added " + ended.added + (ended.added === 1 ? " event." : " events.")];
    if (ended.failed.length > 0) parts.push(ended.failed.length + " couldn't be added.");
    if (ended.waiting.length > 0) parts.push("Stopped with " + ended.waiting.length + " not tried yet.");
    return parts.join(" ");
  }

  function buildReasonButton(ids) {
    var button = document.createElement("button");
    button.type = "button";
    button.className = "btn btn-secondary btn-sm";
    button.textContent = "Show why";
    button.addEventListener("click", function () {
      var card = ids.map(cardFor).filter(hasProblem)[0];
      if (card) return showReason(card);
      button.closest("[data-bulk-result]").focus();
      button.remove();
    });
    return button;
  }

  // The parent may have dealt with this event since the run.
  function hasProblem(card) {
    return card && (card.getAttribute("data-status") === "pending" || card.querySelector(".alert-danger") ||
      wasDeleted(card));
  }

  function cardFor(id) {
    return document.getElementById(id);
  }

  // A search or another tab may have hidden the card since the run.
  function showReason(card) {
    if (!search.matches(card)) document.querySelector("[data-search-clear]").click();
    if (card.hidden) {
      var past = filters.isPastEvent(card.getAttribute("data-start-date"), card.getAttribute("data-end-date"));
      search.pillFor(past ? "past" : card.getAttribute("data-status")).click();
    }
    var reason = card.querySelector(".alert-danger") || card;
    reason.setAttribute("tabindex", "-1");
    reason.focus({ preventScroll: true });
    reason.scrollIntoView({ block: "center" });
  }

  function showProgress() {
    var progress = document.querySelector("[data-bulk-progress]");
    var text = "Adding " + (run.total - run.waiting.length + 1) + " of " + run.total +
      (run.stopping ? ", then stopping" : "");
    // Setting the same words again would make screen readers repeat them.
    if (progress.textContent !== text) progress.textContent = text;
  }

  // Everything but Stop and the progress beside it.
  function switchOff(off) {
    document.querySelectorAll(SWITCHED_OFF).forEach(function (element) { element.inert = off; });
  }

  function warn(event) {
    event.preventDefault();
    event.returnValue = true; // for browsers from before 2024
  }

  // Whether this button's request belongs to the run, which has already asked
  // about unsaved typing.
  function isSending(button) {
    return run !== null && run.button === button;
  }

  document.addEventListener("click", function (event) {
    if (!run || !event.target.closest("[data-bulk-stop]")) return;
    run.stopping = true;
    showProgress();
  });

  window.SchoolBellBulkAdd = {
    holdError: holdError,
    isRunning: isRunning,
    isSending: isSending,
    start: start
  };
})();
