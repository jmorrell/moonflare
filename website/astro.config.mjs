import { defineConfig } from "astro/config";
import starlight from "@astrojs/starlight";
import { sidebar } from "./src/sidebar.mjs";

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
        PageTitle: "./src/components/PageActions.astro",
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
          tag: "link",
          attrs: {
            rel: "alternate",
            type: "text/plain",
            href: "/moonflare/llms.txt",
            title: "LLMs Index",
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
      sidebar,
    }),
  ],
});
