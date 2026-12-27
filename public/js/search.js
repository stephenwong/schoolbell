"use strict";

// BL-004: the search box on Events and Routines. This file owns the box,
// matching, highlighting, the empty message and the ?q= address. It loads
// before filters.js and routines.js, which call matches() for each card and
// refresh() at the end of every filter pass; app.js calls init() with the
// function to run when the search changes. The text a card is matched on is
// built by lib/view_helpers/card_search_text.rb (data-search-text).

(function (global) {
  var MAX_LENGTH = 100;
  var TYPING_PAUSE_MS = 150;
  var HIGHLIGHT_NAME = "card-search";
  var FIELD_BREAK = "|";
  // "P & C" and "P and C" are one word, the same as "P&C".
  var WORD = /\p{L}(?:\s*&\s*|\s+and\s+)\p{L}(?:['\u2019]\p{L}+)?(?![\p{L}\p{M}\p{N}])|[\p{L}\p{M}\p{N}]+(?:['\u2019&][\p{L}\p{M}\p{N}]+)*/giu;
  var NUMBER = /^\d+$/;
  var DAY = /^\d{1,2}$/;
  var MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august", "september",
    "october", "november", "december"];
  var NUMBERED = ["term", "week", "year", "stage"];
  var ALIASES = new Map([["wk", "week"], ["yr", "year"], ["years", "year"]]);
  // On the card but not searched, so never highlighted.
  var UNSEARCHED = ".badge, .meta-time, .meta-kept, .mentions-toggle, .action-callout-label, .newsletter-source-prefix, " +
    ".skipped-note, .btn, .prep-callout-label, .prep-ai-note, .prep-message, .prep-idea-unused";
  // "Term 4 Wk 1 \u00b7 12 Oct": only the date is searched. An undated newsletter
  // shows its title, which isn't searched at all.
  var SOURCE_LABELS = ".newsletter-source-link, .skipped-source-link, .mention-newsletter";
  var SOURCE_DATE = /\d{1,2} \p{L}{3}(?: \d{4})?\s*$/u;
  // "For Mia", "Due 18 Sep 2030", "Until 22 Oct": the first word isn't searched.
  var PREFIXED = ".year-tag, .action-callout-due, .meta-item:not(.meta-location)";
  var PREFIX = /^\s*(?:For|Due|Until)\s/;

  var query = "";
  var units = [];
  var onChange = function () {};
  var onFinish = function () {};
  var typingTimer = null;

  function normaliseWord(word) {
    var plain = word.toLowerCase().normalize("NFD")
      .replace(/\s+and\s+|[\p{M}\s'\u2019&]/gu, "")
      .replace(/^(\d+)(st|nd|rd|th)$/, "$1");
    return ALIASES.get(plain) || plain;
  }

  function wordsIn(text) {
    return (text.match(WORD) || []).map(normaliseWord);
  }

  // "oct" and "october", but not "junior".
  function isMonth(word) {
    return word.length >= 3 && MONTHS.some(function (month) { return month.indexOf(word) === 0; });
  }

  // A number beside a month is its day, "12 oct", or its year, "oct 2026".
  function datePart(month, number) {
    return DAY.test(number) ? [number, month] : [month, number];
  }

  // Splits a search into parts that must each be found. A part is one word, or
  // a number with the word it belongs to: "term 4", "12 oct".
  function parseQuery(text) {
    var words = wordsIn(text);
    var parts = [];
    for (var i = 0; i < words.length; i += 1) {
      var word = words[i];
      var next = words[i + 1] || "";
      if (NUMBER.test(next) && NUMBERED.indexOf(word) !== -1) parts.push([word, next]);
      else if (NUMBER.test(word) && isMonth(next)) parts.push(datePart(next, word));
      else if (NUMBER.test(next) && isMonth(word)) parts.push(datePart(word, next));
      else {
        parts.push([word]);
        continue;
      }
      i += 1;
    }
    return parts;
  }

  // Numbers must match in full; other words match from their start.
  function wordMatches(word, typed) {
    return NUMBER.test(typed) ? word === typed : word.indexOf(typed) === 0;
  }

  function startsAt(words, index, part) {
    return part.every(function (typed, offset) {
      return index + offset < words.length && wordMatches(words[index + offset], typed);
    });
  }

  function belongTogether(word, next) {
    if (DAY.test(next)) return NUMBERED.indexOf(word) !== -1 || isMonth(word);
    return DAY.test(word) && isMonth(next);
  }

  // Whether a card prints the day last here: "October 12". Pairs the words from
  // the left, so the 9 in "14 October 9:30am" isn't taken for a day in October.
  function dayComesLast(words, index) {
    var at = 0;
    while (at < index) at += belongTogether(words[at], words[at + 1]) ? 2 : 1;
    return at === index && isMonth(words[index]);
  }

  function partAt(words, index, part) {
    if (startsAt(words, index, part)) return true;
    return part.length === 2 && DAY.test(part[0]) && startsAt(words, index, [part[1], part[0]]) &&
      dayComesLast(words, index);
  }

  function hasParts(text, parts) {
    // Split at "&" and before "and" as well, so that "class b" finds "Class A and B" too.
    var fields = text.split(FIELD_BREAK).concat(text.split(/[|&]|\b(?=and\b)/i)).map(wordsIn);
    return parts.every(function (part) {
      return fields.some(function (words) {
        return words.some(function (_word, index) { return partAt(words, index, part); });
      });
    });
  }

  function textMatches(text, typed) {
    return hasParts(text, parseQuery(typed));
  }

  function isActive() {
    return units.length > 0;
  }

  function matches(card) {
    return !isActive() || hasParts(card.getAttribute("data-search-text") || "", units);
  }

  // --- Highlighting -------------------------------------------------------

  // Where the searched part of some card text starts.
  function searchedFrom(node) {
    if (node.parentElement.closest(SOURCE_LABELS)) {
      var date = SOURCE_DATE.exec(node.data);
      return date ? date.index : node.data.length;
    }
    var prefix = node.parentElement.matches(PREFIXED) && PREFIX.exec(node.data);
    return prefix ? prefix[0].length : 0;
  }

  function addRanges(node, ranges) {
    var text = node.data;
    var from = searchedFrom(node);
    var found = Array.from(text.slice(from).matchAll(WORD));
    var words = found.map(function (match) { return normaliseWord(match[0]); });
    units.forEach(function (part) {
      for (var i = 0; i < words.length; i += 1) {
        if (!partAt(words, i, part)) continue;
        var last = found[i + part.length - 1];
        var range = document.createRange();
        range.setStart(node, from + found[i].index);
        range.setEnd(node, from + last.index + last[0].length);
        ranges.push(range);
      }
    });
  }

  function highlight(list) {
    // Older browsers still search, without the highlight.
    if (!global.CSS || !CSS.highlights || typeof global.Highlight !== "function") return;
    CSS.highlights.delete(HIGHLIGHT_NAME);
    if (!isActive()) return;

    var ranges = [];
    var areas = list.querySelectorAll(
      ".notice-card:not([hidden]) .notice-body, .notice-card:not([hidden]) .skipped-info"
    );
    for (var i = 0; i < areas.length; i += 1) {
      var walker = document.createTreeWalker(areas[i], NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        if (!walker.currentNode.parentElement.closest(UNSEARCHED)) addRanges(walker.currentNode, ranges);
      }
    }
    var marks = new global.Highlight();
    ranges.forEach(function (range) { marks.add(range); });
    CSS.highlights.set(HIGHLIGHT_NAME, marks);
  }

  // --- Empty message and status line --------------------------------------

  function pillFor(tab) {
    return document.querySelector('[data-status-filter="' + tab + '"], [data-routine-status-filter="' + tab + '"]');
  }

  function tabLabel(tab) {
    var pill = pillFor(tab);
    return pill ? pill.firstChild.textContent.trim() : "";
  }

  function pageAddress(path, params) {
    return path + "?" + new URLSearchParams(params).toString();
  }

  function fillTabButtons(holder, offers) {
    holder.textContent = "";
    offers.forEach(function (offer) {
      var button = document.createElement("button");
      button.type = "button";
      button.className = "btn btn-secondary btn-sm";
      button.setAttribute("data-search-tab", offer.tab);
      button.textContent = "Show " + offer.count + " in " + tabLabel(offer.tab);
      holder.appendChild(button);
    });
  }

  function fillEmptyMessage(block, view) {
    var elsewhere = view.offers.length > 0;
    var subject = elsewhere ? view.tabPhrase : view.noun + (view.yearsFiltered ? " for your year groups" : "");
    block.querySelector("[data-search-message]").textContent = "No " + subject + " match \u201c" + query + "\u201d.";
    fillTabButtons(block.querySelector("[data-search-tabs]"), view.offers);

    var years = block.querySelector("[data-search-other-years]");
    years.hidden = elsewhere || !view.otherYears;
    if (view.otherYears) {
      years.textContent = view.otherYears.label;
      years.setAttribute("href", pageAddress(global.location.pathname, {
        all: "1", q: query, tab: view.otherYears.tab
      }));
    }

    var otherPage = block.querySelector("[data-search-other-page]");
    otherPage.hidden = elsewhere;
    var params = document.querySelector('[data-show-all-years="true"]') ? { all: "1", q: query } : { q: query };
    otherPage.setAttribute("href", pageAddress(otherPage.pathname, params));
  }

  // Runs last in every filter pass. Each pass moves the cards, which empties
  // the highlight ranges, and the wording depends on the tab.
  //   view.list          the element holding the cards
  //   view.emptyState    its "nothing to show" box
  //   view.visibleCount  cards showing now
  //   view.tab, tabPhrase, noun   "past", "past events", "events"
  //   view.offers        [{ tab, count }] for other tabs with matches
  //   view.yearsFiltered whether the year filter is on
  //   view.otherYears    { label, tab }, or null when there is nothing to offer
  function refresh(view) {
    var searching = isActive();
    highlight(view.list);

    var replaced = document.querySelectorAll("[data-hide-while-searching]");
    for (var i = 0; i < replaced.length; i += 1) replaced[i].hidden = searching;

    var block = view.emptyState && view.emptyState.querySelector("[data-search-empty]");
    if (block) {
      block.hidden = !searching;
      view.emptyState.querySelector("[data-plain-empty]").hidden = searching;
      if (searching) fillEmptyMessage(block, view);
    }

    var status = document.querySelector("[data-search-status]");
    if (!status) return;
    var word = view.visibleCount === 1 ? " match in " : " matches in ";
    status.textContent = searching ? view.visibleCount + word + tabLabel(view.tab) : "";
  }

  // --- Address and links --------------------------------------------------

  function currentTab() {
    var pill = document.querySelector(
      '[data-status-filter][aria-pressed="true"], [data-routine-status-filter][aria-pressed="true"]'
    );
    return pill ? pill.getAttribute("data-status-filter") || pill.getAttribute("data-routine-status-filter") : "";
  }

  function withSearch(url) {
    if (isActive()) {
      url.searchParams.set("q", query);
      url.searchParams.set("tab", currentTab());
    } else {
      url.searchParams.delete("q");
      url.searchParams.delete("tab");
    }
    return url;
  }

  function syncLinks() {
    var links = document.querySelectorAll("[data-search-link]");
    for (var i = 0; i < links.length; i += 1) {
      var url = withSearch(new URL(links[i].href));
      links[i].setAttribute("href", url.pathname + url.search);
    }
  }

  // Call after the search changes, or the tab changes during a search. Never
  // from a filter pass: those also run on load, before a #notice- or #routine-
  // link has been read, and this drops the hash.
  function syncAddress() {
    var url = withSearch(new URL(global.location.href));
    global.history.replaceState(global.history.state, "", url.pathname + url.search);
    syncLinks();
  }

  // --- The box ------------------------------------------------------------

  function box() {
    return document.querySelector("[data-search-box]");
  }

  function setQuery(text) {
    query = text.trim().replace(/\s+/g, " ");
    units = parseQuery(query);
  }

  function syncClearButton() {
    var button = document.querySelector(".search-clear");
    if (button) button.hidden = box().value === "";
  }

  function applyTyped() {
    global.clearTimeout(typingTimer);
    var previous = query;
    setQuery(box().value);
    syncClearButton();
    if (query === previous) return;
    onChange();
    syncAddress();
  }

  // The search is done, not paused halfway through a word or a number.
  function finishTyping() {
    applyTyped();
    // Words typed before this script loaded aren't in the address yet.
    if (isActive()) syncAddress();
    onFinish();
  }

  function clear() {
    onFinish();
    box().value = "";
    applyTyped();
    box().focus();
  }

  function handleKey(event) {
    if (event.key === "Escape" && box().value !== "") {
      event.preventDefault();
      clear();
    } else if (event.key === "Enter") {
      finishTyping();
      // Puts the on-screen keyboard away; keyboard users keep their place.
      if (global.matchMedia("(pointer: coarse)").matches) box().blur();
    }
  }

  // changed runs after each pause in typing; finished runs once the search is
  // done: on leaving the box, Enter, Escape or a clear button.
  function init(changed, finished) {
    var input = box();
    if (!input) return;
    onChange = changed;
    onFinish = finished;
    var typed = new URLSearchParams(global.location.search).get("q") || "";
    var linksToCard = /^#(notice|routine)-/.test(global.location.hash);
    // The parent may have typed something before this script loaded.
    input.value = linksToCard ? "" : (input.value || typed).slice(0, MAX_LENGTH);
    setQuery(input.value);
    syncClearButton();

    input.addEventListener("input", function () {
      syncClearButton();
      global.clearTimeout(typingTimer);
      typingTimer = global.setTimeout(applyTyped, TYPING_PAUSE_MS);
    });
    // Leaving the box applies the search at once, so a link pressed straight
    // after typing carries the words just typed.
    input.addEventListener("change", finishTyping);
    input.addEventListener("keydown", handleKey);
    document.addEventListener("click", function (event) {
      if (event.target.closest("[data-search-clear]")) clear();
    });
  }

  global.SchoolBellSearch = {
    init: init,
    isActive: isActive,
    matches: matches,
    pillFor: pillFor,
    refresh: refresh,
    syncAddress: syncAddress,
    syncLinks: syncLinks,
    textMatches: textMatches
  };
})(window);
