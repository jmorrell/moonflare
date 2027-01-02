import { defineConfig } from "astro/config";
import starlight from "@astrojs/starlight";

export default defineConfig({
  site: "https://jmorrell.github.io",
  base: "/moonflare",
  outDir: "./dist",
  integrations: [
    starlight({
      title: "Moonflare",
      logo: {
        dark: "./src/assets/logo-dark.svg",
        light: "./src/assets/logo-light.svg",
        alt: "Moonflare",
      },
      favicon: "/favicon.svg",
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
          tag: "link",
          attrs: {
            rel: "icon",
            href: "/moonflare/favicon.svg",
            type: "image/svg+xml",
          },
        },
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
            { label: "Cookbook", slug: "cookbook" },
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
          label: "Reference",
          items: [
            {
              label: "How Moonflare Works",
              slug: "reference/architecture",
            },
            {
              label: "Package & Namespace Reference",
              slug: "reference/packages",
            },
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
