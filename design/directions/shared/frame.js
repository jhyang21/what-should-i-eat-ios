// Shared mockup plumbing: icons, Yelp slots, dark-row cloning, device chrome.
// Order on load: icons + Yelp slots -> clone [data-clone-dark] rows -> chrome -> body[data-ready].
(function () {
  const P = {
    gear: '<circle cx="12" cy="12" r="3.2"/><path d="M12 2.8v2.4M12 18.8v2.4M21.2 12h-2.4M5.2 12H2.8M18.5 5.5l-1.7 1.7M7.2 16.8l-1.7 1.7M18.5 18.5l-1.7-1.7M7.2 7.2 5.5 5.5"/><circle cx="12" cy="12" r="6.6"/>',
    bookmark: '<path d="M6.5 3.5h11v17l-5.5-4-5.5 4z"/>',
    bookmarkFill: '<path d="M6.5 3.5h11v17l-5.5-4-5.5 4z" fill="currentColor"/>',
    x: '<path d="M6 6l12 12M18 6 6 18"/>',
    undo: '<path d="M9 7 4.5 11.5 9 16"/><path d="M4.5 11.5H15a4.5 4.5 0 0 1 0 9h-3"/>',
    chevR: '<path d="m9 5 7 7-7 7"/>',
    chevL: '<path d="m15 5-7 7 7 7"/>',
    arrowR: '<path d="M4 12h15M13 6l6 6-6 6"/>',
    directions: '<path d="M12 2.5 21.5 12 12 21.5 2.5 12z"/><path d="M9 14v-2.5a1.5 1.5 0 0 1 1.5-1.5H15M13 8l2 2-2 2"/>',
    leaf: '<path d="M5 19c0-8 5-13 14-14 0 9-5 14-13 14z"/><path d="M5 19 13 11"/>',
    info: '<circle cx="12" cy="12" r="9"/><path d="M12 11v5.5M12 7.6v.2"/>',
    check: '<path d="m5 12.5 4.5 4.5L19 7.5"/>',
    pin: '<path d="M12 21s-7-6.2-7-11.5a7 7 0 0 1 14 0C19 14.8 12 21 12 21z"/><circle cx="12" cy="9.5" r="2.5"/>',
    sparkle: '<path d="M12 3v5M12 16v5M3 12h5M16 12h5M6 6l2.8 2.8M15.2 15.2 18 18M18 6l-2.8 2.8M8.8 15.2 6 18"/>',
    shuffle: '<path d="M3 7h3.5c5 0 6 10 11 10H21M3 17h3.5c2 0 3.2-1.6 4.2-3.5M13.3 9.5C14.3 8 15.5 7 17.5 7H21M18 4l3 3-3 3M18 14l3 3-3 3"/>',
    clock: '<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3 2"/>',
    walk: '<circle cx="13" cy="4.5" r="1.8"/><path d="M10 21l2-6-2.5-2.5 1-5 3.5 3 3 1M9.5 7.5 6.5 10l-.5 3.5M12 15l3 6"/>',
    plus: '<path d="M12 5v14M5 12h14"/>',
    minus: '<path d="M5 12h14"/>',
    locate: '<path d="M20.5 3.5 3.5 10.5l7 3 3 7z"/>',
    search: '<circle cx="11" cy="11" r="6.5"/><path d="m16 16 4.5 4.5"/>',
    menu: '<path d="M4 7h16M4 12h16M4 17h10"/>',
    bolt: '<path d="M13 2.5 5 13.5h6l-1 8 8-11h-6z"/>',
    question: '<path d="M9 9a3 3 0 1 1 4.2 2.8c-.8.4-1.2 1-1.2 1.9v.8M12 17.6v.2"/><circle cx="12" cy="12" r="9.2"/>',
    list: '<path d="M8 6h12M8 12h12M8 18h12M4 6v.01M4 12v.01M4 18v.01"/>',
  };
  const star = (cls) => `<svg viewBox="0 0 24 24" aria-hidden="true"><path class="${cls}" d="M12 2.8l2.8 5.9 6.4.8-4.7 4.4 1.2 6.3L12 17.1l-5.7 3.1 1.2-6.3-4.7-4.4 6.4-.8z"/></svg>`;

  function icons(root) {
    root.querySelectorAll("i[data-icon]").forEach((el) => {
      const name = el.dataset.icon, size = el.dataset.size || "";
      const span = document.createElement("span");
      span.className = "ic" + (size ? " s" + size : "") + (el.className ? " " + el.className : "");
      span.setAttribute("aria-hidden", "true");
      span.innerHTML = `<svg viewBox="0 0 24 24">${P[name] || ""}</svg>`;
      el.replaceWith(span);
    });
  }

  // <i data-yelp="4.5" data-count="318"> → dashed placeholder for Yelp's own star image + logo.
  function yelp(root) {
    root.querySelectorAll("i[data-yelp]").forEach((el) => {
      const r = parseFloat(el.dataset.yelp), n = el.dataset.count;
      const five = (cls) => `<span class="${cls}">${star("s").repeat(5)}</span>`;
      const wrap = document.createElement("span");
      wrap.className = "yelp-row" + (el.className ? " " + el.className : "");
      wrap.innerHTML =
        `<span class="yelp-stars" role="img" aria-label="Yelp rating ${r} out of 5. Placeholder for Yelp's star image" title="Slot: Yelp star image (${r})">` +
        five("st-base") + `<span class="st-fill" style="width:${Math.floor(r) * 15 + (r % 1) * 13}px">${star("s").repeat(5)}</span></span>` +
        `<span class="yelp-count">${n} reviews</span>` +
        `<span class="yelp-logo" title="Slot: Yelp logo">Yelp logo</span>`;
      el.replaceWith(wrap);
    });
  }

  function chrome(phone) {
    if (phone.querySelector(":scope > .sb")) return;
    phone.insertAdjacentHTML("afterbegin",
      `<div class="island" aria-hidden="true"></div><div class="sb" aria-hidden="true"><span>12:40</span><span class="sb-r">` +
      `<svg width="18" height="12" viewBox="0 0 18 12"><rect x="0" y="8" width="3" height="4" rx="1" fill="currentColor"/><rect x="5" y="5.5" width="3" height="6.5" rx="1" fill="currentColor"/><rect x="10" y="3" width="3" height="9" rx="1" fill="currentColor"/><rect x="15" y="0" width="3" height="12" rx="1" fill="currentColor"/></svg>` +
      `<svg width="16" height="12" viewBox="0 0 16 12"><path d="M8 11.5 5.6 9a3.4 3.4 0 0 1 4.8 0zM3.4 6.8a6.5 6.5 0 0 1 9.2 0l-1.4 1.4a4.5 4.5 0 0 0-6.4 0zM1 4.4a9.9 9.9 0 0 1 14 0l-1.4 1.4a7.9 7.9 0 0 0-11.2 0z" fill="currentColor"/></svg>` +
      `<svg width="27" height="13" viewBox="0 0 27 13"><rect x=".5" y=".5" width="23" height="12" rx="3.5" fill="none" stroke="currentColor" opacity=".4"/><rect x="2" y="2" width="17" height="9" rx="2" fill="currentColor"/><path d="M25 4.5v4a2 2 0 0 0 0-4z" fill="currentColor" opacity=".45"/></svg>` +
      `</span></div>`);
    phone.insertAdjacentHTML("beforeend", `<div class="home" aria-hidden="true"></div>`);
  }

  function run() {
    if (window.beforeFrames) window.beforeFrames();
    icons(document); yelp(document);
    document.querySelectorAll("[data-clone-dark]").forEach((row) => {
      const label = document.createElement("div");
      label.className = "row-label"; label.textContent = row.dataset.cloneDark;
      const copy = row.cloneNode(true);
      copy.removeAttribute("data-clone-dark");
      copy.querySelectorAll(".t-light").forEach((n) => { n.classList.remove("t-light"); n.classList.add("t-dark"); });
      if (copy.classList.contains("t-light")) { copy.classList.replace("t-light", "t-dark"); }
      copy.querySelectorAll("[data-shot]").forEach((n) => (n.dataset.shot = n.dataset.shot.replace("-light", "-dark")));
      row.after(label, copy);
    });
    document.querySelectorAll(".phone").forEach(chrome);
    if (window.afterFrames) window.afterFrames();
    document.fonts.ready.then(() => { document.body.dataset.ready = "1"; });
  }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", run); else run();
})();
