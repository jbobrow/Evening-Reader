/*
 * "Save to Evening Reader", in Safari on the phone: the half that runs in the page.
 *
 * Safari runs a share extension's preprocessing script in the page being shared, before
 * the extension itself sees anything, and hands the extension whatever the script
 * answers with. That is the one moment the phone's share sheet can read the page as the
 * reader has it open — signed in, past the paywall — so the article is read out here,
 * with the app's own scripts, the way the browser extension on the Mac does it
 * (Extension/web/background.js). The extension stores what comes back; the app never has
 * to fetch the page, signed out, later.
 *
 * This file is not the script Safari runs. `build.sh`, beside it, makes that one, by
 * wrapping the app's `extract.js`, `defuddle.js` and `defuddle-run.js` in the three
 * functions used below and putting this after them, all inside one function whose
 * return value is the `ExtensionPreprocessingJS` object Safari looks for.
 *
 *     readPrimary()          the app's own reading of the page, as JSON
 *     loadDefuddle()         the Defuddle library
 *     readSecond(Defuddle)   Defuddle's reading, as JSON, with the Markdown
 */

function decode(json) {
  try { return typeof json === "string" ? JSON.parse(json) : null; } catch (e) { return null; }
}

// `ArticleExtractor.merged`: the app's own reading, with Defuddle's Markdown and any
// detail the first pass missed; Defuddle's reading when the first pass came back empty.
function merged(primary, other) {
  if (primary && primary.ok) {
    if (!other) return primary;
    var out = {};
    for (var key in primary) out[key] = primary[key];
    out.markdown = other.markdown;
    ["title", "byline", "site", "published", "excerpt", "leadImage"].forEach(function (k) {
      if (!out[k]) out[k] = other[k];
    });
    return out;
  }
  return other && other.ok ? other : null;
}

// Most publishers only put a picture in as it scrolls into view, so the page is read
// down once, as `ArticleExtractor` does — and then put back where the reader had it.
// Bounded, so a page that grows as it is scrolled can't hold the save up.
function wakeLazyContent() {
  var images = function () { return document.querySelectorAll('img[loading="lazy"]'); };
  var eager = function () { images().forEach(function (i) { i.loading = "eager"; }); };
  var pause = function (ms) { return new Promise(function (r) { setTimeout(r, ms); }); };
  var x = window.scrollX, y = window.scrollY;
  var step = Math.max(window.innerHeight * 0.8, 400);
  var started = Date.now();
  eager();
  var down = function (top) {
    if (top >= document.documentElement.scrollHeight || Date.now() - started > 3500) {
      return Promise.resolve();
    }
    window.scrollTo({ left: x, top: top, behavior: "instant" });
    return pause(70).then(function () { return down(top + step); });
  };
  return down(0).then(function () {
    eager();
    window.scrollTo({ left: x, top: y, behavior: "instant" });
    return pause(250);
  });
}

// The scripts were written for a page loaded only to be read, and they take hidden text
// out of it. This page is the reader's, still open in Safari, so every node they take
// out of it is noted, with where it was, and put back afterwards. Nodes taken out of a
// copy of the page are the scripts' own business.
function watchRemovals() {
  var removed = [];
  var live = function (node) { return node && node.isConnected && node.ownerDocument === document; };
  var removeChild = Node.prototype.removeChild;
  var remove = Element.prototype.remove;
  Node.prototype.removeChild = function (child) {
    if (live(child)) removed.push([this, child, child.nextSibling]);
    return removeChild.call(this, child);
  };
  Element.prototype.remove = function () {
    if (live(this) && this.parentNode) removed.push([this.parentNode, this, this.nextSibling]);
    return remove.call(this);
  };
  return function putBack() {
    Node.prototype.removeChild = removeChild;
    Element.prototype.remove = remove;
    // Last out, first back: each node's neighbour is back in place by the time it is.
    for (var i = removed.length - 1; i >= 0; i--) {
      var parent = removed[i][0], child = removed[i][1], next = removed[i][2];
      if (child.isConnected) continue;
      try { parent.insertBefore(child, next && next.parentNode === parent ? next : null); } catch (e) {}
    }
    // The marks `extract.js` leaves on what it found hidden.
    document.querySelectorAll("[data-ag-unseen]").forEach(function (el) {
      el.removeAttribute("data-ag-unseen");
    });
    // What it keeps of a post on X for the Defuddle pass.
    try { delete window.__agPostOnX; } catch (e) {}
  };
}

// The article, or null when neither pass could make sense of the page. One try: the
// page has been open in front of the reader, so there is no slow first render to wait
// out, as there is for a page the app has only just loaded.
function read() {
  var putBack = watchRemovals();
  var primary = null, second = null;
  try {
    try { primary = decode(readPrimary()); } catch (e) {}
    try { second = decode(readSecond(loadDefuddle())); } catch (e) {}
  } finally {
    putBack();
  }
  var result = merged(primary, second);
  if (!result || !result.html) return null;
  // Only what a saved article keeps, and only as text and numbers: Safari carries the
  // answer to the extension as a property list, which has no way to say "nothing".
  return {
    title: String(result.title || ""),
    byline: String(result.byline || ""),
    site: String(result.site || ""),
    published: String(result.published || ""),
    excerpt: String(result.excerpt || ""),
    wordCount: Number(result.wordCount) || 0,
    minutes: Number(result.minutes) || 0,
    html: String(result.html),
    markdown: String(result.markdown || "")
  };
}

// A PDF open in Safari has no article to read out of it: it is the document. Safari
// would hand an extension without this script the file itself, and with it hands over
// only what the script answers, so the script fetches the file — from here, where the
// reader's sign-in applies, and normally straight out of Safari's cache — and answers
// with its bytes, as text. Past a size the share extension could not hold in memory it
// answers without them, and the app downloads the PDF from its address instead.
var PDF_LIMIT = 12 * 1024 * 1024;

function readPDF() {
  return fetch(document.URL, { credentials: "include", cache: "force-cache" })
    .then(function (response) { return response.ok ? response.blob() : null; })
    .then(function (blob) {
      if (!blob || !blob.size || blob.size > PDF_LIMIT) return null;
      return new Promise(function (resolve) {
        var reader = new FileReader();
        reader.onload = function () { resolve(String(reader.result).split(",")[1] || null); };
        reader.onerror = function () { resolve(null); };
        reader.readAsDataURL(blob);
      });
    })
    .catch(function () { return null; });
}

// Safari waits about two seconds for an answer (measured on iOS 27; it is written down
// nowhere), then tells the extension there was none: no article, and no address either,
// which leaves it with nothing to save. Reading a long page takes longer than that, and
// so does fetching a PDF. But Safari runs this script afresh each time the extension
// asks, and what one run leaves on the window the next one finds.
//
// So the reading is started once and goes on by itself, and each time it is asked for,
// the answer is whatever there is by then: the article, or the page's address and the
// word that it is still being read, on which the extension asks again
// (`ShareViewController.scriptAnswer`). Whatever becomes of the reading, the extension
// has the address, and can save that.
var ANSWER_BY = 1000;     // when to answer without the reading
var HEARD_UNTIL = 1700;   // when an answer can no longer be counted on to be heard
var FORGET_AFTER = 30000; // when a reading nobody collected is no longer the page's

// Resolves to `{ capture }`, `{ pdf }` or, when neither came of it, `{}`. Never fails.
function startReading() {
  return new Promise(function (resolve) {
    if (document.contentType === "application/pdf") {
      setTimeout(function () { resolve({}); }, 20000);
      readPDF().then(function (pdf) { resolve(pdf ? { pdf: pdf } : {}); });
      return;
    }
    var finish = function () {
      var capture = null;
      try { capture = read(); } catch (e) {}
      resolve(capture ? { capture: capture } : {});
    };
    setTimeout(function () { resolve({}); }, 9000);
    try {
      wakeLazyContent().then(finish, finish);
    } catch (e) {
      finish();
    }
  });
}

return {
  run: function (request) {
    var asked = Date.now();
    var answered = false;
    var answer = function (found) {
      if (answered) return;
      answered = true;
      var page = { url: String(document.URL || ""), title: String(document.title || "") };
      for (var key in found) page[key] = found[key];
      request.completionFunction(page);
    };

    var reading = window.__agReading;
    if (!reading || reading.url !== document.URL || asked - reading.started > FORGET_AFTER) {
      reading = window.__agReading = { url: document.URL, started: asked };
      reading.done = startReading();
    }
    // The time, so that the extension can tell a new answer from the last one repeated.
    setTimeout(function () { answer({ waiting: asked }); }, ANSWER_BY);
    reading.done.then(function (found) {
      // Heard, and so finished with: shared again, the page is read again. The reading
      // itself holds everything up while it runs, so it can end too late for whoever
      // asked first, and is then kept for the next time of asking.
      if (!answered && Date.now() - asked < HEARD_UNTIL && window.__agReading === reading) {
        delete window.__agReading;
      }
      answer(found);
    });
  },
  finalize: function () {}
};
