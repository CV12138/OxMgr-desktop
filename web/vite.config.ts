import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// WebView2 从桌面 EXE 读取固定名称的静态资源，字体内嵌在 CSS 中。
export default defineConfig({
  plugins: [react()],
  build: {
    outDir: "dist",
    emptyOutDir: true,
    assetsInlineLimit: 1024 * 1024,
    cssCodeSplit: false,
    modulePreload: { polyfill: false },
    rolldownOptions: {
      output: {
        entryFileNames: "assets/app.js",
        chunkFileNames: "assets/app-[name].js",
        assetFileNames: "assets/app[extname]",
        codeSplitting: false,
      },
    },
  },
  server: {
    // `npm run dev` proxies the API to a daemon started with OXMGR_DASHBOARD=1.
    proxy: {
      "/api": {
        target: process.env.OXMGR_API_URL ?? "http://127.0.0.1:47931",
        ws: true,
        changeOrigin: false,
      },
    },
  },
});
