(function () {
  "use strict";

  // Presses the button on each chosen card, one at a time (BL-005, BL-037). Each
  // card is saved, or refused, by its own request, and shows its own reason.
  //
  // A job says what to press and how to describe it:
  //   cards       the cards, in order
  //   list        the element that the result goes at the top of
  //   buttonFor   card -> its button, or null
  //   switchOff   selector for what can't be used until it ends
  //   doing       "Adding", for the progress
  //   unsure      what to say on a card when nobody can tell what happened
  //   succeeded   the card in a reply with status 200 -> whether it worked
  //   hasProblem  card -> whether it still has something to look at
  //   resultText  run -> the sentence at the end
  //   countsWaiting  optional, true if resultText counts the ones not tried too
  //   values      optional, sent with each request
  //   ended       optional, before the result is shown
  //   reveal      optional, shows a card that a filter has hidden

  var filters = window.SchoolBellFilters;
  // Lost connection, signed out, out-of-date page, too many at once: the next
  // one would only fail in the same way.
  var STOP_AFTER = [0, 401, 403, 429];
  var run = null;

  function isRunning() {
    return run !== null;
  }

  function start(job) {
    if (run) return;
    run = {
      job: job,
      waiting: job.cards.map(function (card) { return card.id; }),
      total: job.cards.length,
      done: 0,
      failed: [],
      unsure: [], // the failed ones that no card came back for
      errors: {},
      button: null,
      stopping: false
    };
    // Whatever goes wrong on the way, finish() gives the page back.
    Promise.resolve().then(begin).then(next).catch(function (error) { console.error(error); }).then(finish);
  }

  function begin() {
    filters.removeElements(document.querySelectorAll("[data-bulk-result], [data-htmx-error]"));
    showProgress();
    document.querySelector("[data-bulk-run]").hidden = false;
    document.querySelector("[data-bulk-stop]").focus();
    switchOff(run.job, true);
    window.addEventListener("beforeunload", warn);
  }

  function next() {
    if (run.stopping || run.waiting.length === 0) return null;
    showProgress();
    return send(run.waiting[0]).then(function (xhr) {
      record(run.waiting[0], xhr);
      run.waiting.shift();
      return next();
    });
  }

  // Gives the reply, or null if there wasn't one, once htmx has finished with it.
  function send(id) {
    // Looked up now, because each reply replaces a card.
    var card = cardFor(id);
    var button = card && run.job.buttonFor(card);
    if (!button) return Promise.resolve(null);
    // htmx sends from the element with the address, which can be a form.
    var source = button.closest("[hx-post]");
    run.button = source;

    return new Promise(function (resolve) {
      var xhr = null;
      function end() { resolve(xhr); }
      source.addEventListener("htmx:afterRequest", function (event) { xhr = event.detail.xhr; }, { once: true });
      // After an error of its own, htmx never settles its promise. By then the
      // button may be off the page, where the document wouldn't hear of it.
      source.addEventListener("htmx:onLoadError", end, { once: true });
      window.htmx.ajax("POST", source.getAttribute("hx-post"), { source: source, values: run.job.values }).then(end, end);
    });
  }

  function record(id, xhr) {
    var reply = xhr && cardIn(xhr.responseText);
    if (xhr && STOP_AFTER.indexOf(xhr.status) !== -1) run.stopping = true;
    if (reply && xhr.status === 200 && run.job.succeeded(reply)) {
      run.done += 1;
      return;
    }
    run.failed.push(id);
    // A card that comes back shows the reason itself.
    if (reply) return;
    run.unsure.push(id);
    if (!run.errors[id]) run.errors[id] = filters.createAlert(run.job.unsure, "data-htmx-error", "true");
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
    switchOff(ended.job, false);
    document.querySelector("[data-bulk-run]").hidden = true;

    Object.keys(ended.errors).forEach(function (id) { showError(id, ended.errors[id]); });
    if (ended.job.ended) ended.job.ended();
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
    var message = document.createElement("div");
    message.className = "alert alert-info";
    message.setAttribute("role", "status");
    message.setAttribute("tabindex", "-1");
    message.setAttribute("data-bulk-result", "");
    message.textContent = resultText(ended);
    if (cardWithProblem(ended)) message.appendChild(buildReasonButton(ended));
    ended.job.list.insertBefore(message, ended.job.list.firstChild);
    message.focus();
  }

  function resultText(ended) {
    var parts = [ended.job.resultText(ended)];
    if (ended.waiting.length > 0 && !ended.job.countsWaiting) parts.push("Stopped with " + ended.waiting.length + " not tried yet.");
    return parts.join(" ");
  }

  function buildReasonButton(ended) {
    var button = document.createElement("button");
    button.type = "button";
    button.className = "btn btn-secondary btn-sm";
    button.textContent = "Show why";
    button.addEventListener("click", function () {
      var card = cardWithProblem(ended);
      if (card) return showReason(ended.job, card);
      button.closest("[data-bulk-result]").focus();
      button.remove();
    });
    return button;
  }

  // The parent may have dealt with some of them since the run.
  function cardWithProblem(ended) {
    return ended.failed.map(cardFor).filter(function (card) {
      return card && (card.querySelector(".alert-danger") || ended.job.hasProblem(card));
    })[0];
  }

  function cardFor(id) {
    return document.getElementById(id);
  }

  function showReason(job, card) {
    if (job.reveal) job.reveal(card);
    var reason = card.querySelector(".alert-danger") || card.querySelector(".out-of-date-message") || card;
    reason.setAttribute("tabindex", "-1");
    reason.focus({ preventScroll: true });
    reason.scrollIntoView({ block: "center" });
  }

  function showProgress() {
    var progress = document.querySelector("[data-bulk-progress]");
    var text = run.job.doing + " " + (run.total - run.waiting.length + 1) + " of " + run.total +
      (run.stopping ? ", then stopping" : "");
    // Setting the same words again would make screen readers repeat them.
    if (progress.textContent !== text) progress.textContent = text;
  }

  // Everything but Stop and the progress beside it.
  function switchOff(job, off) {
    document.querySelectorAll(job.switchOff).forEach(function (element) { element.inert = off; });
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

  window.SchoolBellOneAtATime = {
    holdError: holdError,
    isRunning: isRunning,
    isSending: isSending,
    start: start
  };
})();
