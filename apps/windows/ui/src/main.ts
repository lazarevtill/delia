import "../../../../shared/brand/tokens/delia-colours.css";
import "./app.css";
import { mount } from "svelte";
import App from "./App.svelte";
import { S } from "./lib/strings.ts";

// The brand tokens switch on data-theme; it follows the system's light or dark mode.
const dark = matchMedia("(prefers-color-scheme: dark)");
const applyTheme = () => {
  document.documentElement.dataset.theme = dark.matches ? "dark" : "light";
};
applyTheme();
dark.addEventListener("change", applyTheme);

document.documentElement.lang = S.appLanguage();
document.title = S.appName();
mount(App, { target: document.body });
