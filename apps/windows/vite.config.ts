import { svelte } from "@sveltejs/vite-plugin-svelte";
import { fileURLToPath } from "node:url";
import { defineConfig } from "vite";

// The shell loads the build from ../dist (frontendDist in shell/tauri.conf.json), and in `tauri dev` the
// dev server at its devUrl, so the port is set in both files. The page imports shared/config at build time, so the
// dev server serves that folder as well as this app's own.
export default defineConfig({
  root: "ui",
  plugins: [svelte()],
  build: { outDir: "../dist", emptyOutDir: true },
  server: {
    port: 5173,
    strictPort: true,
    fs: {
      allow: [
        fileURLToPath(new URL(".", import.meta.url)),
        fileURLToPath(new URL("../../shared/config", import.meta.url)),
      ],
    },
  },
  clearScreen: false,
});
