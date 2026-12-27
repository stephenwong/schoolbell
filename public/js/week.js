(function () {
  "use strict";

  // Print and Copy as text on This week (BL-036). The server writes the text.

  var COPIED = "Copied. You can now paste it into a message.";
  var REFUSED = "Your browser didn't copy it. The text is selected below, so you can copy it yourself.";

  var share = document.querySelector("[data-week-share]");
  if (!share) return;
  var status = share.querySelector("[data-week-copy-status]");
  var box = share.querySelector("[data-week-text]");

  function copy() {
    // Emptied first, so that a second copy is read out too.
    status.textContent = "";
    // Browsers only offer the clipboard on a secure address.
    var copying = navigator.clipboard ? navigator.clipboard.writeText(box.value) : Promise.reject(new Error("none"));
    copying.then(function () {
      box.hidden = true;
      status.textContent = COPIED;
    }, function () {
      box.hidden = false;
      status.textContent = REFUSED;
      box.focus();
      box.select();
    });
  }

  share.querySelector("[data-week-print]").addEventListener("click", function () { window.print(); });
  share.querySelector("[data-week-copy]").addEventListener("click", copy);
  share.hidden = false;
})();
