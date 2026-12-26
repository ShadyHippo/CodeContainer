/* screens-view picker page. Polls /spaces.json and /status.json, builds every
 * card with DOM APIs (textContent, never innerHTML) so untrusted labels, keys,
 * cwd paths and URLs from the screens daemon cannot inject markup. */
(function () {
  "use strict";

  var POLL_MS = 2000;
  var AGE_MS = 1000;
  var STORAGE_KEY = "screensViewToken";

  var els = {
    cards: document.getElementById("cards"),
    empty: document.getElementById("empty-state"),
    emptyTitle: document.getElementById("empty-title"),
    emptyDetail: document.getElementById("empty-detail"),
    banner: document.getElementById("banner"),
    badge: document.getElementById("count-badge"),
    refresh: document.getElementById("refresh-state"),
    statePath: document.getElementById("state-path"),
    modal: document.getElementById("preview-modal"),
    modalTitle: document.getElementById("modal-title"),
    modalExternal: document.getElementById("modal-external"),
    modalClose: document.getElementById("modal-close"),
    modalReload: document.getElementById("modal-reload"),
    modalNote: document.getElementById("modal-note"),
    frame: document.getElementById("preview-frame"),
    previewLoading: document.getElementById("preview-loading")
  };

  var lastSpaces = [];
  var lastSignature = null;
  var lastStatus = null;
  var lastFetchError = null;
  var authToken = "";
  var authMissing = false;
  var authRejected = false;
  var pollTimer = null;
  var pollInFlight = false;
  var pollSeq = 0;
  var previewOpen = false;
  var previewUrl = "";

  function isHttpUrl(raw) {
    if (typeof raw !== "string" || !raw.trim()) return false;
    try {
      var u = new URL(raw.trim(), window.location.origin);
      return u.protocol === "http:" || u.protocol === "https:";
    } catch (err) {
      return false;
    }
  }

  function safeUrl(raw) {
    if (!isHttpUrl(raw)) return null;
    try {
      // Preserve query and fragment (e.g. #password=... on noVNC links).
      return new URL(raw.trim(), window.location.origin).href;
    } catch (err) {
      return null;
    }
  }

  function formatAge(sinceEpoch, nowMs) {
    if (typeof sinceEpoch !== "number" || !isFinite(sinceEpoch)) return "";
    var secs = Math.max(0, Math.floor(nowMs / 1000 - sinceEpoch));
    if (secs < 5) return "just now";
    if (secs < 60) return secs + "s";
    var mins = Math.floor(secs / 60);
    if (mins < 60) {
      var remS = secs % 60;
      return remS ? mins + "m " + remS + "s" : mins + "m";
    }
    var hours = Math.floor(mins / 60);
    if (hours < 24) {
      var remM = mins % 60;
      return remM ? hours + "h " + remM + "m" : hours + "h";
    }
    var days = Math.floor(hours / 24);
    var remH = hours % 24;
    return remH ? days + "d " + remH + "h" : days + "d";
  }

  function labelFor(space) {
    if (space.label && String(space.label).trim()) return String(space.label);
    if (typeof space.n === "number") return "Screen " + space.n;
    return "Agent screen";
  }

  function displayFor(space) {
    if (space.display && String(space.display).trim()) return String(space.display);
    if (typeof space.n === "number") return ":" + (100 + space.n);
    return "";
  }

  function shortKey(key) {
    var k = key ? String(key) : "";
    if (k.length <= 14) return k;
    return k.slice(0, 7) + "…" + k.slice(-5);
  }

  /* ---- rendering ---- */

  function addMeta(list, term, value, extraClass, mono) {
    if (value === null || value === undefined || value === "") return;
    var dt = document.createElement("dt");
    dt.textContent = term;
    var dd = document.createElement("dd");
    dd.textContent = value;
    if (extraClass) dd.className = extraClass;
    if (mono === false) dd.classList.add("plain");
    list.appendChild(dt);
    list.appendChild(dd);
  }

  function buildCard(space) {
    var card = document.createElement("article");
    card.className = "card";

    var head = document.createElement("div");
    head.className = "card-head";

    var titleWrap = document.createElement("div");
    titleWrap.className = "card-title-wrap";
    var h2 = document.createElement("h2");
    h2.className = "card-title";
    h2.textContent = labelFor(space);
    titleWrap.appendChild(h2);

    var sub = document.createElement("div");
    sub.className = "card-sub";
    var disp = displayFor(space);
    if (disp) {
      var dispPill = document.createElement("span");
      dispPill.className = "pill display";
      dispPill.textContent = "display " + disp;
      dispPill.title = "X display " + disp;
      sub.appendChild(dispPill);
    }
    if (space.key) {
      var keyPill = document.createElement("span");
      keyPill.className = "pill";
      keyPill.textContent = "key " + shortKey(space.key);
      keyPill.title = "Session key: " + String(space.key);
      sub.appendChild(keyPill);
    }
    titleWrap.appendChild(sub);
    head.appendChild(titleWrap);

    var live = document.createElement("span");
    live.className = "live-dot";
    live.textContent = "live";
    head.appendChild(live);
    card.appendChild(head);

    var meta = document.createElement("dl");
    meta.className = "meta";
    if (typeof space.n === "number") addMeta(meta, "Screen", "#" + space.n);
    if (space.vnc_port !== null && space.vnc_port !== undefined) {
      addMeta(meta, "VNC port", String(space.vnc_port));
    }
    if (space.web_port !== null && space.web_port !== undefined) {
      addMeta(meta, "Web port", String(space.web_port));
    }
    if (typeof space.since === "number" && isFinite(space.since)) {
      var dt = document.createElement("dt");
      dt.textContent = "Since";
      var dd = document.createElement("dd");
      dd.className = "age";
      dd.dataset.since = String(space.since);
      dd.textContent = formatAge(space.since, Date.now());
      dd.title = new Date(space.since * 1000).toLocaleString();
      meta.appendChild(dt);
      meta.appendChild(dd);
    }
    if (space.cwd) addMeta(meta, "cwd", String(space.cwd), "cwd");
    if (meta.childNodes.length) card.appendChild(meta);

    var actions = document.createElement("div");
    actions.className = "actions";

    var url = safeUrl(space.novnc_url);
    var link = document.createElement("a");
    link.className = "btn primary";
    link.textContent = "Open screen ↗";
    if (url) {
      link.href = url;
      link.target = "_blank";
      link.rel = "noopener noreferrer";
      link.title = url;
    } else {
      link.href = "#";
      link.setAttribute("aria-disabled", "true");
      link.title = "No valid noVNC URL was published for this screen";
      link.addEventListener("click", function (ev) {
        ev.preventDefault();
      });
    }
    actions.appendChild(link);

    var previewBtn = document.createElement("button");
    previewBtn.type = "button";
    previewBtn.className = "btn ghost";
    previewBtn.textContent = "Preview";
    if (url) {
      previewBtn.title = "Embed noVNC preview in this page";
      previewBtn.addEventListener("click", function () {
        openPreview(space, url);
      });
    } else {
      previewBtn.disabled = true;
      previewBtn.setAttribute("aria-disabled", "true");
    }
    actions.appendChild(previewBtn);
    card.appendChild(actions);

    return card;
  }

  function renderCards(spaces) {
    els.cards.textContent = "";
    var frag = document.createDocumentFragment();
    spaces.forEach(function (space) {
      if (space && typeof space === "object") frag.appendChild(buildCard(space));
    });
    els.cards.appendChild(frag);
    updateAges();
  }

  function updateAges() {
    var now = Date.now();
    var nodes = els.cards.querySelectorAll(".age[data-since]");
    for (var i = 0; i < nodes.length; i++) {
      var s = parseFloat(nodes[i].dataset.since);
      if (isFinite(s)) nodes[i].textContent = formatAge(s, now);
    }
  }

  function renderEmpty(emptyKind) {
    els.cards.textContent = "";
    els.empty.hidden = false;
    if (emptyKind === "missing") {
      els.emptyTitle.textContent = "Waiting for the screens daemon";
      els.emptyDetail.textContent =
        "No screens state has been published yet. Once the screens daemon writes " +
        "spaces.json, active agent screens will appear here automatically.";
    } else if (emptyKind === "blocked") {
      els.emptyTitle.textContent = "Screens state is unavailable";
      els.emptyDetail.textContent =
        "The viewer cannot safely read the screens state directory or file, so it " +
        "is not showing anything. Check ownership and permissions of the state path.";
    } else if (emptyKind === "invalid") {
      els.emptyTitle.textContent = "Screens state is unreadable";
      els.emptyDetail.textContent =
        "The screens state file could not be parsed right now. Showing nothing " +
        "rather than stale data; this usually clears up on the next refresh.";
    } else {
      els.emptyTitle.textContent = "No agent screens are active";
      els.emptyDetail.textContent =
        "When an agent starts a screen with the desktop-mcp tools, its display shows " +
        "up here automatically. Open a card to view the session in a new tab.";
    }
  }

  function renderAuthMissing() {
    els.cards.textContent = "";
    els.empty.hidden = false;
    els.emptyTitle.textContent = "Viewer token required";
    els.emptyDetail.textContent =
      "This tab has no viewer token. Open the printed screens-view URL, including " +
      "its #token=... fragment, to view agent screens here.";
    setBanner("warn", [
      "Missing viewer token — reopen the printed screens-view link."
    ]);
    els.badge.hidden = true;
    els.refresh.textContent = "no token";
    els.refresh.className = "refresh-state warn";
    els.statePath.textContent = "";
  }

  function renderAuthRejected() {
    els.cards.textContent = "";
    els.empty.hidden = false;
    els.emptyTitle.textContent = "Viewer token not accepted";
    els.emptyDetail.textContent =
      "The token for this tab is missing, expired, or incorrect (HTTP 401). " +
      "Reopen the printed screens-view URL to continue.";
    setBanner("error", [
      "Not authenticated (HTTP 401) — reopen the printed viewer link with its token."
    ]);
    els.badge.hidden = true;
    els.refresh.textContent = "unauthorized";
    els.refresh.className = "refresh-state error";
    els.statePath.textContent = "";
  }

  function setBanner(kind, parts) {
    if (!kind) {
      els.banner.hidden = true;
      els.banner.textContent = "";
      els.banner.className = "banner";
      return;
    }
    els.banner.hidden = false;
    els.banner.className = "banner " + kind;
    els.banner.textContent = "";
    parts.forEach(function (part) {
      if (part && typeof part === "object" && part.code) {
        var code = document.createElement("code");
        code.textContent = String(part.code);
        els.banner.appendChild(code);
      } else if (part !== null && part !== undefined) {
        els.banner.appendChild(document.createTextNode(String(part)));
      }
    });
  }

  function render() {
    if (authMissing) {
      renderAuthMissing();
      return;
    }
    if (authRejected) {
      renderAuthRejected();
      return;
    }

    var status = lastStatus || {};
    els.statePath.textContent = status.state_dir ? "state: " + status.state_dir : "";

    if (lastFetchError) {
      setBanner("error", ["Cannot reach the screens viewer server. Retrying…"]);
      els.refresh.textContent = "offline";
      els.refresh.className = "refresh-state error";
      // Keep whatever cards were last shown; do not wipe them on a blip.
      return;
    }

    var spaces = Array.isArray(lastSpaces) ? lastSpaces : [];
    var signature = JSON.stringify(spaces);
    if (signature !== lastSignature) {
      lastSignature = signature;
      if (spaces.length > 0) {
        els.empty.hidden = true;
        renderCards(spaces);
      }
    }

    var reason = status.reason;
    var missingReasons = [
      "missing_state_dir",
      "missing_file"
    ];
    var blockedReasons = [
      "unsafe_state_dir",
      "unsafe_spaces_file",
      "state_dir_not_dir",
      "state_dir_unreadable",
      "file_unreadable"
    ];

    if (spaces.length === 0) {
      if (missingReasons.indexOf(reason) !== -1) {
        renderEmpty("missing");
        var what = reason === "missing_state_dir"
          ? "Screens state directory "
          : "Screens state file ";
        var where = reason === "missing_state_dir"
          ? (status.state_dir || "")
          : (status.spaces_file || status.state_dir || "");
        setBanner("warn", [
          what,
          { code: where },
          " is not present yet — the screens daemon has not published any screens."
        ]);
      } else if (blockedReasons.indexOf(reason) !== -1) {
        renderEmpty("blocked");
        setBanner("warn", [
          status.error
            ? "Screens state is unavailable: " + status.error + "."
            : "Screens state is unavailable or untrusted."
        ]);
      } else if (reason === "invalid_json" || reason === "empty_file") {
        renderEmpty("invalid");
        setBanner("warn", [
          "Screens state file ",
          { code: status.spaces_file || "" },
          " could not be read" +
            (status.error ? ": " + status.error : " (empty or mid-write).") +
            " Retrying every 2s."
        ]);
      } else {
        renderEmpty("empty");
        setBanner("", null);
      }
      els.badge.hidden = true;
    } else {
      els.empty.hidden = true;
      els.badge.hidden = false;
      els.badge.textContent = spaces.length + " live";
      setBanner("", null);
    }

    els.refresh.textContent = "updated " + new Date().toLocaleTimeString();
    els.refresh.className = "refresh-state ok";
  }

  /* ---- preview modal ---- */

  function openPreview(space, url) {
    previewOpen = true;
    previewUrl = url;
    els.modalTitle.textContent = labelFor(space) + " · " + (displayFor(space) || "screen");
    els.modalExternal.href = url;
    els.frame.src = url;
    els.previewLoading.hidden = false;
    els.previewLoading.textContent = "Connecting to noVNC…";
    els.modal.hidden = false;
    document.body.classList.add("modal-open");
    els.modalClose.focus();
  }

  function closePreview() {
    previewOpen = false;
    previewUrl = "";
    els.modal.hidden = true;
    els.frame.src = "about:blank";
    document.body.classList.remove("modal-open");
  }

  els.frame.addEventListener("load", function () {
    var src = els.frame.getAttribute("src") || "";
    if (src && src !== "about:blank") els.previewLoading.hidden = true;
  });

  els.modal.addEventListener("click", function (ev) {
    var target = ev.target;
    if (target && target.getAttribute && target.getAttribute("data-close") === "1") {
      closePreview();
    }
  });

  els.modalReload.addEventListener("click", function () {
    if (!previewUrl) return;
    els.previewLoading.hidden = false;
    els.previewLoading.textContent = "Reloading noVNC…";
    els.frame.src = previewUrl;
  });

  document.addEventListener("keydown", function (ev) {
    if (ev.key === "Escape" && previewOpen) closePreview();
  });

  /* ---- polling ---- */

  function fetchJson(url) {
    return fetch(url, {
      cache: "no-store",
      credentials: "omit",
      headers: {
        Accept: "application/json",
        Authorization: "Bearer " + authToken
      }
    }).then(function (res) {
      if (res.status === 401) {
        var err = new Error("HTTP 401");
        err.status = 401;
        throw err;
      }
      if (!res.ok) throw new Error("HTTP " + res.status);
      return res.json();
    });
  }

  function handleAuthRejected() {
    authRejected = true;
    authToken = "";
    lastSpaces = [];
    lastSignature = null;
    lastStatus = {};
    lastFetchError = null;
    try {
      window.sessionStorage.removeItem(STORAGE_KEY);
    } catch (err) {
      // sessionStorage may be unavailable; keep the token in memory only.
    }
    render();
  }

  function schedulePoll(delay) {
    if (pollTimer !== null) return;
    pollTimer = window.setTimeout(function () {
      pollTimer = null;
      poll();
    }, delay);
  }

  function poll() {
    if (pollInFlight || authRejected || authMissing || !authToken) return;
    if (pollTimer !== null) {
      window.clearTimeout(pollTimer);
      pollTimer = null;
    }
    pollInFlight = true;
    var seq = ++pollSeq;
    Promise.all([fetchJson("/spaces.json"), fetchJson("/status.json")])
      .then(
        function (results) {
          if (seq !== pollSeq) return;
          var spaces = results[0];
          var status = results[1];
          lastSpaces = Array.isArray(spaces) ? spaces : [];
          lastStatus = status && typeof status === "object" && !Array.isArray(status) ? status : {};
          lastFetchError = null;
          render();
        },
        function (err) {
          if (seq !== pollSeq) return;
          if (err && err.status === 401) {
            handleAuthRejected();
            return;
          }
          lastFetchError = err || new Error("network error");
          render();
        }
      )
      .then(
        function () {
          if (seq !== pollSeq) return;
          pollInFlight = false;
          if (!authRejected && !authMissing && authToken) schedulePoll(POLL_MS);
        },
        function () {
          if (seq !== pollSeq) return;
          pollInFlight = false;
          if (!authRejected && !authMissing && authToken) schedulePoll(POLL_MS);
        }
      );
  }

  function captureToken() {
    var fromHash = "";
    if (window.location.hash && window.location.hash.length > 1) {
      try {
        var params = new URLSearchParams(window.location.hash.slice(1));
        fromHash = params.get("token") || "";
      } catch (err) {
        fromHash = "";
      }
    }

    var stored = "";
    try {
      stored = window.sessionStorage.getItem(STORAGE_KEY) || "";
    } catch (err) {
      stored = "";
    }

    if (fromHash) {
      authToken = fromHash;
      try {
        window.sessionStorage.setItem(STORAGE_KEY, authToken);
      } catch (err) {
        // Keep the token in memory for this page load.
      }
    } else if (stored) {
      authToken = stored;
    }

    if (window.location.hash) {
      try {
        window.history.replaceState(
          null,
          "",
          window.location.pathname + window.location.search
        );
      } catch (err) {
        window.location.hash = "";
      }
    }

    authMissing = !authToken;
    authRejected = false;
  }

  window.setInterval(updateAges, AGE_MS);
  document.addEventListener("visibilitychange", function () {
    if (!document.hidden) poll();
  });

  captureToken();
  if (authMissing) {
    render();
  } else {
    poll();
  }
})();
