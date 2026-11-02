import { svelte } from "@sveltejs/vite-plugin-svelte";
import { defineConfig } from "vite";

// The shell loads the build from ../dist (frontendDist in shell/tauri.conf.json), and in `tauri dev` the
// dev server at its devUrl, so the port is set in both files.
export default defineConfig({
  root: "ui",
  plugins: [svelte()],
  build: { outDir: "../dist", emptyOutDir: true },
  server: { port: 5173, strictPort: true },
  clearScreen: false,
});
