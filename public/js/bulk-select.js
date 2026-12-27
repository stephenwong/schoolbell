(function () {
  "use strict";

  // Choosing several events, and the bar that acts on them (BL-005). The bar's
  // numbers cover only events that are showing and still to review, because a
  // tick stays on when the tab changes.

  var MAX_ADD = 25;
  var filters = window.SchoolBellFilters;
  var unticked = [];

  function each(selector, action) {
    Array.prototype.forEach.call(document.querySelectorAll(selector), action);
  }

  function setText(selector, text) {
    var element = document.querySelector(selector);
    // Setting the same words again would make screen readers repeat them.
    if (element && element.textContent !== text) element.textContent = text;
  }

  function setMode(active) {
    each("[data-merge-mode-toggle]", function (toggle) {
      toggle.setAttribute("aria-pressed", active ? "true" : "false");
    });
    each("[data-merge-bar]", function (bar) { bar.hidden = !active; });
    document.body.classList.toggle("is-merge-mode", active);
    each(".merge-select-control", function (control) { control.hidden = !active; });

    if (!active) {
      forgetUnticked();
      showNote("");
      allCards().forEach(function (card) { setTick(card, false); });
    }
    refreshBar();
  }

  function allCards() {
    return Array.prototype.filter.call(document.querySelectorAll("#notice-list .notice-card"), boxOf);
  }

  function boxOf(card) {
    return card.querySelector("[data-merge-select]");
  }

  function setTick(card, on) {
    boxOf(card).checked = on;
    card.classList.toggle("is-merge-selected", on);
  }

  // A merged event comes back as the one that was kept, so the ID may be new.
  function untick(id) {
    var card = document.getElementById(id);
    if (card) setTick(card, false);
    refreshBar();
  }

  function tickedCards() {
    return allCards().filter(function (card) { return boxOf(card).checked; });
  }

  function isPast(card) {
    return filters.isPastEvent(card.getAttribute("data-start-date"), card.getAttribute("data-end-date"));
  }

  function isToReview(card) {
    return !card.hidden && card.getAttribute("data-status") === "pending";
  }

  // The server can't add an event with no date. One that is already being saved
  // has its buttons switched off.
  function addableCards() {
    return tickedCards().filter(function (card) {
      return isToReview(card) && card.getAttribute("data-start-date") !== "" &&
        card.querySelector('[hx-post$="/approve"]:not([disabled])');
    });
  }

  function cardsToSkip() {
    return tickedCards().filter(function (card) { return isToReview(card) && !isPast(card); });
  }

  function hasReminder(card) {
    return card.getAttribute("data-has-reminder") === "true";
  }

  // The server keeps the ones with a reminder.
  function skippableCards() {
    return cardsToSkip().filter(function (card) { return !hasReminder(card); });
  }

  function isDoubtful(card) {
    return card.getAttribute("data-needs-review") === "true" ||
      card.getAttribute("data-possible-duplicate") === "true";
  }

  function tickShown(inReach) {
    var chosen = document.querySelector("[data-bulk-year]").value;
    var cards = allCards().filter(function (card) {
      return inReach(card) && isToReview(card) && !isPast(card) &&
        filters.cardMatchesYears(card, chosen ? [chosen] : []);
    });
    var leftOut = cards.filter(function (card) { return isDoubtful(card) && !boxOf(card).checked; }).length;
    cards.forEach(function (card) { if (!isDoubtful(card)) setTick(card, true); });

    if (cards.length === 0) showNote("Nothing here to select.");
    else if (leftOut === 0) showNote("");
    else showNote(leftOut + " left out because " + (leftOut === 1 ? "it needs" : "they need") + " checking.");
    refreshBar();
  }

  // --- The bar ------------------------------------------------------------

  function familyYears() {
    var row = document.querySelector("[data-default-years]");
    var years = row ? row.getAttribute("data-default-years").split("|") : [];
    return years.filter(function (year, index) { return year && years.indexOf(year) === index; });
  }

  // Every year on the page, when the family's own years aren't the filter.
  function yearsToChoose() {
    if (filters.getSelectedYears().length > 0) return familyYears().sort(compareYears);
    var years = [];
    allCards().forEach(function (card) {
      card.getAttribute("data-year-groups").split("|").forEach(function (year) {
        if (year !== "all" && years.indexOf(year) === -1) years.push(year);
      });
    });
    return years.sort(compareYears);
  }

  function compareYears(a, b) {
    var first = yearNumber(a);
    var second = yearNumber(b);
    return first === second ? a.localeCompare(b) : first - second;
  }

  // Kindergarten, then the numbered years, then anything else a newsletter names.
  function yearNumber(year) {
    var number = /^Year (\d+)$/.exec(year);
    return number ? Number(number[1]) : year === "Kindergarten" ? 0 : 100;
  }

  function refreshYears() {
    var select = document.querySelector("[data-bulk-year]");
    var years = yearsToChoose();
    var listed = Array.prototype.slice.call(select.options, 1).map(function (option) { return option.value; });
    select.hidden = years.length < 2;
    if (years.join("|") === listed.join("|")) return;
    var chosen = select.value;
    select.length = 1;
    years.forEach(function (year) { select.add(new Option(year, year)); });
    select.value = years.indexOf(chosen) === -1 ? "" : chosen;
  }

  // Skipping for one child can skip something another child needs.
  function skipQuestion(cards) {
    var years = familyYears();
    var shared = cards.filter(function (card) {
      return years.filter(function (year) { return filters.cardMatchesYears(card, [year]); }).length > 1;
    }).length;
    if (shared === 0) return null;
    if (cards.length === 1) return "Skip 1 event? It is also for other year groups.";
    return "Skip " + cards.length + " events? " + shared + " of them " + (shared === 1 ? "is" : "are") +
      " also for other year groups.";
  }

  function refreshSkip() {
    var cards = skippableCards();
    var button = document.querySelector("[data-bulk-skip]");
    var question = skipQuestion(cards);
    var kept = cardsToSkip().length - cards.length;
    button.textContent = "Skip " + cards.length;
    // htmx switches it off, and back on, around a save elsewhere in the list.
    button.disabled = cards.length === 0 || button.hasAttribute("data-disabled-by-htmx");
    if (question) button.setAttribute("hx-confirm", question);
    else button.removeAttribute("hx-confirm");
    setText("[data-bulk-reminders]", kept === 0 ? "" :
      kept + (kept === 1 ? " has a reminder, so it" : " have a reminder, so they") + " can't be skipped.");
  }

  function refreshAdd() {
    var cards = addableCards();
    var button = document.querySelector("[data-bulk-add]");
    var ideas = cards.filter(function (card) { return card.querySelector('[hx-post$="/use_idea"]'); }).length;
    button.textContent = "Add " + cards.length;
    button.disabled = cards.length === 0 || cards.length > MAX_ADD;
    setText("[data-bulk-limit]", cards.length > MAX_ADD ? "Add up to " + MAX_ADD + " at a time." : "");
    setText("[data-bulk-ideas]", ideas === 0 ? "" :
      ideas + (ideas === 1 ? " has" : " have") + " an AI idea you haven't used.");
  }

  function refreshBar() {
    if (!document.querySelector("[data-merge-bar]")) return;
    var ticked = tickedCards().length;
    var canMerge = window.SchoolBellMerge.canMerge(ticked);
    setText("[data-merge-count]", String(ticked));
    document.querySelector("[data-merge-open]").disabled = !canMerge;
    setText("[data-merge-hint]", canMerge ? "" :
      ticked === 0 ? "Tick events to add, skip or merge." : "Merge 2 to 10 at a time.");
    refreshYears();
    refreshAdd();
    refreshSkip();
  }

  function showNote(text) {
    setText("[data-bulk-note]", text);
  }

  // --- A search -----------------------------------------------------------

  // Unticks the cards a search hides. A pause at "2" on the way to "28 Dec"
  // hides cards that the finished search shows, so their ticks come back until
  // forgetUnticked() marks the search as finished.
  function keepMatching(matches) {
    var cards = tickedCards().concat(unticked);
    unticked = cards.filter(function (card) { return !matches(card); });
    cards.forEach(function (card) { setTick(card, unticked.indexOf(card) === -1); });
    showNote("");
    refreshBar();
  }

  function forgetUnticked() {
    unticked = [];
  }

  // --- Events -------------------------------------------------------------

  document.addEventListener("click", function (event) {
    var week = event.target.closest("[data-select-week]");
    if (week) {
      var key = week.getAttribute("data-select-week");
      tickShown(function (card) { return (card.getAttribute("data-week-key") || "tbd") === key; });
    } else if (event.target.closest("[data-select-all]")) {
      tickShown(function () { return true; });
    } else if (event.target.closest("[data-bulk-add]")) {
      window.SchoolBellBulkAdd.start(addableCards());
    } else if (event.target.closest("[data-status-filter], [data-clear-all-filters]")) {
      showNote("");
    }
  });

  document.addEventListener("change", function (event) {
    if (event.target.matches("[data-bulk-year]")) showNote("");
    if (!event.target.matches("[data-merge-select]")) return;
    setTick(event.target.closest(".notice-card"), event.target.checked);
    showNote("");
    refreshBar();
  });

  document.addEventListener("htmx:configRequest", function (event) {
    if (!event.detail.elt.matches("[data-bulk-skip]")) return;
    // With the ones it will keep, so that its message says how many.
    event.detail.parameters.fingerprints = idsOf(cardsToSkip());
    event.detail.parameters.with_reminder = idsOf(cardsToSkip().filter(hasReminder));
  });

  function idsOf(cards) {
    return cards.map(function (card) { return card.getAttribute("data-merge-fp"); }).join(",");
  }

  // Around each request, htmx switches buttons off and back on.
  document.addEventListener("htmx:beforeSend", refreshBar);
  document.addEventListener("htmx:afterRequest", function (event) {
    // The event may be the one that was left out.
    if (event.detail.successful && event.detail.target.matches(".notice-card")) showNote("");
    refreshBar();
  });

  // The button just pressed is gone, so go on from the message, beside Undo.
  // Undo works only once the swap has settled.
  document.addEventListener("htmx:afterSettle", function (event) {
    var path = event.detail.pathInfo && event.detail.pathInfo.requestPath;
    var message = /\/(skip|restore)_selected$/.test(path) && document.querySelector("[data-list-message]");
    if (!message) return;
    message.setAttribute("tabindex", "-1");
    message.focus();
  });

  window.SchoolBellBulkSelect = {
    forgetUnticked: forgetUnticked,
    keepMatching: keepMatching,
    refreshBar: refreshBar,
    setMode: setMode,
    showNote: showNote,
    tickedCards: tickedCards,
    untick: untick
  };
})();
