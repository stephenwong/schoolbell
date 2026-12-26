(function () {
  "use strict";

  // The other parent, or a newsletter, may have changed things since this page
  // was opened. So a save names the fields changed here, and a button for the
  // whole list names the events shown here. The server leaves the rest alone.

  function isChanged(field) {
    return field.type === "checkbox" ? field.checked !== field.defaultChecked : field.value !== field.defaultValue;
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

  document.addEventListener("htmx:configRequest", function (event) {
    var source = event.detail.elt;
    var parameters = event.detail.parameters;
    if (source.matches("[data-edit-drawer] form.form-grid")) parameters.changed = changedFields(source);
    if (source.matches("[data-skip-remaining]")) parameters.shown = shownEvents("pending");
    if (source.matches("[data-clear-skipped]")) parameters.shown = shownEvents("skipped");
  });

  // A reply replaces a card, the list or the page, along with anything typed
  // there. So ask first, unless the changes are the ones being saved.
  function keepTyping(area, source) {
    var forms = area.querySelectorAll("[data-edit-drawer]:not([hidden]) form.form-grid");
    var unsaved = Array.prototype.some.call(forms, function (form) {
      return form !== source && changedFields(form) !== "";
    });
    return unsaved && !window.confirm("You haven't saved your changes. Carry on without them?");
  }

  document.addEventListener("htmx:confirm", function (event) {
    if (keepTyping(event.detail.target, event.detail.elt)) event.preventDefault();
  });

  // Before busy-forms.js, which would leave the button saying "Checking…".
  document.addEventListener("submit", function (event) {
    if (event.target.hasAttribute("hx-post") || !keepTyping(document, event.target)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
  }, true);
})();
