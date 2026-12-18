import type { CapacitorConfig } from "@capacitor/cli";

/**
 * The iOS app: the phone build of the UI (`vite.phone.config.ts`) inside a
 * native shell, the same arrangement Duel Binder uses.
 *
 * It is a *separate* UI from the desktop one on purpose. Dusk's own screens
 * are hosting panels, a service installer and tray settings, and a phone can
 * do none of those — iOS will not let an app capture another app's screen, so
 * this device is a client and nothing else. Sharing those screens would mean
 * shipping a settings page where every row is disabled.
 *
 * What *is* shared is everything below the UI: `dusk-core` and `dusk-ffi` are
 * the same Rust, and `DuskKit` the same Swift, reached through
 * `ios/App/App/DuskPlugin.swift`.
 *
 * Build with `npm run build:ios`, then Xcode or `.github/workflows/ios.yml`.
 */
const config: CapacitorConfig = {
  appId: "com.darkharasho.dusk",
  appName: "Dusk",
  webDir: "out/ios-web",
  // Matches the app's own background so nothing flashes white between the
  // launch screen and the first paint.
  backgroundColor: "#0f0f12",
  ios: {
    // The grid lays itself out under the status bar and home indicator with
    // `viewport-fit=cover`, rather than Capacitor padding the window.
    contentInset: "never",
    scheme: "capacitor",
  },
};

export default config;
