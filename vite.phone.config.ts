import { defineConfig, type Plugin } from "vite";
import react from "@vitejs/plugin-react";

/**
 * Emit the page as `index.html`.
 *
 * Vite names its HTML output after the input, so `index.phone.html` would
 * stay that — and Capacitor serves `webDir` looking for `index.html` and
 * nothing else. Renaming here rather than naming the source `index.html` so
 * the two entry points stay visibly different in the repo root; the desktop
 * build owns that name.
 */
function emitAsIndex(): Plugin {
  return {
    name: "dusk-emit-as-index",
    enforce: "post",
    generateBundle(_options, bundle) {
      const page = bundle["index.phone.html"];
      if (!page) return;
      delete bundle["index.phone.html"];
      page.fileName = "index.html";
      bundle["index.html"] = page;
    },
  };
}

/**
 * The phone app, built into `out/ios-web/` for Capacitor to wrap.
 *
 * Separate from `vite.config.ts` because the two builds share no entry point:
 * the desktop one loads `index.html` and talks to Tauri, this one loads
 * `index.phone.html` and talks to `DuskPlugin` through Capacitor. Keeping
 * them apart is what stops a Tauri import reaching an iOS bundle, where
 * `@tauri-apps/api` resolves and then fails at runtime with no window to
 * report it in.
 *
 * Relative base: Capacitor serves the bundle from a scheme of its own, not
 * from a web root, so absolute asset paths would 404.
 */
export default defineConfig({
  plugins: [react(), emitAsIndex()],
  root: ".",
  base: "./",
  build: {
    target: "es2021",
    outDir: "out/ios-web",
    emptyOutDir: true,
    sourcemap: true,
    rollupOptions: {
      input: "index.phone.html",
    },
  },
});
