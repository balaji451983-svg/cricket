/* BATZILO — context-aware Back + global Home navigation.
   Back remembers the actual page the user came from (history stack in
   sessionStorage); direct URL access falls back to the configured parent
   section; Home always goes to the role dashboard (Admin/Super Admin ->
   index.html#dashboard, Agent -> live-support/agent-dashboard.html).
   Unsaved form changes ask for confirmation before leaving. Search /
   filter / scroll state of the previous list page is restored on Back.
   No logout, no chat-session termination: navigation only.
   Pure logic is exported for Node tests; browser init is guarded. */
(function (root) {
  "use strict";
  var STACK_KEY = "batzilo-nav-stack-v1";
  var RESTORE_KEY = "batzilo-nav-restore-v1";
  var MAX_STACK = 50;

  /* ---------- pure logic (Node-testable) ---------- */
  // Logical root-relative path, e.g. "pages/team.html", "index.html",
  // "live-support/live-chat.html" — works under any served sub-path.
  function logicalPath(pathname) {
    var p = String(pathname || "").split("?")[0].split("#")[0];
    var i = p.lastIndexOf("/pages/");
    if (i > -1) return "pages/" + p.slice(i + 7);
    i = p.lastIndexOf("/live-support/");
    if (i > -1) return "live-support/" + p.slice(i + 14);
    var base = p.split("/").pop();
    return base || "index.html";
  }
  function entryKey(url) { // url = logical path + search + hash
    return String(url || "");
  }
  function currentEntry(pathname, search, hash) {
    return logicalPath(pathname) + (search || "") + (hash || "");
  }
  // Configured parent for direct-access fallback (never a universal Back).
  function parentFor(url) {
    var path = String(url || "").split("?")[0].split("#")[0];
    var q = {};
    String(url || "").split("?")[1] && String(url).split("?")[1].split("#")[0].split("&").forEach(function (kv) {
      var a = kv.split("="); q[decodeURIComponent(a[0])] = decodeURIComponent(a[1] || "");
    });
    var hash = (String(url || "").split("#")[1] || "");
    if (path === "index.html") return hash && hash !== "dashboard" ? "index.html#dashboard" : null;
    if (path === "login.html") return "index.html#dashboard";
    var P = {
      "pages/team.html": "index.html#teams",
      "pages/user.html": "index.html#users",
      "pages/appeal.html": "index.html#appeals",
      "pages/suspension.html": "index.html#suspensions",
      "pages/warning.html": "index.html#warnings",
      "pages/restriction.html": "index.html#restrictions",
      "pages/chat.html": "index.html#support",
      "pages/ticket.html": "index.html#support",
      "pages/admin.html": "index.html#admins",
      "pages/settings.html": "index.html#settings",
      "pages/analytics.html": "index.html#dashboard",
      "pages/match.html": "index.html#dashboard",
      "pages/system-health.html": "index.html#dashboard",
      "pages/database.html": "pages/system-health.html?tab=overview",
      "pages/api.html": "pages/system-health.html?tab=overview",
      "pages/backend.html": "pages/system-health.html?tab=overview",
      "pages/auth-sessions.html": "pages/system-health.html?tab=overview",
      "live-support/agent-dashboard.html": "live-support/index.html",
      "live-support/live-chat.html": "live-support/agent-dashboard.html",
      "live-support/ticket-detail.html": "live-support/agent-dashboard.html",
      "live-support/detail-pages.html": "live-support/agent-dashboard.html",
      "live-support/user-support.html": "live-support/index.html",
      "live-support/index.html": "index.html#support"
    };
    if (path === "pages/review.html")
      return q.type === "submission" ? "index.html#submissions"
           : q.type === "appeal" ? "index.html#appeals" : "index.html#reports";
    if (path === "pages/preview.html")
      return q.type === "team" ? "index.html#teams"
           : q.type === "user" ? "index.html#users" : "index.html#dashboard";
    if (path === "pages/system-health.html" && q.tab && q.tab !== "overview")
      return "pages/system-health.html?tab=overview";
    return P[path] || "index.html#dashboard";
  }
  function homeFor(role, url) {
    var r = String(role || "").toLowerCase();
    if (r.indexOf("agent") > -1) return "live-support/agent-dashboard.html";
    return "index.html#dashboard"; // Admin + Super Admin (same panel here)
  }
  // Record a visit. Refresh (top==current) keeps stack; browser-Back
  // arrival (second-top==current) pops; otherwise push (deduped, capped).
  function recordVisit(stack, url) {
    var s = (stack || []).slice();
    if (s.length && entryKey(s[s.length - 1].url) === entryKey(url)) return s;
    if (s.length > 1 && entryKey(s[s.length - 2].url) === entryKey(url)) { s.pop(); return s; }
    s.push({ url: url });
    if (s.length > MAX_STACK) s = s.slice(s.length - MAX_STACK);
    return s;
  }
  // Where Back goes + the stack after going there.
  function backTarget(stack, url, role) {
    var s = (stack || []).slice();
    // drop entries equal to current (shouldn't happen, but stay loop-safe)
    while (s.length && entryKey(s[s.length - 1].url) === entryKey(url)) s.pop();
    if (s.length) return { url: s[s.length - 1].url, stack: s, via: "history" };
    var parent = parentFor(url);
    if (parent && entryKey(parent) !== entryKey(url))
      return { url: parent, stack: [{ url: parent }], via: "parent" };
    var home = homeFor(role, url);
    if (entryKey(home) !== entryKey(url))
      return { url: home, stack: [{ url: home }], via: "home" };
    return { url: null, stack: s, via: "none" }; // already home: Back disabled
  }
  var api = { logicalPath: logicalPath, currentEntry: currentEntry, parentFor: parentFor,
              homeFor: homeFor, recordVisit: recordVisit, backTarget: backTarget,
              STACK_KEY: STACK_KEY };
  if (typeof module !== "undefined" && module.exports) { module.exports = api; return; }
  root.BZNav = api;

  /* ---------- browser layer ---------- */
  function loadStack() {
    try { var s = JSON.parse(sessionStorage.getItem(STACK_KEY)); return Array.isArray(s) ? s : []; }
    catch (e) { return []; }
  }
  function saveStack(s) { try { sessionStorage.setItem(STACK_KEY, JSON.stringify(s)); } catch (e) {} }
  function here() { return currentEntry(location.pathname, location.search, location.hash); }
  function prefix() {
    var p = logicalPath(location.pathname);
    return (p.indexOf("pages/") === 0 || p.indexOf("live-support/") === 0) ? "../" : "";
  }
  function role() {
    try {
      var sel = document.getElementById("roleSelect");
      if (sel && sel.value) return sel.value;
      var s = JSON.parse(sessionStorage.getItem("batzilo-admin-session") || "null");
      if (s && s.role) return s.role;
      return localStorage.getItem("batzilo-role") || "Super Admin";
    } catch (e) { return "Super Admin"; }
  }
  var stack = recordVisit(loadStack(), here());
  saveStack(stack);

  /* unsaved-changes tracking (search/filters/theme/role are not edits) */
  var dirty = false;
  function isEditField(el) {
    if (!el || !/^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName)) return false;
    if (el.type === "search" || el.id === "globalSearch" || el.id === "roleSelect") return false;
    if (el.hasAttribute("data-filter") || el.closest && el.closest("[data-bz-nav]")) return false;
    return true;
  }
  document.addEventListener("input", function (e) { if (isEditField(e.target)) dirty = true; }, true);
  document.addEventListener("change", function (e) { if (isEditField(e.target)) dirty = true; }, true);
  document.addEventListener("submit", function () { dirty = false; }, true);
  document.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("button");
    if (b && /^(save|submit|apply|send|add note|update)/i.test((b.textContent || "").trim()))
      setTimeout(function () { dirty = false; }, 0);
  }, true);
  function confirmLeave() {
    return !dirty || window.confirm("You have unsaved changes on this page. Leave without saving?");
  }
  window.addEventListener("beforeunload", function (e) {
    snapshotUI();
    if (dirty) { e.preventDefault(); e.returnValue = ""; }
  });

  /* preserve search / filters / scroll of the page being left */
  function snapshotUI() {
    try {
      var ui = { scrollY: window.scrollY || 0, filters: {} };
      var gs = document.getElementById("globalSearch");
      if (gs) ui.search = gs.value;
      document.querySelectorAll("[data-filter]").forEach(function (el) {
        ui.filters[el.getAttribute("data-filter")] = el.value;
      });
      var s = loadStack();
      if (s.length && entryKey(s[s.length - 1].url) === entryKey(here())) {
        s[s.length - 1].ui = ui; saveStack(s); stack = s;
      }
    } catch (e) {}
  }
  function restoreUI() {
    try {
      if (sessionStorage.getItem(RESTORE_KEY) !== here()) return;
      sessionStorage.removeItem(RESTORE_KEY);
      var s = loadStack(), top = s[s.length - 1];
      if (!top || !top.ui) return;
      var apply = function () {
        var gs = document.getElementById("globalSearch");
        if (gs && top.ui.search != null && gs.value !== top.ui.search) {
          gs.value = top.ui.search;
          gs.dispatchEvent(new Event("input", { bubbles: true }));
        }
        document.querySelectorAll("[data-filter]").forEach(function (el) {
          var v = top.ui.filters && top.ui.filters[el.getAttribute("data-filter")];
          if (v != null && el.value !== v) {
            el.value = v; el.dispatchEvent(new Event("change", { bubbles: true }));
          }
        });
        if (top.ui.scrollY) window.scrollTo(0, top.ui.scrollY);
      };
      apply(); setTimeout(apply, 350); // after section re-render
    } catch (e) {}
  }

  function goBack() {
    if (!confirmLeave()) return;
    snapshotUI();
    var t = backTarget(loadStack(), here(), role());
    if (!t.url) return;
    saveStack(t.stack);
    try { sessionStorage.setItem(RESTORE_KEY, t.url); } catch (e) {}
    dirty = false;
    location.href = prefix() + t.url;
  }
  function goHome() {
    var home = homeFor(role(), here());
    if (entryKey(home) === entryKey(here())) { window.scrollTo({ top: 0, behavior: "smooth" }); return; }
    if (!confirmLeave()) return;
    snapshotUI();
    saveStack([{ url: home }]); // fresh stack: no Back loop into detail pages
    dirty = false;
    location.href = prefix() + home;
  }
  api.back = goBack; api.home = goHome;
  api.stack = function () { return loadStack(); };

  /* record in-page navigation: dashboard sections (hash) + health tabs */
  function recordHere() {
    var before = loadStack();
    var after = recordVisit(before, here());
    saveStack(after); stack = after;
    refreshButtons();
  }
  window.addEventListener("hashchange", function () { setTimeout(recordHere, 0); });
  document.addEventListener("click", function (e) {
    var t = e.target;
    if (t.closest && (t.closest(".nav-item[data-id]") || t.closest("[data-sys-tab]") ||
        t.closest("[data-section]")))
      setTimeout(recordHere, 60);
    /* snapshot + unsaved guard for ordinary internal links */
    var a = t.closest && t.closest("a[href]");
    if (a && !a.closest("[data-bz-nav]")) {
      var href = a.getAttribute("href") || "";
      if (href && href[0] !== "#" && !/^(https?:|mailto:|tel:|javascript:)/i.test(href) &&
          a.target !== "_blank") {
        snapshotUI();
        if (!confirmLeave()) { e.preventDefault(); e.stopPropagation(); }
        else dirty = false;
      }
    }
  }, true);

  /* ---------- buttons (consistent with existing design) ---------- */
  var CSS = ".bz-nav-btns{display:inline-flex;gap:8px;align-items:center;flex:none}" +
    ".bz-nav-btn{display:inline-flex;align-items:center;gap:6px;min-height:40px;padding:8px 16px;" +
    "border-radius:999px;border:1px solid var(--line,#dbe4f0);background:rgba(255,255,255,.75);" +
    "color:inherit;font:inherit;font-weight:700;cursor:pointer;white-space:nowrap}" +
    ".bz-nav-btn:hover{transform:translateY(-1px);box-shadow:0 6px 16px -8px rgba(37,99,235,.45)}" +
    ".bz-nav-btn:disabled{opacity:.45;cursor:not-allowed;transform:none;box-shadow:none}" +
    ".bz-nav-btn.home{background:linear-gradient(135deg,#1f7fe0,#1299d6);border-color:transparent;color:#fff}" +
    "html[data-theme=dark] .bz-nav-btn{background:rgba(255,255,255,.08);border-color:rgba(255,255,255,.18)}" +
    "html[data-theme=dark] .bz-nav-btn.home{background:linear-gradient(135deg,#1f7fe0,#1299d6)}" +
    "@media(max-width:680px){.bz-nav-btn{min-height:44px;padding:8px 12px}}";
  function makeButtons() {
    var wrap = document.createElement("span");
    wrap.className = "bz-nav-btns"; wrap.setAttribute("data-bz-nav", "1");
    wrap.innerHTML =
      '<button type="button" class="bz-nav-btn" id="bzBackBtn" aria-label="Back to previous page">← Back</button>' +
      '<button type="button" class="bz-nav-btn home" id="bzHomeBtn" aria-label="Home dashboard">⌂ Home</button>';
    wrap.querySelector("#bzBackBtn").addEventListener("click", goBack);
    wrap.querySelector("#bzHomeBtn").addEventListener("click", goHome);
    return wrap;
  }
  function refreshButtons() {
    var b = document.getElementById("bzBackBtn");
    if (!b) return;
    var t = backTarget(loadStack(), here(), role());
    b.disabled = !t.url;
    b.title = t.url ? "Back to previous page" : "No previous page";
  }
  function inject() {
    if (document.getElementById("bzBackBtn")) { refreshButtons(); return true; }
    if (!document.body) return false;
    if (!document.getElementById("bzNavCss")) {
      var st = document.createElement("style"); st.id = "bzNavCss"; st.textContent = CSS;
      document.head.appendChild(st);
    }
    var old = document.getElementById("backBtn"); // separate pages shell
    var host = document.querySelector(".topbar") || document.querySelector("header");
    if (old && old.parentNode) {
      old.parentNode.replaceChild(makeButtons(), old);
    } else if (host) {
      var menu = host.querySelector("#menuBtn,#collapseBtn");
      if (menu && menu.nextSibling) host.insertBefore(makeButtons(), menu.nextSibling);
      else host.insertBefore(makeButtons(), host.firstChild);
    } else {
      var box = document.querySelector(".box, main, .wrap");
      if (!box) return false;
      var bar = document.createElement("div");
      bar.style.cssText = "display:flex;gap:8px;margin-bottom:14px";
      bar.appendChild(makeButtons());
      box.insertBefore(bar, box.firstChild);
    }
    refreshButtons();
    return true;
  }
  function init() {
    inject(); restoreUI();
    if (window.MutationObserver && document.body) {
      var queued = false;
      new MutationObserver(function () {
        if (document.getElementById("bzBackBtn") || queued) return;
        queued = true;
        requestAnimationFrame(function () { queued = false; inject(); });
      }).observe(document.body, { childList: true, subtree: true });
    }
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init);
  else init();
})(typeof window !== "undefined" ? window : this);
