(function () {
  "use strict";

  // Update all, on the page of routines that are out of date in Google Calendar
  // (BL-037). Each goes through the button on its own row.

  var queue = window.SchoolBellOneAtATime;
  var LIST = "[data-out-of-date-list]";
  var pressed = null;

  function rowsLeft() {
    return Array.prototype.filter.call(document.querySelectorAll(LIST + " .out-of-date-row"), buttonFor);
  }

  function buttonFor(row) {
    return row.querySelector(".out-of-date-form button");
  }

  function wasUpdated(row) {
    return row.getAttribute("data-updated") === "true";
  }

  function resultText(run) {
    var text = run.done === 0 ? "No routines were updated." :
      "Updated " + run.done + (run.done === 1 ? " routine." : " routines.");
    var left = run.failed.length;
    return left > 0 ? text + " " + left + (left === 1 ? " wasn't" : " weren't") + " updated." : text;
  }

  function refreshButton() {
    var button = document.querySelector("[data-update-all]");
    if (!button) return;
    var left = rowsLeft().length;
    button.textContent = "Update all " + left;
    button.hidden = left === 0;
  }

  document.addEventListener("click", function (event) {
    if (!event.target.closest("[data-update-all]")) return;
    // A row that is still saving is already being updated.
    var cards = rowsLeft().filter(function (row) { return !buttonFor(row).disabled; });
    if (cards.length === 0) return;
    queue.start({
      cards: cards,
      list: document.querySelector(LIST),
      buttonFor: buttonFor,
      switchOff: LIST + ", [data-bulk-controls]",
      doing: "Updating",
      unsure: "Something went wrong. Refresh the page to see if this routine was updated.",
      succeeded: wasUpdated,
      hasProblem: function (row) { return !wasUpdated(row); },
      resultText: resultText
    });
  });

  // A row pressed by the parent, not by Update all. The last reply of a run settles
  // after the run has ended, so isRunning() would be too late to tell them apart.
  document.addEventListener("htmx:beforeRequest", function (event) {
    var row = event.detail.elt.closest(".out-of-date-row");
    if (row) pressed = queue.isRunning() ? null : row.id;
  });

  // The button just pressed is gone, so go on from what the row says now.
  document.addEventListener("htmx:afterSettle", function (event) {
    var row = event.detail.elt.closest(".out-of-date-row");
    if (!row) return;
    refreshButton();
    var message = row.querySelector(".alert-danger, .out-of-date-message");
    if (row.id !== pressed || !message) return;
    pressed = null;
    message.setAttribute("tabindex", "-1");
    message.focus();
  });
})();
