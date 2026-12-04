// The fork guide lives beside upstream's reference material in this directory.
export default {
  title: 'CodeNotchLive',
  tagline: 'Codenotch usage rings on iPhone',
  url: process.env.DOCS_URL ?? 'https://bballdavis.github.io',
  baseUrl: process.env.DOCS_BASE_URL ?? '/codenotch/',
  trailingSlash: true,
  onBrokenLinks: 'throw',
  markdown: {
    hooks: { onBrokenMarkdownLinks: 'throw' },
  },
  presets: [
    ['classic', {
      docs: {
        path: 'codenotch-live',
        routeBasePath: '/',
        sidebarPath: './sidebars.mjs',
        editUrl: 'https://github.com/bballdavis/codenotch/edit/main/docs/',
      },
      blog: false,
      pages: false,
    }],
  ],
  themeConfig: {
    navbar: {
      title: 'CodeNotchLive',
      items: [
        { type: 'docSidebar', sidebarId: 'guide', position: 'left', label: 'Guide' },
        { href: 'https://github.com/bballdavis/codenotch', position: 'right', label: 'GitHub' },
      ],
    },
    colorMode: { defaultMode: 'dark', respectPrefersColorScheme: true },
  },
};
