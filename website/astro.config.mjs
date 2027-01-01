import { defineConfig } from "astro/config";
import starlight from "@astrojs/starlight";

export default defineConfig({
  site: "https://jmorrell.github.io",
  base: "/moonflare",
  outDir: "./dist",
  redirects: {
    "/start/targets": "/moonflare/start/why-js-only/",
  },
  integrations: [
    starlight({
      title: "MoonFlare",
      description:
        "Write Cloudflare Workers in MoonBit targeting JavaScript on V8 with Vite and Cloudflare's cf CLI.",
      social: [
        {
          icon: "github",
          label: "GitHub",
          href: "https://github.com/jmorrell/moonflare",
        },
      ],
      customCss: ["./src/styles/custom.css"],
      components: {
        SiteTitle: "./src/components/SiteTitle.astro",
      },
      head: [
        {
          tag: "script",
          content:
            'try{if(localStorage.getItem("moonflare-sidebar-collapsed")==="true"){document.documentElement.dataset.sidebarCollapsed="true"}}catch{}',
        },
      ],
      editLink: {
        baseUrl:
          "https://github.com/jmorrell/moonflare/edit/main/website/",
      },
      sidebar: [
        {
          label: "Start Here",
          items: [
            { label: "Quickstart", slug: "start/quickstart" },
            {
              label: "From TypeScript to MoonBit",
              slug: "start/from-typescript",
            },
            {
              label: "Workers for MoonBit Devs",
              slug: "start/workers-for-moonbit",
            },
            { label: "Vite & Configuration", slug: "start/vite" },
            { label: "Why JS Only", slug: "start/why-js-only" },
          ],
        },
        {
          label: "Cookbook",
          items: [
            { label: "Magpie API Cookbook", slug: "cookbook" },
          ],
        },
        {
          label: "Writing Workers",
          items: [
            { label: "HTTP & Routing", slug: "workers/http-and-routing" },
            {
              label: "Entrypoints & RPC",
              slug: "workers/entrypoints-and-rpc",
            },
            { label: "Durable Objects", slug: "workers/durable-objects" },
            { label: "Workflows", slug: "workers/workflows" },
          ],
        },
        {
          label: "Bindings (@cf)",
          items: [
            { label: "Using @cf", slug: "bindings/overview" },
            { label: "Storage & Data", slug: "bindings/storage-and-data" },
            { label: "Platform & AI", slug: "bindings/platform-and-ai" },
            { label: "Observability", slug: "bindings/observability" },
          ],
        },
        {
          label: "Testing & Performance",
          items: [
            { label: "Testing", slug: "testing" },
            { label: "Benchmarks", slug: "benchmarks" },
          ],
        },
      ],
    }),
  ],
});
