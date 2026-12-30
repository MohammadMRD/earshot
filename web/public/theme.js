// Runs before the first paint, so that the page never flashes in the other colours. src/lib/app.ts follows changes.
{
  let look;
  try { look = localStorage.getItem("earshot.look"); } catch {}
  document.documentElement.classList.toggle("dark", look === "dark" || (look !== "light" && matchMedia("(prefers-color-scheme: dark)").matches));
}
