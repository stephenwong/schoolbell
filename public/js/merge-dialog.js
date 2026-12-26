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
        prep: card.getAttribute("data-merge-prep") || "",
        status: card.getAttribute("data-merge-status") || "",
        time: card.getAttribute("data-merge-time") || "",
        endDate: card.getAttribute("data-end-date") || "",
        endEdited: card.getAttribute("data-end-date-edited") === "true",
        years: card.getAttribute("data-year-groups") || "",
        quote: card.getAttribute("data-merge-source-quote") || "",
        hasReminder: card.getAttribute("data-has-reminder") === "true"
      };
    });

    // An added event is kept if there is one, or else one with a reminder,
    // which can't be merged away.
    var approvedCount = 0;
    var defaultTargetIdx = Math.max(items.findIndex(function (item) { return item.hasReminder; }), 0);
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

  function statusLabelFor(item) {
    var base = item.status === "approved" ? "Added" : item.status === "skipped" ? "Skipped" : "To review";
    if (window.SchoolBellFilters.isPastEvent(item.date, item.endDate)) {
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
      item.time,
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
        addHidden(hidden, "source_fingerprints[]", item.fp);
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

    var pickers = [
      appendMergePicker(body, "title", "Title", items, textOption("title")),
      appendMergePicker(body, "start_date", "Date", items, dateOption(items)),
      appendMergePicker(body, "location", "Location", items, textOption("location")),
      appendMergePicker(body, "prep_notes", "What to bring or wear", items, textOption("prep"))
    ].filter(Boolean);
    connectPickers(body, items, pickers, items[defaultTargetIdx]);

    if (typeof dialog.showModal === "function") {
      dialog.showModal();
    } else {
      dialog.setAttribute("open", "");
    }
  }

  function textOption(key) {
    return function (item) {
      var text = item[key].trim();
      return { value: text, label: text, endDate: "" };
    };
  }

  // A one-day event shares the end of a longer one that starts the same day,
  // because the server fills it in the same way, unless a parent changed it.
  function dateOption(items) {
    return function (item) {
      var longer = [item].concat(item.endEdited ? [] : items).filter(function (other) {
        return other.date === item.date && other.endDate > other.date;
      });
      var endDate = longer.length ? longer[0].endDate : "";
      return { value: item.date, label: formatDateRangeLabel({ date: item.date, endDate: endDate }), endDate: endDate };
    };
  }

  function appendMergePicker(container, field, heading, items, optionFor) {
    var options = [];
    var radios = [];
    var fs = createFieldset(heading);
    function indexOf(option) {
      return options.map(function (other) { return other.value + "|" + other.endDate; })
        .indexOf(option.value + "|" + option.endDate);
    }

    items.forEach(function (item) {
      var option = optionFor(item);
      if (!option.value || indexOf(option) !== -1) return;
      options.push(option);
      var label = createRadioOption("pick_" + field, option.value, option.label, false);
      radios.push(label.querySelector("input"));
      fs.appendChild(label);
    });
    if (options.length <= 1) return null;

    container.appendChild(fs);
    return {
      name: "pick_" + field,
      picked: false,
      select: function (item) { radios[Math.max(indexOf(optionFor(item)), 0)].checked = true; },
      changesTo: function (item) {
        var index = radios.findIndex(function (radio) { return radio.checked; });
        if (index === indexOf(optionFor(item))) return {};
        var fields = {};
        fields[field] = options[index].value;
        if (field === "start_date") fields.end_date = options[index].endDate;
        return fields;
      }
    };
  }

  // Each detail follows the event being kept until the parent picks one by hand.
  // Only what differs from that event is sent, because the server may already
  // have something newer than this page shows.
  function connectPickers(body, items, pickers, keptItem) {
    var changes = document.createElement("div");
    body.appendChild(changes);

    function keep(item) {
      pickers.forEach(function (picker) { if (!picker.picked) picker.select(item); });
      while (changes.firstChild) changes.removeChild(changes.firstChild);
      pickers.forEach(function (picker) {
        var fields = picker.changesTo(item);
        Object.keys(fields).forEach(function (name) { addHidden(changes, name, fields[name]); });
      });
    }

    keep(keptItem);
    body.onchange = function (event) {
      if (event.target.name === "target_fingerprint") {
        keptItem = items.filter(function (item) { return item.fp === event.target.value; })[0];
      }
      pickers.forEach(function (picker) { if (picker.name === event.target.name) picker.picked = true; });
      keep(keptItem);
    };
  }

  function addHidden(container, name, value) {
    var input = document.createElement("input");
    input.type = "hidden";
    input.name = name;
    input.value = value;
    container.appendChild(input);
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
