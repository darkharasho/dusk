import React from "react";
import ReactDOM from "react-dom/client";

import { App } from "./App";

// The same design language as the desktop, bundled for the same reason: the
// app has to paint with no network.
import "@axiapps/axi-design/axi.css";
import "./app.css";

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
);
