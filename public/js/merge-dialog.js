(function () {
  "use strict";

  var MIN_MERGE = 2;
  var MAX_MERGE = 10;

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

  function createFieldset(legendText) {
    var fieldset = document.createElement("fieldset");
    fieldset.className = "merge-fieldset";
    var legend = document.createElement("legend");
    legend.textContent = legendText;
    fieldset.appendChild(legend);
    return fieldset;
  }

  function createRadioOption(name, value, text, checked) {
    var label = document.createElement("label");
    label.className = "merge-option";
    var radio = document.createElement("input");
    radio.type = "radio";
    radio.name = name;
    radio.value = value;
    radio.checked = checked;
    label.appendChild(radio);
    var span = document.createElement("span");
    span.textContent = text;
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
        status: card.getAttribute("data-merge-status") || ""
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

  function buildTargetSection(items, approvedCount, defaultTargetIdx, hidden) {
    var hasApproved = approvedCount > 0;
    var targetFieldset = createFieldset("Event to keep");
    items.forEach(function (item, idx) {
      if (!hasApproved || item.status === "approved") {
        var text = item.title + (item.date ? " (" + item.date + ")" : "");
        targetFieldset.appendChild(
          createRadioOption("target_fingerprint", item.fp, text, idx === defaultTargetIdx)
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
    openDialog: openDialog,
    closeDialog: closeDialog
  };
})();
