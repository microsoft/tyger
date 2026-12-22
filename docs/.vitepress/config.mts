import { defineConfig } from "vitepress";

const base = "/tyger";
// https://vitepress.dev/reference/site-config
export default defineConfig({
  title: "Tyger",
  description: "Tyger documentation",
  head: [["link", { rel: "icon", href: `${base}/favicon.ico` }]],
  themeConfig: {
    // https://vitepress.dev/reference/default-theme-config
    nav: [
      { text: "Home", link: "/" },
      { text: "Docs", link: "/introduction/what-is-tyger" },
    ],

    sidebar: [
      {
        text: "Introduction",
        items: [
          { text: "What is Tyger?", link: "/introduction/what-is-tyger" },
          {
            text: "Installation",
            link: "/introduction/installation/installation",
            items: [
              { text: "Azure cloud", link: "/introduction/installation/cloud-installation" },
              { text: "Docker", link: "/introduction/installation/docker-installation" },
            ],
          },
        ],
      },
      {
        text: "Guides",
        items: [
          { text: "Logging in to Tyger", link: "/guides/login" },
          { text: "Working with buffers", link: "/guides/buffers" },
          { text: "Working with codespecs", link: "/guides/codespecs" },
          { text: "Working with runs", link: "/guides/runs" },
          { text: "Distributed runs", link: "/guides/distributed-runs" },
          { text: "Ephemeral buffers", link: "/guides/ephemeral-buffers" },
        ],
      },
      {
        text: "Reference",
        collapsed: true,
        items: [
          {
            text: "Bootstrapping access control",
            link: "/reference/access-control-bootstrap",
          },
          {
            text: "Database management",
            link: "/reference/database-management",
          },
          {
            text: "Gadgetron examples",
            link: "/reference/gadgetron/gadgetron",
          },
          { text: "<code>tyger-proxy</code>", link: "/reference/tyger-proxy" },
        ],
      },
      {
        text: "Contributing",
        collapsed: true,
        items: [
          { text: "Developer guide", link: "/contributing/developer-guide" },
        ],
      },
    ],

    socialLinks: [
      { icon: "github", link: "https://github.com/microsoft/tyger" },
    ],

    search: {
      provider: "local",
    },

    outline: {
      level: "deep",
    },
  },

  base: base,
  srcExclude: ["README.md"],
});
