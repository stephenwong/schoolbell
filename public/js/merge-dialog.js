(function () {
  "use strict";

  var MIN_MERGE = 2;
  var MAX_MERGE = 10;
  var MERGE_WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  var MERGE_MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

  var unticked = [];

  function setMode(active) {
    var toggle = document.querySelector("[data-merge-mode-toggle]");
    if (toggle) toggle.setAttribute("aria-pressed", active ? "true" : "false");

    var bar = document.querySelector("[data-merge-bar]");
    if (bar) bar.hidden = !active;
    if (document.body) document.body.classList.toggle("is-merge-mode", active);

    var controls = document.querySelectorAll(".merge-select-control");
    for (var i = 0; i < controls.length; i += 1) {
      controls[i].hidden = !active;
    }

    if (!active) {
      forgetUnticked();
      var boxes = document.querySelectorAll("[data-merge-select]");
      for (var j = 0; j < boxes.length; j += 1) {
        boxes[j].checked = false;
        var card = boxes[j].closest(".notice-card");
        if (card) card.classList.remove("is-merge-selected");
      }
    }
    updateBar();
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

  function updateBar() {
    var cards = getSelectedMergeCards();
    var countEl = document.querySelector("[data-merge-count]");
    if (countEl) countEl.textContent = String(cards.length);
    var openBtn = document.querySelector("[data-merge-open]");
    if (openBtn) openBtn.disabled = cards.length < MIN_MERGE || cards.length > MAX_MERGE;
  }

  // Unticks the cards a search hides. A pause at "2" on the way to "28 Dec"
  // hides cards that the finished search shows, so their ticks come back until
  // forgetUnticked() marks the search as finished.
  function keepMatching(matches) {
    var cards = getSelectedMergeCards().concat(unticked);
    unticked = cards.filter(function (card) { return !matches(card); });
    cards.forEach(function (card) {
      var keep = unticked.indexOf(card) === -1;
      card.querySelector("[data-merge-select]").checked = keep;
      card.classList.toggle("is-merge-selected", keep);
    });
    updateBar();
  }

  function forgetUnticked() {
    unticked = [];
  }

  function createFieldset(legendText) {
    var fieldset = document.createElement("fieldset");
    fieldset.className = "merge-fieldset";
    var legend = document.createElement("legend");
    legend.textContent = legendText;
    fieldset.appendChild(legend);
    return fieldset;
  }

  function createRadioOption(name, value, text, checked, detailLines) {
    var label = document.createElement("label");
    label.className = "merge-option";
    var radio = document.createElement("input");
    radio.type = "radio";
    radio.name = name;
    radio.value = value;
    radio.checked = checked;
    label.appendChild(radio);
    var span = document.createElement("span");
    span.className = "merge-option-text";
    var titleSpan = document.createElement("span");
    titleSpan.textContent = text;
    span.appendChild(titleSpan);
    (detailLines || []).forEach(function (line, idx) {
      var detail = document.createElement("span");
      detail.className = idx === 0 ? "merge-option-detail" : "merge-option-quote";
      detail.textContent = line;
      span.appendChild(detail);
    });
    label.appendChild(span);
    return label;
  }

  function collectItems(cards) {
    var items = cards.map(function (card) {
      return {
        fp: card.getAttribute("data-merge-fp") || "",
        title: card.getAttribute("data-merge-title") || "",
        date: card.getAttribute("data-merge-date") || "",
        location: card.getAttribute("data-merge-location") || "",
        status: card.getAttribute("data-merge-status") || "",
        startTime: card.getAttribute("data-start-time") || "",
        endDate: card.getAttribute("data-end-date") || "",
        years: card.getAttribute("data-year-groups") || "",
        quote: card.getAttribute("data-merge-source-quote") || "",
        allDay: card.getAttribute("data-all-day") || ""
      };
    });

    var approvedCount = 0;
    var defaultTargetIdx = 0;
    items.forEach(function (item, idx) {
      if (item.status !== "approved") return;
      approvedCount += 1;
      if (approvedCount === 1) defaultTargetIdx = idx;
    });

    return { items: items, approvedCount: approvedCount, defaultTargetIdx: defaultTargetIdx };
  }

  function formatDateLabel(iso) {
    var match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(iso || "");
    if (!match) return iso || "";
    var date = new Date(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
    return MERGE_WEEKDAYS[date.getDay()] + " " + Number(match[3]) + " " + MERGE_MONTHS[Number(match[2]) - 1];
  }

  function formatDateRangeLabel(item) {
    var start = formatDateLabel(item.date);
    if (item.endDate && item.endDate !== item.date) {
      var end = formatDateLabel(item.endDate);
      if (end && end !== start) return start + " \u2013 " + end;
    }
    return start;
  }

  function formatTimeLabel(item) {
    // Mirrors the card truth (format_time_range): the all_day flag decides,
    // never the presence of a leftover start time (the two are stored
    // independently, so timed-with-blank-time and all-day-with-time both occur).
    if (item.allDay === "true") return "All day";
    var match = /^(\d{1,2}):([0-5]\d)$/.exec((item.startTime || "").trim());
    if (!match) return "Time TBC";
    var hour = Number(match[1]);
    if (hour > 23) return "Time TBC";
    var suffix = hour < 12 ? "am" : "pm";
    var hour12 = hour % 12;
    if (hour12 === 0) hour12 = 12;
    return hour12 + ":" + match[2] + suffix;
  }

  function todayIsoLabel() {
    var list = document.getElementById("notice-list");
    var value = list ? (list.getAttribute("data-today-iso") || "") : "";
    if (/^\d{4}-\d{2}-\d{2}$/.test(value)) return value;
    var now = new Date();
    var month = String(now.getMonth() + 1).padStart(2, "0");
    var day = String(now.getDate()).padStart(2, "0");
    return now.getFullYear() + "-" + month + "-" + day;
  }

  function statusLabelFor(item) {
    var base = item.status === "approved" ? "Added" : item.status === "skipped" ? "Skipped" : "To review";
    var effectiveEnd = item.endDate || item.date;
    if (effectiveEnd && effectiveEnd < todayIsoLabel()) {
      return item.status === "pending" || !item.status ? "Past" : "Past \u00b7 " + base;
    }
    return base;
  }

  function yearsLabelFor(item) {
    if (!item.years || item.years === "all") return "All years";
    var years = item.years.split("|").filter(Boolean);
    return years.length ? years.join(", ") : "All years";
  }

  function quoteLabelFor(item) {
    var quote = (item.quote || "").replace(/\s+/g, " ").trim();
    if (!quote) return "";
    return quote.length > 110 ? quote.slice(0, 107).trim() + "\u2026" : quote;
  }

  function mergeDetailLines(item) {
    var parts = [
      formatDateRangeLabel(item),
      formatTimeLabel(item),
      item.location,
      yearsLabelFor(item),
      statusLabelFor(item)
    ].map(function (part) { return (part || "").trim(); }).filter(Boolean);
    var lines = [];
    if (parts.length) lines.push(parts.join(" \u00b7 "));
    var quote = quoteLabelFor(item);
    if (quote) lines.push(quote);
    return lines;
  }

  function buildTargetSection(items, approvedCount, defaultTargetIdx, hidden) {
    var hasApproved = approvedCount > 0;
    var targetFieldset = createFieldset("Event to keep");
    items.forEach(function (item, idx) {
      if (!hasApproved || item.status === "approved") {
        targetFieldset.appendChild(
          createRadioOption("target_fingerprint", item.fp, item.title, idx === defaultTargetIdx,
                            mergeDetailLines(item))
        );
      }

      if (!hasApproved || item.status !== "approved") {
        var srcInput = document.createElement("input");
        srcInput.type = "hidden";
        srcInput.name = "source_fingerprints[]";
        srcInput.value = item.fp;
        hidden.appendChild(srcInput);
      }
    });
    return targetFieldset;
  }

  function openDialog() {
    var dialog = document.getElementById("merge-dialog");
    var body = document.querySelector("[data-merge-dialog-body]");
    var hidden = document.querySelector("[data-merge-dialog-hidden]");
    var cards = getSelectedMergeCards();
    // Keep the existing programmatic guard semantics: only the minimum is
    // enforced here; the maximum is enforced by the disabled open button
    // (updateBar), so a programmatic open with > MAX_MERGE still proceeds
    // (the server caps merges at 10).
    if (!dialog || !body || !hidden || cards.length < MIN_MERGE) return;

    while (body.firstChild) body.removeChild(body.firstChild);
    while (hidden.firstChild) hidden.removeChild(hidden.firstChild);

    var collected = collectItems(cards);
    var items = collected.items;
    var approvedCount = collected.approvedCount;
    var defaultTargetIdx = collected.defaultTargetIdx;

    body.appendChild(buildTargetSection(items, approvedCount, defaultTargetIdx, hidden));

    var submitBtn = document.querySelector("#merge-dialog button[type='submit']");
    if (submitBtn) submitBtn.disabled = approvedCount > 1;
    if (approvedCount > 1) {
      var warning = document.createElement("p");
      warning.className = "alert alert-warn";
      warning.textContent = "Select only one added event to keep before merging.";
      body.appendChild(warning);
    }

    appendMergePicker(body, "title", "Title", items, undefined, defaultTargetIdx);
    appendMergePicker(body, "start_date", "Date", items, "date", defaultTargetIdx);
    appendMergePicker(body, "location", "Location", items, undefined, defaultTargetIdx);

    if (typeof dialog.showModal === "function") {
      dialog.showModal();
    } else {
      dialog.setAttribute("open", "");
    }
  }

  function appendMergePicker(container, field, heading, items, itemKey, defaultTargetIdx) {
    var key = itemKey || field;
    var values = [];
    items.forEach(function (item) {
      var val = (item[key] || "").trim();
      if (val && values.indexOf(val) === -1) values.push(val);
    });
    if (values.length <= 1) return;

    var targetItem = items[defaultTargetIdx || 0];
    var targetValue = ((targetItem && targetItem[key]) || "").trim();
    var selectedIdx = targetValue && values.indexOf(targetValue) !== -1 ? values.indexOf(targetValue) : 0;

    var fs = createFieldset(heading);
    values.forEach(function (val, idx) {
      fs.appendChild(createRadioOption(field, val, val, idx === selectedIdx));
    });
    container.appendChild(fs);
  }

  function closeDialog() {
    var dialog = document.getElementById("merge-dialog");
    if (!dialog) return;
    if (typeof dialog.close === "function" && dialog.open) {
      dialog.close();
    } else {
      dialog.removeAttribute("open");
    }
  }

  window.SchoolBellMerge = {
    setMode: setMode,
    updateBar: updateBar,
    keepMatching: keepMatching,
    forgetUnticked: forgetUnticked,
    openDialog: openDialog,
    closeDialog: closeDialog
  };
})();
