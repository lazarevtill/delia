import "../../../../shared/brand/tokens/delia-colours.css";
import "./app.css";
import { listen } from "@tauri-apps/api/event";
import { mount, unmount } from "svelte";
import App from "./App.svelte";
import { languageChanged } from "./pages/Settings.svelte";
import { S } from "./lib/strings.ts";

// The brand tokens switch on data-theme. It follows the window's light or dark mode: Windows' own, or the theme chosen
// in Settings, which the shell gives WebView2 (setup R24).
const dark = matchMedia("(prefers-color-scheme: dark)");
const applyTheme = () => {
  document.documentElement.dataset.theme = dark.matches ? "dark" : "light";
};
applyTheme();
dark.addEventListener("change", applyTheme);

// Setup R24: the page speaks the shell's language, which the shell names before the page runs. A language chosen in
// Settings since then outlives a reload of the page, which names the window's first one again.
const shell = globalThis as { deliaLanguage?: string };
shell.deliaLanguage = sessionStorage.getItem("deliaLanguage") ?? shell.deliaLanguage;

function start() {
  document.documentElement.lang = S.appLanguage();
  return mount(App, { target: document.body });
}

document.title = S.appName();
let app = start();
// A new language: the page is made again in it, at its URL, so on Settings, which clears what was typed there and not
// saved. A pick that leaves the language as it was, as Windows' own when it is the one shown, keeps the page.
void listen<string>("language-changed", (event) => {
  const remade = event.payload !== S.appLanguage();
  shell.deliaLanguage = event.payload;
  sessionStorage.setItem("deliaLanguage", event.payload);
  languageChanged(remade);
  if (remade) {
    void unmount(app);
    app = start();
  }
});
