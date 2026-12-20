/* MICS landing: AR/EN toggle + the travelling app window.
   The window is fixed and interpolates between per-section poses as you
   scroll, cross-fading its screen to match the section. It only runs on
   wide screens without prefers-reduced-motion; everywhere else each
   section shows its own inline screenshot (see styles.css). */
(function () {
  "use strict";

  /* ---------- language ---------- */
  var lang = new URLSearchParams(location.search).get("lang")
    || localStorage.getItem("mics-lang") || "ar";
  if (lang !== "en") lang = "ar";

  function applyLang(next) {
    lang = next;
    document.documentElement.lang = lang;
    document.documentElement.dir = lang === "ar" ? "rtl" : "ltr";
    document.querySelectorAll("[data-ar]").forEach(function (el) {
      var text = el.getAttribute("data-" + lang);
      if (text) el.textContent = text;
    });
    document.title = lang === "ar"
      ? "MICS — ماشين إنتل للأمن السيبراني"
      : "MICS — Machine Intel Cyber Security";
    document.getElementById("langToggle").textContent = lang === "ar" ? "EN" : "عربي";
    localStorage.setItem("mics-lang", lang);
  }
  document.getElementById("langToggle").addEventListener("click", function () {
    applyLang(lang === "ar" ? "en" : "ar");
  });
  applyLang(lang);

  /* ---------- travelling window ---------- */
  var sections = Array.prototype.slice.call(document.querySelectorAll(".poster[data-screen]"));
  var win = document.getElementById("appWindow");
  var title = document.getElementById("windowTitle");
  var screens = {};
  document.querySelectorAll(".window-screen img").forEach(function (img) {
    screens[img.getAttribute("data-screen")] = img;
  });
  var titles = {
    dashboard: "MICS — Dashboard", network: "MICS — Network",
    scanner: "MICS — Scanner", radar: "MICS — Attack Radar",
    guard: "MICS — Process Guard", mind: "MICS — Intel",
    download: "MICS — Dark"
  };

  var dotsNav = document.getElementById("dots");
  var dots = sections.map(function (section) {
    var b = document.createElement("button");
    b.type = "button";
    b.setAttribute("aria-label", section.id);
    b.addEventListener("click", function () {
      section.scrollIntoView({ behavior: "smooth" });
    });
    dotsNav.appendChild(b);
    return b;
  });

  var motionOK = window.matchMedia("(min-width: 901px)");
  var reduced = window.matchMedia("(prefers-reduced-motion: reduce)");

  function pose(section, index) {
    /* Text sits at inline-start on odd sections; the window takes the
       other half. Physical side flips with direction so AR and EN mirror. */
    var rtl = document.documentElement.dir === "rtl";
    var startSide = section.getAttribute("data-side") === "start";
    var windowOnLeft = rtl ? startSide : !startSide;
    return {
      x: (windowOnLeft ? -1 : 1) * Math.min(window.innerWidth * 0.225, 380),
      rotY: (windowOnLeft ? 1 : -1) * 13,
      rotZ: (index % 2 === 0 ? -1 : 1) * 2.2,
      scale: index === 0 || index === sections.length - 1 ? 1.04 : 0.97
    };
  }

  function lerp(a, b, t) { return a + (b - a) * t; }
  function ease(t) { return t * t * (3 - 2 * t); }

  var activeScreen = null;
  function setScreen(name, index) {
    if (name === activeScreen) return;
    activeScreen = name;
    Object.keys(screens).forEach(function (key) {
      screens[key].classList.toggle("active", key === name);
    });
    title.textContent = titles[name] || "MICS";
    dots.forEach(function (d, i) { d.classList.toggle("active", i === index); });
  }

  var ticking = false;
  function update() {
    ticking = false;
    if (!document.body.classList.contains("motion")) return;
    var mid = window.innerHeight / 2;
    var current = 0;
    var progress = 0;
    for (var i = 0; i < sections.length; i++) {
      var r = sections[i].getBoundingClientRect();
      if (r.top <= mid && r.bottom > mid) {
        current = i;
        progress = (mid - r.top) / r.height; /* 0..1 through the section */
        break;
      }
      if (r.top > mid) { current = Math.max(0, i - 1); progress = 1; break; }
      current = i; progress = 1;
    }
    var from = pose(sections[current], current);
    var next = Math.min(current + 1, sections.length - 1);
    var to = pose(sections[next], next);
    /* Travel during the last 45% of the section, rest in place before. */
    var t = ease(Math.max(0, (progress - 0.4) / 0.6));
    var x = lerp(from.x, to.x, t);
    var rotY = lerp(from.rotY, to.rotY, t) + Math.sin(t * Math.PI) * (to.x > from.x ? -9 : 9);
    var rotZ = lerp(from.rotZ, to.rotZ, t);
    var scale = lerp(from.scale, to.scale, t);
    var lift = Math.sin(t * Math.PI) * -26;
    /* Fade the window away once the download section is behind us. */
    var last = sections[sections.length - 1].getBoundingClientRect();
    var fade = last.bottom < mid ? Math.max(0, last.bottom / mid) : 1;
    win.style.transform =
      "translate(-50%, -50%) translateX(" + x + "px) translateY(" + lift + "px)" +
      " rotateY(" + rotY + "deg) rotateZ(" + rotZ + "deg) scale(" + scale + ")";
    win.style.opacity = fade;
    win.style.visibility = fade <= 0.01 ? "hidden" : "visible";
    setScreen(sections[t > 0.5 ? next : current].getAttribute("data-screen"),
              t > 0.5 ? next : current);
  }

  function onScroll() {
    if (!ticking) { ticking = true; requestAnimationFrame(update); }
  }

  function syncMode() {
    var on = motionOK.matches && !reduced.matches;
    document.body.classList.toggle("motion", on);
    if (on) { activeScreen = null; update(); }
  }
  motionOK.addEventListener("change", syncMode);
  reduced.addEventListener("change", syncMode);
  window.addEventListener("scroll", onScroll, { passive: true });
  window.addEventListener("resize", onScroll);
  syncMode();
})();
