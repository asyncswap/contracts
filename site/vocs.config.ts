import { defineConfig } from 'vocs/config'
// Written by scripts/sync.mjs from `forge doc`; not committed.
import { sidebar as referenceSidebar } from './src/generated/reference-sidebar.ts'

export default defineConfig({
  title: 'Async Swap',
  description:
    'An MEV-capturing DEX built as a Uniswap v4 hook: an on-chain order book and matching engine for limit orders against USDC, matched by price, priority bid and time. Priority bids auction ordering to the protocol and a dynamic fee returns backrun profit to LPs.',
  // vocs emits <base href={baseUrl}>, so it is set only for the published build (the docs workflow);
  // left unset, local `dev`/`preview` load everything from localhost.
  baseUrl: process.env.DOCS_BASE_URL,
  // Static HTML for every page, so the site is served from GitHub Pages.
  renderStrategy: 'full-static',
  // Brand kit: octagonal mark + wordmark lockup, monochrome palette (Carbon #111111 / Paper #F2F2F2).
  iconUrl: '/favicon.ico',
  logoUrl: { light: '/logo-light.svg', dark: '/logo-dark.svg' },
  accentColor: 'light-dark(#111111, #F2F2F2)',
  ogImageUrl: `${process.env.DOCS_BASE_URL ?? ''}/brand/og.png`,
  head: {
    link: [
      { rel: 'icon', type: 'image/png', sizes: '32x32', href: '/brand/icon-32.png' },
      { rel: 'apple-touch-icon', href: '/brand/apple-touch-icon.png' },
    ],
  },
  topNav: [
    { text: 'Guides', link: '/trade' },
    { text: 'How it works', link: '/protocol/overview' },
    { text: 'Contracts', link: '/reference' },
    { text: 'Deployments', link: '/deployments' },
    { text: 'Governance', link: '/governance' },
    { text: 'App', link: 'https://app.asyncswap.org' },
  ],
  socials: [{ icon: 'github', link: 'https://github.com/asyncswap/contracts' }],
  sidebar: [
    { text: 'Introduction', link: '/' },
    {
      text: 'Guides',
      items: [
        { text: 'Trade', link: '/trade' },
        { text: 'Fill and keep', link: '/fill' },
        { text: 'Provide liquidity', link: '/liquidity' },
        { text: 'Integrate', link: '/integrate' },
      ],
    },
    {
      text: 'How it works',
      collapsed: true,
      items: [
        { text: 'Overview', link: '/protocol/overview' },
        { text: 'Built on v4 accounting', link: '/protocol/v4-accounting' },
        { text: 'Order lifecycle and priority bids', link: '/protocol/order-lifecycle' },
        { text: 'Contract call sequences', link: '/protocol/contract-call-sequences' },
        { text: 'Price keys and crossing', link: '/protocol/price-key-crossing' },
        { text: 'Dynamic fee ordering', link: '/protocol/dynamic-fee-ordering' },
        { text: 'Flash fills and non-numeraire pools', link: '/protocol/flash-fills' },
        { text: 'Dutch auction orders', link: '/protocol/dutch-auction' },
        { text: 'Priority fee top-ups', link: '/protocol/priority-fee-top-ups' },
        { text: 'Signed price changes', link: '/protocol/repricing-signatures' },
        { text: 'Build and deploy', link: '/protocol/build-and-deploy' },
      ],
    },
    { text: 'Deployments', link: '/deployments' },
    { text: 'Governance', link: '/governance' },
    {
      text: 'Security',
      items: [
        { text: 'Audit scope', link: '/audit/scope' },
        { text: 'Whitehat Safe Harbor', link: '/security/safe-harbor' },
      ],
    },
    {
      text: 'Contract reference',
      collapsed: true,
      items: [{ text: 'Overview', link: '/reference' }, ...referenceSidebar],
    },
  ],
})
