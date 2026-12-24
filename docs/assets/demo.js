// The landing page's two popover demos. Sample data only: nothing is stored and nothing leaves the page.
const stage = document.querySelector("[data-demo]");
if (stage) {
  const hm = (s) => `${Math.floor(s / 3600)}:${String(Math.floor(s / 60) % 60).padStart(2, "0")}`;
  const hms = (s) => `${hm(s)}:${String(s % 60).padStart(2, "0")}`;
  const spoken = (s) => {
    const hours = Math.floor(s / 3600);
    return `${hours ? `${hours} hour${hours > 1 ? "s" : ""} ` : ""}${Math.floor(s / 60) % 60} minutes`;
  };
  const seconds = (row) => +row.dataset.seconds;
  const sum = (rows) => rows.reduce((total, row) => total + seconds(row), 0);
  const icon = (name, fill) => `<svg class="i${fill ? " fill" : ""}" aria-hidden="true"><use href="#i-${name}"/></svg>`;

  // Stint for Teamwork: timers pause, and wait to be logged.
  const teamwork = (app) => {
    const timers = app.querySelector("[data-timers]");
    const logged = sum([...app.querySelectorAll("[data-logged]")]);
    let running = timers.querySelector(".is-running");
    let latest = running; // the status item shows the running timer, or the last one that ran

    const set = (row, on) => {
      row.classList.toggle("is-running", on);
      row.classList.toggle("is-paused", !on);
      row.querySelector(".row-btn").innerHTML = on ? `${icon("pause", true)}<span>Pause</span>` : `${icon("start")}<span>Start</span>`;
    };
    // Starting a timer pauses the one that's running, as in the app.
    const start = (row) => {
      if (running) set(running, false);
      set(row, true);
      running = latest = row;
    };

    return {
      name: "Stint for Teamwork",
      running: () => running,
      shown: () => latest,
      glyph: () => (running ? "pause" : "play"),
      total: () => logged + sum([...timers.children]),
      render() {
        for (const row of timers.children) row.querySelector(".row-time").textContent = hm(seconds(row));
      },
      click(button) {
        const row = button.closest(".row");
        if (row.hasAttribute("data-logged")) {
          // Start on a logged entry continues that task as a timer.
          let timer = [...timers.children].find((r) => r.dataset.task === row.dataset.task);
          if (!timer) {
            timer = row.cloneNode(true);
            timer.removeAttribute("data-logged");
            timer.dataset.seconds = "0";
            timers.append(timer);
          }
          start(timer);
        } else if (row === running) {
          set(row, false);
          running = null;
        } else {
          start(row);
        }
      },
    };
  };

  // Stint for Keito: a timer is one of the day's entries. Stopping saves it; its play button carries on with it.
  const keito = (app) => {
    const find = (name) => app.querySelector(`[data-${name}]`);
    const entries = [...find("entries").children];
    const main = find("main"), toast = find("toast");
    let current = entries.find((row) => row.hidden); // on the card, and not in the list while it runs
    let running = true, clearing;
    const title = () => current.querySelector("b").textContent;

    return {
      name: "Stint for Keito",
      running: () => (running ? current : null),
      shown: () => (running ? current : null), // nothing stays paused: the status item is then just its symbol
      glyph: () => (running ? "stop" : "stopwatch"),
      total: () => sum(entries),
      render() {
        for (const row of entries) {
          row.hidden = running && row === current;
          row.querySelector("[data-time]").textContent = hm(seconds(row));
        }
        find("card").classList.toggle("is-stopped", !running);
        find("card-time").textContent = hm(seconds(current));
        find("card-title").textContent = title();
        find("card-place").textContent = current.dataset.place;
        find("share").style.setProperty("--share", `${Math.min(100, (sum(entries) / 27000) * 100)}%`);
      },
      click(button) {
        toast.textContent = "";
        if (button === main && running) {
          running = false;
          toast.textContent = `Logged ${hm(seconds(current))} to ${title()}`;
          clearTimeout(clearing);
          clearing = setTimeout(() => (toast.textContent = ""), 2500);
        } else {
          if (button !== main) {
            current = button.closest("li");
            main.focus({ preventScroll: true }); // its row leaves the list
          }
          running = true;
        }
        main.innerHTML = icon(running ? "stop" : "play");
        main.setAttribute("aria-label", `${running ? "Stop" : "Resume"} ${title()}`);
      },
    };
  };

  const kinds = { teamwork, keito };
  const demos = [...stage.querySelectorAll("[data-app]")].map((app) => {
    const demo = kinds[app.dataset.app](app);
    const pop = app.querySelector("[data-pop]"), badge = app.querySelector("[data-badge]");

    const describe = () => {
      const row = demo.shown();
      const state = demo.running() ? "running" : row ? "paused" : "no timer running";
      badge.setAttribute("aria-label", `${demo.name}, ${state}${row ? `, ${spoken(seconds(row))}` : ""}. Show or hide the popover.`);
      badge.classList.toggle("is-paused", !demo.running());
      badge.querySelector("[data-badge-glyph]").setAttribute("href", `#i-${demo.glyph()}`);
    };
    const render = () => {
      demo.render();
      for (const total of app.querySelectorAll("[data-total]")) total.textContent = hm(demo.total());
      badge.querySelector("[data-badge-time]").textContent = demo.shown() ? hms(seconds(demo.shown())) : "";
    };
    const show = (on) => {
      pop.hidden = !on;
      badge.setAttribute("aria-expanded", String(on));
    };

    pop.addEventListener("click", (event) => {
      const button = event.target.closest("button");
      if (!button) return;
      demo.click(button);
      describe();
      render();
    });
    badge.addEventListener("click", () => show(pop.hidden));
    app.addEventListener("keydown", (event) => {
      if (event.key === "Escape" && !pop.hidden) {
        show(false);
        badge.focus();
      }
    });
    render();

    return (elapsed) => {
      const row = demo.running();
      if (!row) return;
      const before = Math.floor(seconds(row) / 60);
      row.dataset.seconds = String(seconds(row) + elapsed);
      if (Math.floor(seconds(row) / 60) !== before) describe();
      render();
    };
  });

  const clocks = stage.querySelectorAll("[data-clock]");
  let now = 14 * 3600 + 32 * 60 + 12; // the sample day's wall clock
  let lastTick = Date.now();
  setInterval(() => {
    const elapsed = Math.round((Date.now() - lastTick) / 1000);
    if (!elapsed) return;
    lastTick += elapsed * 1000;
    now += elapsed;
    for (const clock of clocks) clock.textContent = hm(now);
    for (const tick of demos) tick(elapsed);
  }, 1000);
}
