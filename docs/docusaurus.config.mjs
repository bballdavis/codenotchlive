// The CodeNotchLive guide. Its pages live in codenotch-live/; the rest of
// docs/ is upstream Codenotch's reference material and is not published.
const repo = 'https://github.com/bballdavis/codenotchlive';

export default {
  title: 'CodeNotchLive',
  tagline: 'Your AI usage rings, on your iPhone’s Lock Screen and Dynamic Island.',
  favicon: 'img/favicon.png',
  url: process.env.DOCS_URL ?? 'https://bballdavis.github.io',
  baseUrl: process.env.DOCS_BASE_URL ?? '/codenotchlive/',
  organizationName: 'bballdavis',
  projectName: 'codenotchlive',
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
        editUrl: `${repo}/edit/dev/docs/`,
      },
      blog: false,
      pages: false,
      theme: { customCss: './src/css/custom.css' },
    }],
  ],
  themeConfig: {
    image: 'img/social-card.png',
    navbar: {
      logo: { alt: 'CodeNotchLive', src: 'img/icon.png' },
      items: [
        // Codenotch's lowercase wordmark, with the spectrum on "live".
        {
          type: 'html',
          position: 'left',
          className: 'cnl-wordmark-item',
          value: '<a class="cnl-wordmark" href="/codenotchlive/" aria-label="CodeNotchLive home">codenotch<span>live</span></a>',
        },
        { type: 'docSidebar', sidebarId: 'guide', position: 'left', label: 'Guide' },
        { to: '/tour/', position: 'left', label: 'Tour' },
        { to: '/managed-relay/', position: 'left', label: 'Relay' },
        { to: '/contributing/', position: 'left', label: 'Contribute' },
        { href: repo, position: 'right', label: 'GitHub' },
      ],
    },
    footer: {
      style: 'dark',
      links: [
        {
          title: 'Use it',
          items: [
            { label: 'Get started', to: '/' },
            { label: 'Visual tour', to: '/tour/' },
            { label: 'Run a relay', to: '/managed-relay/' },
          ],
        },
        {
          title: 'Build it',
          items: [
            { label: 'Architecture', to: '/architecture/' },
            { label: 'Build and test', to: '/testing/' },
            { label: 'Contributing', to: '/contributing/' },
          ],
        },
        {
          title: 'Source',
          items: [
            { label: 'GitHub', href: repo },
            { label: 'Upstream Codenotch', href: 'https://github.com/vinzdg/codenotch' },
          ],
        },
      ],
      copyright: 'CodeNotchLive is a fork of Codenotch by Vinz, MIT licensed.',
    },
    colorMode: { defaultMode: 'dark', respectPrefersColorScheme: true },
  },
};
