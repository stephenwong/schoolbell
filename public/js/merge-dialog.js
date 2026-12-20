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
