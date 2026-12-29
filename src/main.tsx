import { createRoot } from "react-dom/client";
import { App } from "@/App";
import { start } from "@/lib/app";
import "./index.css";

createRoot(document.getElementById("root")!).render(<App />);
start();
