"use strict";

(function () {
  var filters = window.SchoolBellFilters;

  document.addEventListener("htmx:configRequest", function (event) {
    var meta = document.querySelector('meta[name="csrf-token"]');
    if (meta && meta.content) {
      event.detail.headers["X-CSRF-Token"] = meta.content;
    }
  });

  document.addEventListener("click", function (event) {
    var sortBtn = event.target.closest("[data-sort-toggle]");
    if (sortBtn) {
      var sortDir = filters.toggleSortDir();
      sortBtn.setAttribute("data-sort-dir", sortDir);
      sortBtn.textContent = sortDir === "asc" ? "Date: Soonest \u2191" : "Date: Latest \u2193";
      filters.applyFilters();
      return;
    }

    if (event.target.closest("[data-hide-past-skipped]")) {
      filters.toggleHidePastSkipped();
      filters.applyFilters();
      return;
    }

    var editBtn = event.target.closest("[data-edit-toggle]");
    if (editBtn) {
      var targetId = editBtn.getAttribute("aria-controls");
      var container = editBtn.closest(".notice-card, .toolbar");
      var drawer = (targetId && document.getElementById(targetId)) || (container && container.querySelector("[data-edit-drawer]"));
      if (drawer) {
        var opening = drawer.hidden;
        drawer.hidden = !opening;
        editBtn.setAttribute("aria-expanded", opening ? "true" : "false");
      }
      return;
    }

    var routineStatusBtn = event.target.closest("[data-routine-status-filter]");
    if (routineStatusBtn) {
      applyRoutineStatusFilter(routineStatusBtn.getAttribute("data-routine-status-filter"));
      return;
    }

    var statusBtn = event.target.closest("[data-status-filter]");
    if (statusBtn) {
      var sessionSkippedCards = document.querySelectorAll("[data-session-skipped]");
      for (var i = 0; i < sessionSkippedCards.length; i += 1) {
        sessionSkippedCards[i].removeAttribute("data-session-skipped");
      }
      filters.setStatusFilter(statusBtn.getAttribute("data-status-filter"));
      filters.applyFilters();
      return;
    }

    var yearChip = event.target.closest("[data-year-chip]");
    if (yearChip) {
      var pressed = yearChip.getAttribute("aria-pressed") === "true";
      yearChip.setAttribute("aria-pressed", pressed ? "false" : "true");
      filters.saveYears(filters.getSelectedYears());
      filters.applyFilters();
      return;
    }

    if (event.target.closest("[data-year-reset]")) {
      filters.clearYearFilters();
      filters.applyFilters();
      return;
    }

    if (event.target.closest("[data-clear-all-filters]")) {
      filters.setStatusFilter("upcoming");
      filters.clearYearFilters();
      filters.applyFilters();
      return;
    }

    var mergeToggle = event.target.closest("[data-merge-mode-toggle]");
    if (mergeToggle) {
      setMergeMode(mergeToggle.getAttribute("aria-pressed") !== "true");
      return;
    }

    if (event.target.closest("[data-merge-cancel]")) {
      setMergeMode(false);
      return;
    }

    if (event.target.closest("[data-merge-open]")) {
      openMergeDialog();
      return;
    }

    if (event.target.closest("[data-merge-dialog-close]")) {
      closeMergeDialog();
    }
  });

  document.addEventListener("change", function (event) {
    var checkbox = event.target.closest("[data-merge-select]");
    if (checkbox) {
      var card = checkbox.closest(".notice-card");
      if (card) card.classList.toggle("is-merge-selected", checkbox.checked);
      updateMergeBar();
    }
  });

  document.addEventListener("DOMContentLoaded", filters.initFilters);
  document.addEventListener("submit", function (event) {
    var form = event.target.closest("[data-busy-form]");
    if (!form) return;
    if (form.getAttribute("data-busy-active") === "true") {
      event.preventDefault();
      return;
    }
    form.setAttribute("data-busy-active", "true");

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

    var submitButtons = document.querySelectorAll('[data-busy-form] button[type="submit"]');
    for (var i = 0; i < submitButtons.length; i += 1) {
      submitButtons[i].disabled = true;
    }

    var banner = document.querySelector("[data-ingest-status]");
    if (banner) {
      banner.hidden = false;
      var prefersReduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
      if (banner.scrollIntoView) {
        banner.scrollIntoView({ behavior: prefersReduced ? "auto" : "smooth", block: "nearest" });
      }
    }
  });

  window.addEventListener("pageshow", function () {
    var busyForms = document.querySelectorAll('[data-busy-form][data-busy-active="true"]');
    for (var i = 0; i < busyForms.length; i += 1) {
      busyForms[i].removeAttribute("data-busy-active");
    }

    var submitButtons = document.querySelectorAll('[data-busy-form] button[type="submit"]');
    for (var j = 0; j < submitButtons.length; j += 1) {
      var btn = submitButtons[j];
      btn.disabled = false;
      btn.classList.remove("is-busy");
      btn.removeAttribute("aria-busy");
      if (btn.hasAttribute("data-original-label")) {
        btn.textContent = btn.getAttribute("data-original-label");
      }
    }

    var banner = document.querySelector("[data-ingest-status]");
    if (banner) {
      banner.hidden = true;
    }
  });

  document.addEventListener("htmx:afterSwap", function (event) {
    var target = event && event.detail && event.detail.target;
    var swapped = target && target.classList && target.classList.contains("notice-card-skipped") ? target : null;
    if (!swapped && target && target.querySelectorAll) {
      var cards = target.querySelectorAll(".notice-card");
      if (cards.length === 1 && cards[0].classList.contains("notice-card-skipped")) {
        swapped = cards[0];
      }
    }
    if (swapped) {
      swapped.setAttribute("data-session-skipped", "true");
    }
    filters.applyFilters();
    syncRoutineCounts();
    if (target && target.id === "notice-list") {
      closeMergeDialog();
      setMergeMode(false);
    }
  });

  function showHtmxError(message) {
    var list = document.getElementById("notice-list");
    var container = list || document.querySelector("main");
    if (!container) return;
    var existing = container.querySelector("[data-htmx-error]");
    if (existing) existing.parentNode.removeChild(existing);
    var banner = document.createElement("div");
    banner.className = "alert alert-danger";
    banner.setAttribute("role", "alert");
    banner.setAttribute("data-htmx-error", "true");
    banner.textContent = message;
    container.insertBefore(banner, container.firstChild);
  }

  document.addEventListener("htmx:responseError", function (event) {
    var xhr = event && event.detail && event.detail.xhr;
    var status = xhr ? xhr.status : 0;
    var message = status >= 400
      ? "Action failed (HTTP " + status + "). Please refresh and try again."
      : "Action failed. Please try again.";
    showHtmxError(message);
  });

  document.addEventListener("htmx:sendError", function () {
    showHtmxError("Network error. Please check your connection and try again.");
  });

  function applyRoutineStatusFilter(filter) {
    var btns = document.querySelectorAll("[data-routine-status-filter]");
    for (var i = 0; i < btns.length; i += 1) {
      btns[i].setAttribute("aria-pressed", btns[i].getAttribute("data-routine-status-filter") === filter ? "true" : "false");
    }
    var cards = document.querySelectorAll("[data-routine-list] [data-routine-status]");
    for (var j = 0; j < cards.length; j += 1) {
      var status = cards[j].getAttribute("data-routine-status");
      cards[j].hidden = filter !== "all" && status !== filter;
    }
  }

  function syncRoutineCounts() {
    var list = document.querySelector("[data-routine-list]");
    if (!list) return;
    var cards = list.querySelectorAll("[data-routine-status]");
    var counts = { all: cards.length, pending: 0, synced: 0, skipped: 0 };
    for (var i = 0; i < cards.length; i += 1) {
      var st = cards[i].getAttribute("data-routine-status");
      if (Object.prototype.hasOwnProperty.call(counts, st)) counts[st] += 1;
    }
    ["all", "pending", "synced", "skipped"].forEach(function (key) {
      var el = document.querySelector('[data-routine-count="' + key + '"]');
      if (el) el.textContent = String(counts[key]);
    });
  }

  function setMergeMode(active) {
    var toggle = document.querySelector("[data-merge-mode-toggle]");
    if (toggle) toggle.setAttribute("aria-pressed", active ? "true" : "false");

    var bar = document.querySelector("[data-merge-bar]");
    if (bar) bar.hidden = !active;

    var controls = document.querySelectorAll(".merge-select-control");
    for (var i = 0; i < controls.length; i += 1) {
      controls[i].hidden = !active;
    }

    if (!active) {
      var boxes = document.querySelectorAll("[data-merge-select]");
      for (var j = 0; j < boxes.length; j += 1) {
        boxes[j].checked = false;
        var card = boxes[j].closest(".notice-card");
        if (card) card.classList.remove("is-merge-selected");
      }
    }
    updateMergeBar();
  }

  function getSelectedMergeCards() {
    var boxes = document.querySelectorAll("[data-merge-select]:checked");
    var cards = [];
    for (var i = 0; i < boxes.length; i += 1) {
      var card = boxes[i].closest(".notice-card");
      if (card) cards.push(card);
    }
    return cards;
  }

  function updateMergeBar() {
    var cards = getSelectedMergeCards();
    var countEl = document.querySelector("[data-merge-count]");
    if (countEl) countEl.textContent = String(cards.length);
    var openBtn = document.querySelector("[data-merge-open]");
    if (openBtn) openBtn.disabled = cards.length < 2 || cards.length > 10;
  }

  function openMergeDialog() {
    var dialog = document.getElementById("merge-dialog");
    var body = document.querySelector("[data-merge-dialog-body]");
    var hidden = document.querySelector("[data-merge-dialog-hidden]");
    var cards = getSelectedMergeCards();
    if (!dialog || !body || !hidden || cards.length < 2) return;

    while (body.firstChild) body.removeChild(body.firstChild);
    while (hidden.firstChild) hidden.removeChild(hidden.firstChild);

    var items = cards.map(function (card) {
      return {
        fp: card.getAttribute("data-merge-fp") || "",
        title: card.getAttribute("data-merge-title") || "",
        date: card.getAttribute("data-merge-date") || "",
        time: card.getAttribute("data-merge-time") || "",
        location: card.getAttribute("data-merge-location") || "",
        status: card.getAttribute("data-merge-status") || ""
      };
    });

    var targetFieldset = document.createElement("fieldset");
    targetFieldset.className = "merge-fieldset";
    var targetLegend = document.createElement("legend");
    targetLegend.textContent = "Event to keep";
    targetFieldset.appendChild(targetLegend);

    var defaultTargetIdx = 0;
    for (var t = 0; t < items.length; t += 1) {
      if (items[t].status === "approved") {
        defaultTargetIdx = t;
        break;
      }
    }

    items.forEach(function (item, idx) {
      var label = document.createElement("label");
      label.className = "merge-option";
      var radio = document.createElement("input");
      radio.type = "radio";
      radio.name = "target_fingerprint";
      radio.value = item.fp;
      radio.checked = idx === defaultTargetIdx;
      label.appendChild(radio);
      var text = document.createElement("span");
      text.textContent = item.title + (item.date ? " (" + item.date + ")" : "");
      label.appendChild(text);
      targetFieldset.appendChild(label);

      var srcInput = document.createElement("input");
      srcInput.type = "hidden";
      srcInput.name = "source_fingerprints[]";
      srcInput.value = item.fp;
      hidden.appendChild(srcInput);
    });
    body.appendChild(targetFieldset);

    appendMergePicker(body, "title", "Title", items);
    appendMergePicker(body, "start_date", "Date", items, "date");
    appendMergePicker(body, "location", "Location", items);

    if (typeof dialog.showModal === "function") {
      dialog.showModal();
    } else {
      dialog.setAttribute("open", "");
    }
  }

  function appendMergePicker(container, field, heading, items, itemKey) {
    var key = itemKey || field;
    var values = [];
    items.forEach(function (item) {
      var val = (item[key] || "").trim();
      if (val && values.indexOf(val) === -1) values.push(val);
    });
    if (values.length <= 1) return;

    var fs = document.createElement("fieldset");
    fs.className = "merge-fieldset";
    var legend = document.createElement("legend");
    legend.textContent = heading;
    fs.appendChild(legend);

    values.forEach(function (val, idx) {
      var label = document.createElement("label");
      label.className = "merge-option";
      var radio = document.createElement("input");
      radio.type = "radio";
      radio.name = field;
      radio.value = val;
      radio.checked = idx === 0;
      label.appendChild(radio);
      var span = document.createElement("span");
      span.textContent = val;
      label.appendChild(span);
      fs.appendChild(label);
    });
    container.appendChild(fs);
  }

  function closeMergeDialog() {
    var dialog = document.getElementById("merge-dialog");
    if (!dialog) return;
    if (typeof dialog.close === "function" && dialog.open) {
      dialog.close();
    } else {
      dialog.removeAttribute("open");
    }
  }
})();
