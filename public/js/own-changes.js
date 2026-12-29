(function () {
  "use strict";

  // The other parent, or a newsletter, may have changed things since this page
  // was opened. So a save names the fields changed here, and a button for the
  // whole list names the events shown here. The server leaves the rest alone.

  function isChanged(field) {
    return field.type === "checkbox" || field.type === "radio" ? field.checked !== field.defaultChecked : field.value !== field.defaultValue;
  }

  function changedFields(form) {
    return Array.prototype.filter.call(form.elements, function (field) {
      return field.name && field.type !== "hidden" && isChanged(field);
    }).map(function (field) { return field.name.replace("[]", ""); }).join(",");
  }

  function shownEvents(status) {
    return window.SchoolBellFilters.bulkCards(status).map(function (card) {
      return card.id.replace("notice-", "");
    }).join(",");
  }

  // The AI note under a box goes once the words in it are the parent's own.
  document.addEventListener("input", function (event) {
    var field = event.target;
    var note = field.name === "prep_notes" && field.parentNode.querySelector(".prep-box-note");
    if (note) note.hidden = isChanged(field);
  });

  // The button whose question has just been answered with yes (BL-044). htmx sends
  // straight after, so this lasts for that one request.
  var agreedToRemove = null;

  document.addEventListener("htmx:configRequest", function (event) {
    var source = event.detail.elt;
    var parameters = event.detail.parameters;
    if (source.matches("[data-edit-drawer] form.form-grid, [data-names-changes]")) parameters.changed = changedFields(source);
    if (source.matches("[data-skip-remaining]")) parameters.shown = shownEvents("pending");
    if (source.matches("[data-clear-skipped]")) parameters.shown = shownEvents("skipped");
    if (agreedToRemove === source) parameters.remove_entry = "1";
    agreedToRemove = null;
  });

  // A reply replaces a card, the list or the page, along with anything typed
  // there. So ask first, unless the changes are the ones being saved.
  function keepTyping(areas, source) {
    var unsaved = areas.some(function (area) {
      var forms = area.querySelectorAll("[data-edit-drawer]:not([hidden]) form.form-grid");
      return Array.prototype.some.call(forms, function (form) {
        return form !== source && changedFields(form) !== "";
      });
    });
    return unsaved && !window.confirm("You haven't saved your changes. Carry on without them?");
  }

  document.addEventListener("htmx:confirm", function (event) {
    var source = event.detail.elt;
    var question = source.getAttribute("data-remove-question");
    agreedToRemove = null;
    // A run over several events asks once, before it starts.
    if (!window.SchoolBellOneAtATime.isSending(source) &&
        (keepTyping([event.detail.target], source) || (question && !window.confirm(question)))) {
      event.preventDefault();
      return;
    }
    if (question) agreedToRemove = source;
  });

  // Before busy-forms.js, which would leave the button saying "Checking…".
  document.addEventListener("submit", function (event) {
    if (event.target.hasAttribute("hx-post") || !keepTyping([document], event.target)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
  }, true);

  window.SchoolBellOwnChanges = { keepTyping: keepTyping };
})();
