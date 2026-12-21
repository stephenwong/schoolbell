(function () {
  "use strict";

  function setMode(active) {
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
    if (openBtn) openBtn.disabled = cards.length < 2 || cards.length > 10;
  }

  function openDialog() {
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

    var hasApproved = items.some(function (item) { return item.status === "approved"; });
    var defaultTargetIdx = 0;
    for (var t = 0; t < items.length; t += 1) {
      if (items[t].status === "approved") {
        defaultTargetIdx = t;
        break;
      }
    }

    items.forEach(function (item, idx) {
      if (!hasApproved || item.status === "approved") {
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
      }

      if (!hasApproved || item.status !== "approved") {
        var srcInput = document.createElement("input");
        srcInput.type = "hidden";
        srcInput.name = "source_fingerprints[]";
        srcInput.value = item.fp;
        hidden.appendChild(srcInput);
      }
    });
    body.appendChild(targetFieldset);

    var approvedCount = items.filter(function (item) { return item.status === "approved"; }).length;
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
      radio.checked = idx === selectedIdx;
      label.appendChild(radio);
      var span = document.createElement("span");
      span.textContent = val;
      label.appendChild(span);
      fs.appendChild(label);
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
