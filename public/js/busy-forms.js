"use strict";

(function () {
  var filters = window.SchoolBellFilters;

  // The server checks these too, in the same words (lib/routes/routine_form.rb).
  function guardRoutineChoices(event) {
    var form = event.target;
    if (!form || !form.querySelector || !form.querySelector('input[name="days_of_week[]"]')) return false;
    var days = form.querySelectorAll('input[name="days_of_week[]"]:checked').length;
    var monthly = form.querySelector('input[name="repeats"][value="monthly"]:checked');
    if (days === 0) {
      showRoutineChoiceError(form, ".day-picker-fieldset", "Select at least one weekday for the routine");
    } else if (monthly && !form.querySelector('input[name="month_week"]:checked')) {
      showRoutineChoiceError(form, ".month-week-fieldset", "Choose which week of the month the routine is on");
    } else if (monthly && days > 1) {
      showRoutineChoiceError(form, ".day-picker-fieldset", "Choose only one weekday for a monthly routine");
    } else {
      return false;
    }
    event.preventDefault();
    event.stopPropagation();
    return true;
  }

  function setBusyState(form, active) {
    if (form) {
      if (active) {
        form.setAttribute("data-busy-active", "true");
      } else {
        form.removeAttribute("data-busy-active");
      }
    }

    var submitButtons = document.querySelectorAll('[data-busy-form] button[type="submit"]');
    for (var i = 0; i < submitButtons.length; i += 1) {
      if (active) {
        submitButtons[i].disabled = true;
      } else {
        submitButtons[i].disabled = false;
        submitButtons[i].classList.remove("is-busy");
        submitButtons[i].removeAttribute("aria-busy");
        if (submitButtons[i].hasAttribute("data-original-label")) {
          submitButtons[i].textContent = submitButtons[i].getAttribute("data-original-label");
        }
      }
    }

    // The reply replaces the whole page, so nothing new can be typed on a card or
    // done to the ticked events until then. Nor while cards are being sent one at a time, if
    // the parent chose to stay on the page.
    document.querySelectorAll(".notice-list, [data-bulk-controls]").forEach(function (area) {
      area.inert = active || window.SchoolBellOneAtATime.isRunning();
    });

    var banner = document.querySelector("[data-ingest-status]");
    if (banner) {
      // Only newsletter scans have the slow wait this banner describes.
      if (active && form && form.hasAttribute("data-busy-scan")) {
        banner.hidden = false;
        var prefersReduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
        if (banner.scrollIntoView) {
          banner.scrollIntoView({ behavior: prefersReduced ? "auto" : "smooth", block: "nearest" });
        }
      } else {
        banner.hidden = true;
      }
    }
  }

  document.addEventListener("submit", function (event) {
    if (guardRoutineChoices(event)) return;
    var form = event.target.closest("[data-busy-form]");
    if (!form) return;
    if (form.getAttribute("data-busy-active") === "true") {
      event.preventDefault();
      event.stopPropagation();
      return;
    }

    var activeBtn = event.submitter || form.querySelector('button[type="submit"]');
    var label = form.getAttribute("data-busy-label");
    if (activeBtn) {
      if (!activeBtn.hasAttribute("data-original-label")) {
        activeBtn.setAttribute("data-original-label", activeBtn.textContent);
      }
      if (label) {
        activeBtn.textContent = label;
      }
      activeBtn.classList.add("is-busy");
      activeBtn.setAttribute("aria-busy", "true");
    }

    setBusyState(form, true);
  }, true);

  function endBusyForms() {
    var busyForms = document.querySelectorAll('[data-busy-form][data-busy-active="true"]');
    for (var i = 0; i < busyForms.length; i += 1) {
      setBusyState(busyForms[i], false);
    }
    // Preserve the unconditional reset on a plain pageshow (no busy form).
    if (busyForms.length === 0) setBusyState(null, false);
  }

  window.addEventListener("pageshow", endBusyForms);
  // Pressing Stop leaves the same page showing, with the wrong link to correct.
  // A search ends the browser's record of the load too, but the form is still
  // being sent. The browser then reports the new address straight afterwards.
  if (window.navigation) {
    window.navigation.addEventListener("navigateerror", function () {
      var stopped = window.setTimeout(endBusyForms);
      window.navigation.addEventListener("navigate", function () { window.clearTimeout(stopped); }, { once: true });
    });
  }

  function showRoutineChoiceError(form, choices, text) {
    var existing = form.querySelector("[data-routine-choice-error]");
    if (existing) filters.removeElements([existing]);
    var banner = filters.createAlert(text, "data-routine-choice-error", "true");
    // Beside the choices, because the top of the form can be off the screen. Below
    // them, so a second press of Save lands on the message and not on a choice.
    var fieldset = form.querySelector(choices);
    fieldset.after(banner);
    fieldset.setAttribute("tabindex", "-1");
    fieldset.focus();
    banner.scrollIntoView({ block: "nearest" });
  }
})();
