(function () {
  "use strict";

  // Adds the chosen events to Google Calendar (BL-005), each through the Add
  // button on its own card. The one-at-a-time part is in one-at-a-time.js.

  var bulk = window.SchoolBellBulkSelect;
  var filters = window.SchoolBellFilters;
  var queue = window.SchoolBellOneAtATime;
  var search = window.SchoolBellSearch;

  function start(cards) {
    if (queue.isRunning() || window.SchoolBellOwnChanges.keepTyping(cards)) return;
    bulk.showNote("");
    queue.start({
      cards: cards,
      list: document.getElementById("notice-list"),
      buttonFor: function (card) { return card.querySelector('[hx-post$="/approve"]:not([disabled])'); },
      switchOff: "#notice-list, .toolbar, [data-bulk-controls]",
      doing: "Adding",
      unsure: "Something went wrong. Refresh the page to see if this event was added.",
      succeeded: wasAdded,
      hasProblem: function (card) { return card.getAttribute("data-status") === "pending" || wasDeleted(card); },
      resultText: resultText,
      ended: endSelecting,
      reveal: reveal
    });
  }

  // A 200 can also bring back an event that isn't in the calendar.
  function wasAdded(reply) {
    if (reply.getAttribute("data-status") !== "approved" || wasDeleted(reply)) return false;
    bulk.untick(reply.id);
    return true;
  }

  // The other parent added it, then deleted it in Google Calendar.
  function wasDeleted(card) {
    return card.querySelector('[hx-post$="/recreate"]') !== null;
  }

  function endSelecting() {
    if (bulk.tickedCards().length === 0) bulk.setMode(false);
    else bulk.refreshBar();
  }

  function resultText(run) {
    var text = run.done === 0 ? "No events were added." :
      "Added " + run.done + (run.done === 1 ? " event." : " events.");
    return run.failed.length > 0 ? text + " " + run.failed.length + " couldn't be added." : text;
  }

  // A search or another tab may have hidden the card since the run.
  function reveal(card) {
    if (!search.matches(card)) document.querySelector("[data-search-clear]").click();
    if (!card.hidden) return;
    var past = filters.isPastEvent(card.getAttribute("data-start-date"), card.getAttribute("data-end-date"));
    search.pillFor(past ? "past" : card.getAttribute("data-status")).click();
  }

  window.SchoolBellBulkAdd = { start: start };
})();
