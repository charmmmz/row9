(() => {
  "use strict";
  const ticket = document.querySelector(".row9-ticket");
  const password = document.getElementById("login-password");
  const reveal = document.getElementById("login-reveal");

  function showPassword(visible) {
    password.type = visible ? "text" : "password";
    reveal.setAttribute("aria-pressed", String(visible));
  }

  reveal.addEventListener("click", () => showPassword(password.type === "password"));
  password.form.addEventListener("submit", () => showPassword(false));
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) showPassword(false);
  });

  for (const button of document.querySelectorAll("[data-ticket]")) {
    button.addEventListener("click", () => {
      showPassword(false);
      ticket.showModal();
    });
  }
  ticket.querySelector("button").addEventListener("click", () => ticket.close());
  ticket.addEventListener("click", event => {
    if (event.target !== ticket) return;
    const rect = ticket.getBoundingClientRect();
    if (event.clientX < rect.left || event.clientX > rect.right ||
        event.clientY < rect.top || event.clientY > rect.bottom) ticket.close();
  });

  const wallpaper = document.querySelector(".nastool-login-wallpaper");
  const toggle = document.getElementById("login-wallpaper");
  if (!wallpaper || !toggle) return;
  const key = "row9-login-wallpaper";
  function displayWallpaper(visible) {
    document.body.classList.toggle("show-wallpaper", visible);
    toggle.setAttribute("aria-pressed", String(visible));
  }
  function unavailable() {
    displayWallpaper(false);
    toggle.hidden = true;
  }
  wallpaper.addEventListener("error", unavailable);
  if (wallpaper.complete && !wallpaper.naturalWidth) {
    unavailable();
    return;
  }
  try { displayWallpaper(localStorage.getItem(key) === "true"); } catch {}
  toggle.addEventListener("click", () => {
    const visible = !document.body.classList.contains("show-wallpaper");
    displayWallpaper(visible);
    try { localStorage.setItem(key, String(visible)); } catch {}
  });
})();
