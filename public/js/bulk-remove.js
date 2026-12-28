(function () {
  "use strict";

  // Takes the events that the bar's Skip has just skipped out of Google Calendar
  // (BL-044), each through the button on its own card. The parent was asked before
  // the skip. The one-at-a-time part is in one-at-a-time.js.

  var bulk = window.SchoolBellBulkSelect;
  var filters = window.SchoolBellFilters;
  var queue = window.SchoolBellOneAtATime;

  // The list comes from the request that was just answered, so an older one can't
  // start this later. The event also comes once for each other part of the reply.
  document.addEventListener("htmx:afterSettle", function (event) {
    var detail = event.detail;
    if (detail.elt.id !== "notice-list" || !/\/skip_selected$/.test(detail.pathInfo.requestPath)) return;
    var asked = detail.requestConfig.parameters;
    var entries = (asked.removing_entries || "").split(",");
    var cards = (asked.removing || "").split(",").filter(function (id) {
      var card = document.getElementById("notice-" + id);
      // The other parent can add an entry and skip the event too. If the question
      // counted only its reminder, it stays.
      return card && isLeft(card) && buttonFor(card) && (!bulk.hasEntry(card) || entries.indexOf(id) !== -1);
    }).map(function (id) { return document.getElementById("notice-" + id); });
    if (cards.length > 0 && !queue.isRunning()) start(cards);
  });

  function start(cards) {
    // Stop and the progress are in the bar, which the new list has closed.
    bulk.setMode(true);
    queue.start({
      cards: cards,
      list: document.getElementById("notice-list"),
      buttonFor: buttonFor,
      // Only Remove reminder reads this. The other button checks for itself.
      values: { skipped_only: "1" },
      switchOff: "#notice-list, .toolbar, [data-bulk-controls]",
      doing: "Removing",
      unsure: "Something went wrong. Refresh the page to see if this event was removed from Google Calendar.",
      succeeded: function (reply) { return isSkipped(reply) && !bulk.isInCalendar(reply); },
      hasProblem: isLeft,
      resultText: resultText,
      countsWaiting: true,
      ended: function () { bulk.setMode(false); },
      reveal: filters.showCard
    });
  }

  // Remove from Calendar takes the reminder out too.
  function buttonFor(card) {
    return card.querySelector('[hx-post$="/calendar_remove"]:not([disabled])') ||
      card.querySelector('[hx-post$="/reminder_remove"]:not([disabled])');
  }

  function isSkipped(card) {
    return card.getAttribute("data-status") === "skipped";
  }

  function isLeft(card) {
    return isSkipped(card) && bulk.isInCalendar(card);
  }

  function resultText(run) {
    var notRemoved = run.failed.concat(run.waiting);
    // The other parent can bring one back before the run gets to it.
    var broughtBack = notRemoved.filter(function (id) {
      var card = document.getElementById(id);
      return card && !isSkipped(card);
    }).length;
    var unsure = run.unsure.length;
    var left = notRemoved.length - broughtBack - unsure;
    var text = run.done > 0 ? "Removed " + run.done + (run.done === 1 ? " event" : " events") + " from Google Calendar." :
      unsure === 0 ? "No events were removed from Google Calendar." : "";
    // Google may have removed these before the reply was lost.
    if (unsure > 0) {
      text += " " + unsure + (unsure === 1 ? " event" : " events") +
        " may still be in Google Calendar. Refresh the page to check.";
    }
    if (left > 0) {
      text += left === 1 ? " 1 is still in it. Look for it in the Skipped tab." :
        " " + left + " are still in it. Look for them in the Skipped tab.";
    }
    if (broughtBack > 0) text += " " + broughtBack + (broughtBack === 1 ? " was" : " were") + " brought back meanwhile.";
    return text.trim();
  }
})();
