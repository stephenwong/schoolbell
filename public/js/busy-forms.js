"use strict";

(function () {
  var filters = window.SchoolBellFilters;

  function guardRoutineWeekdays(event) {
    var submitForm = event.target;
    if (submitForm && submitForm.querySelector && submitForm.querySelector('input[name="days_of_week[]"]')) {
      var checkedDays = submitForm.querySelectorAll('input[name="days_of_week[]"]:checked');
      if (checkedDays.length === 0) {
        event.preventDefault();
        event.stopPropagation();
        showRoutineWeekdayError(submitForm);
        return true;
      }
    }
    return false;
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
    if (guardRoutineWeekdays(event)) return;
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

  function showRoutineWeekdayError(form) {
    var existing = form.querySelector("[data-routine-weekday-error]");
    if (existing) filters.removeElements([existing]);
    var banner = filters.createAlert("Select at least one weekday for the routine", "data-routine-weekday-error", "true");
    // Beside the days, because the top of the form can be off the screen. Below
    // them, so a second press of Save lands on the message and not on a day.
    var fieldset = form.querySelector(".day-picker-fieldset");
    fieldset.after(banner);
    fieldset.setAttribute("tabindex", "-1");
    fieldset.focus();
    banner.scrollIntoView({ block: "nearest" });
  }
})();
