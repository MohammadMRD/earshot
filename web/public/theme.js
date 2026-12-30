// Runs before the first paint, so that the page never flashes in the other colours.
{
  const dark = matchMedia("(prefers-color-scheme: dark)");
  let look;
  self.applyLook = next => {
    if (next) look = next;
    else try { look = localStorage.getItem("earshot.look"); } catch {}
    const on = look === "dark" || (look !== "light" && dark.matches);
    document.documentElement.classList.toggle("dark", on);
    document.querySelector("meta[name=theme-color]").content = on ? "#071614" : "#eff4f2";
  };
  applyLook();
  dark.addEventListener("change", () => applyLook());
  addEventListener("storage", ev => { if (ev.key === "earshot.look") applyLook(); });
}
