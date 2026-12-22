/* The Shepit pill on its own page. Hold it (or Option): the heading in view is dictated word by word. The microphone is never used. */
(() => {
  const en = document.documentElement.lang === "en";
  const T = en
    ? { say: "Hold and speak", key: "⌥ Option", hint: "Hold on: the text will land right on the page", fake: "Done. This is a demo, your microphone stays off", label: "Hold to see dictation on this page. Demo, the microphone is not used" }
    : { say: "Тримай і говори", key: "⌥ Option", hint: "Тримай: текст стане просто на сторінку", fake: "Готово. Це демонстрація, мікрофон не вмикається", label: "Тримай, щоб побачити диктування на цій сторінці. Демонстрація, мікрофон не вмикається" };
  const box = document.createElement("div"); box.className = "sl"; box.dataset.rec = "false";
  box.innerHTML = `<div class="sl-note" aria-hidden="true"></div><button type="button" class="sl-pill" aria-label="${T.label}"><span class="sl-mic"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><rect x="9" y="3" width="6" height="11" rx="3" fill="currentColor" stroke="none"/><path d="M5.500 11a6.500 6.500 0 0 0 13 0M12 17.500V21"/></svg></span><span class="sl-wave" aria-hidden="true">${"<i></i>".repeat(24)}</span><span class="sl-say">${T.say}</span><span class="sl-key" aria-hidden="true">${T.key}</span><span class="sl-time" aria-hidden="true">0:00</span></button>`;
  document.body.append(box);
  const note = box.firstChild, pill = box.lastChild, bars = [...box.querySelectorAll(".sl-wave i")], time = box.querySelector(".sl-time");
  const calm = matchMedia("(prefers-reduced-motion: reduce)");
  let on = false, job = null, raf = 0, t0 = 0, hide = 0, lv = 0;
  const say = (s, keep) => { clearTimeout(hide); note.textContent = s; note.dataset.on = "true"; if (!keep) hide = setTimeout(() => note.dataset.on = "false", 2600); };

  // What gets dictated: the heading nearest to the reading line, then the paragraph after it.
  function pick() {
    const line = innerHeight * .38, seen = [...document.querySelectorAll("main h1, main h2")].map(h => ({ h, r: h.getBoundingClientRect() })).filter(x => x.r.bottom > 70 && x.r.top < innerHeight - 130);
    let h = seen.sort((a, b) => Math.abs(a.r.top - line) - Math.abs(b.r.top - line))[0]?.h;
    if (!h) { const r = [...document.querySelectorAll("main section")].find(s => { const b = s.getBoundingClientRect(); return b.top < line && b.bottom > line; }); h = [...(r?.querySelectorAll("h3") || [])].find(x => { const b = x.getBoundingClientRect(); return b.top > 80 && b.bottom < innerHeight - 110; }); }
    if (!h) return [];
    const p = h.matches("h1") ? h.parentElement.querySelector(".hero-lead") : h.matches("h3") ? h.nextElementSibling : h.closest(".section-head")?.querySelector(".section-sub");
    return [h, p].filter(e => e && e.childElementCount === 0);
  }
  function start() {
    if (on) return; finish(true); on = true; t0 = performance.now(); box.dataset.rec = "true"; say(T.hint, true);
    const els = pick(); job = { i: 0, k: 0, els: els.map(e => ({ e, text: e.textContent.replace(/\s+/g, " ").trim(), words: e.textContent.replace(/\s+/g, " ").trim().split(" "), h: e.style.minHeight })) };
    job.els.forEach(x => { x.e.style.minHeight = x.e.offsetHeight + "px"; x.e.setAttribute("aria-label", x.text); x.e.textContent = ""; });
    job.els[0]?.e.classList.add("sl-write"); cancelAnimationFrame(raf); raf = requestAnimationFrame(tick);
  }
  function tick(now) {
    if (!on) return;
    const s = (now - t0) / 1000, x = job.els[job.i], talking = !!x;
    time.textContent = `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
    const want = talking ? .45 + .55 * Math.abs(Math.sin(s * 7.3) * Math.sin(s * 2.9 + 1)) : .06; lv += (want - lv) * .2;
    box.style.setProperty("--lv", lv.toFixed(3));
    if (!calm.matches) bars.forEach((b, i) => { const c = 1 - Math.abs(i - 11.5) / 15; b.style.transform = `scaleY(${Math.max(.1, lv * c * (.45 + .55 * Math.abs(Math.sin(s * 11 + i * 1.7)))).toFixed(2)})`; });
    if (s > .45 && talking && s - .45 > job.k * .2) {
      job.k++; x.n = (x.n || 0) + 1; x.e.textContent = x.words.slice(0, x.n).join(" ");
      say(job.els.slice(0, job.i + 1).flatMap(y => y.words.slice(0, y.n)).slice(-7).join(" "), true);
      if (x.n >= x.words.length) { x.e.classList.remove("sl-write"); job.els[++job.i]?.e.classList.add("sl-write"); }
    }
    raf = requestAnimationFrame(tick);
  }
  function finish(quiet) {
    if (!job) return; const j = job; job = null;
    j.els.forEach(x => { x.e.textContent = x.text; x.e.classList.remove("sl-write"); x.e.removeAttribute("aria-label"); x.e.style.minHeight = x.h; });
    if (!quiet) say(T.fake);
  }
  function stop() { if (!on) return; on = false; cancelAnimationFrame(raf); box.dataset.rec = "false"; box.style.setProperty("--lv", 0); finish(); }

  pill.addEventListener("pointerdown", e => { e.preventDefault(); e.stopPropagation(); pill.setPointerCapture(e.pointerId); start(); });
  ["pointerup", "pointercancel", "lostpointercapture"].forEach(n => pill.addEventListener(n, stop));
  pill.addEventListener("contextmenu", e => e.preventDefault());
  pill.addEventListener("keydown", e => { if ((e.key === " " || e.key === "Enter") && !e.repeat) { e.preventDefault(); start(); } });
  pill.addEventListener("keyup", e => { if (e.key === " " || e.key === "Enter") { e.preventDefault(); stop(); } });
  // Option belongs to the big demo while it is on screen, and to the pill everywhere else.
  const demo = document.querySelector(".stage-card"), away = () => { const r = demo?.getBoundingClientRect(); return !r || r.bottom < 120 || r.top > innerHeight - 160; };
  addEventListener("keydown", e => { if (e.key === "Alt" && !e.metaKey && !e.ctrlKey && away()) { e.stopImmediatePropagation(); if (!e.repeat) start(); } else if (on && e.key !== "Alt" && e.key !== " " && e.key !== "Enter") stop(); }, true);
  addEventListener("keyup", e => { if (e.key === "Alt") stop(); }, true);
  addEventListener("blur", stop);
})();
