// Assemble the site's generated pages from the repository before `vocs dev` / `vocs build`:
//   - docs/*.md                          -> generated src/pages/
//   - audit/AUDIT_SCOPE.md                -> src/pages/audit/scope.md
//   - `forge doc` (NatSpec in src/)       -> src/pages/reference/src/ + src/generated/reference-sidebar.ts
// docs/ and audit/ stay the source of truth; everything written here is git-ignored.
import { execFileSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, posix, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const site = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const repo = resolve(site, '..')
const pages = join(site, 'src/pages')
const blob = 'https://github.com/asyncswap/contracts/blob/main/'

// Repository file -> site route, for every page the site publishes.
const routes = {
  'README.md': '/',
  'docs/trade.md': '/trade',
  'docs/fill.md': '/fill',
  'docs/integrate.md': '/integrate',
  'docs/scripts.md': '/scripts',
  'docs/protocol.md': '/protocol',
  'docs/deployments.md': '/deployments',
  'docs/governance.md': '/governance',
  'docs/security.md': '/security',
  'docs/safe-harbor.md': '/security/safe-harbor',
  'audit/AUDIT_SCOPE.md': '/audit/scope',
}

// One-line summaries for the generated guides: vocs reads them from frontmatter into llms.txt.
const descriptions = {
  '/trade': 'Place a buy or sell order at your price, get paid, cancel, trade in PoolManager claims, and what it costs.',
  '/fill': 'Fill waiting orders with your own money or with a flash fill, in tokens or ETH.',
  '/integrate': 'Prices, pairs, read calls, the events that rebuild the book, Uniswap hook data and common mistakes.',
  '/scripts': 'One script per step: deploy, create a pool, place, swap, fill, claim, cancel and redeem.',
  '/protocol': 'How one fill clears thousands of orders, where the money is held, and how amounts round.',
  '/deployments': 'Not deployed yet. Testnet addresses of the previous version, and faucets. Also at /deployments.json.',
  '/governance': 'The ASWAP governance token: one address on Base, Ethereum, Optimism and Unichain, fixed 1B supply, bridging routes, delegation and voting, permits and migration from the previous token.',
  '/security': 'What you trust, how reentrancy is handled, how it is tested, known limits and how to report a problem. Unaudited.',
  '/security/safe-harbor': 'SEAL Whitehat Safe Harbor: scope, bounty terms, on-chain registration and how whitehats rescue funds during an active exploit.',
  '/audit/scope': 'The files to review, what must always hold, and what is accepted. No audit has started.',
}

// The networks in deployments/, for /deployments.json.
const networks = {
  1301: { name: 'Unichain Sepolia', network: 'testnet', explorerUrl: 'https://sepolia.uniscan.xyz', usdc: '0x31d0220469e10c4e71834a79b1f276d740d3768f' },
  8453: { name: 'Base', network: 'mainnet', explorerUrl: 'https://basescan.org', usdc: '0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913' },
  31337: { name: 'Anvil', network: 'local' },
  46630: { name: 'Robinhood Chain Testnet', network: 'testnet', explorerUrl: 'https://explorer.testnet.chain.robinhood.com', usdc: '0x7E955252E15c84f5768B83c41a71F9eba181802F' },
  99801: { name: 'Elysium Testnet', network: 'testnet', explorerUrl: 'https://testnet.elysium.kinetiq.xyz', usdc: '0x7d29d8047b905000459c0e80c34a26ceedcb47b2' },
}

function reset(dir) {
  rmSync(dir, { recursive: true, force: true })
  mkdirSync(dir, { recursive: true })
}

/// Point relative links at site routes when the target is published, and at GitHub otherwise.
function rewriteLinks(markdown, source) {
  return markdown.replace(/(!?)\[([^\]]*)\]\(([^)\s]+)\)/g, (match, bang, text, target) => {
    if (/^(https?:|mailto:|#|\/)/.test(target)) return match
    const [path, anchor] = target.split('#')
    const file = posix.normalize(posix.join(posix.dirname(source), path))
    const hash = anchor ? `#${anchor}` : ''
    if (bang && file.startsWith('docs/assets/')) return `${bang}[${text}](/assets/${file.slice('docs/assets/'.length)})`
    if (routes[file]) return `[${text}](${routes[file]}${hash})`
    return `${bang}[${text}](${blob}${file}${hash})`
  })
}

/// Every network's registry (deployments/<chainId>/<chainId>.json) with its network's details, for agents and apps.
function deployments() {
  const dir = join(repo, 'deployments')
  return readdirSync(dir)
    .filter((id) => /^\d+$/.test(id) && existsSync(join(dir, id, `${id}.json`)) && networks[id]?.network !== 'local')
    .map((id) => {
      const record = JSON.parse(readFileSync(join(dir, id, `${id}.json`), 'utf8'))
      const chain = networks[id]
      return {
        chainId: record.chainId,
        name: chain?.name ?? null,
        network: chain?.network ?? null,
        explorerUrl: chain?.explorerUrl ?? null,
        numeraire: chain?.usdc ?? null,
        release: record.release ?? null,
        sourceCommit: record.sourceCommit ?? null,
        features: record.features ?? {},
        contracts: record.contracts,
      }
    })
    .sort((a, b) => a.chainId - b.chainId)
}

function syncGuides() {
  for (const route of Object.values(routes)) rmSync(join(pages, `${route.slice(1)}.md`), { force: true })
  rmSync(join(pages, 'protocol'), { recursive: true, force: true }) // pages of the previous docs
  reset(join(pages, 'audit'))
  reset(join(pages, 'security'))
  for (const [file, route] of Object.entries(routes)) {
    if (route === '/') continue // the home page is written by hand
    const out = join(pages, `${route.slice(1)}.md`)
    mkdirSync(dirname(out), { recursive: true })
    // Quoted as a JSON string, which is valid YAML, so a colon in a summary cannot break the frontmatter.
    const front = descriptions[route] ? `---\ndescription: ${JSON.stringify(descriptions[route])}\n---\n\n` : ''
    writeFileSync(out, front + rewriteLinks(readFileSync(join(repo, file), 'utf8'), file))
  }
  writeFileSync(join(site, 'public/deployments.json'), JSON.stringify(deployments(), null, 2) + '\n')
  reset(join(site, 'public/assets'))
  cpSync(join(repo, 'docs/assets'), join(site, 'public/assets'), { recursive: true })
}

const groupNames = { src: 'Contracts', 'src/interfaces': 'Interfaces', 'src/libraries': 'Libraries', 'src/types': 'Types' }

// forge names pages `contract.Router`, `library.AsyncMatching`, ... The dot reads as a file extension
// to static hosts, so routes drop the kind: /reference/src/Router.
const kind = /(^|\/)(contract|abstract|interface|library|struct|enum|function|constants|type|error|event)\./
const route = (path) => path.replace(kind, '$1')

function syncReference() {
  const out = mkdtempSync(join(tmpdir(), 'forge-doc-'))
  try {
    // An explicit --out keeps forge from writing its scaffold into docs/.
    execFileSync('forge', ['doc', '--out', out], { cwd: repo, stdio: ['ignore', 'ignore', 'inherit'] })

    const target = join(pages, 'reference/src')
    reset(target)
    const relinkPage = (text) =>
      text.replace(/\]\(\/src\/([^)#]*)/g, (_, path) => `](/reference/src/${route(path)}`)
    const copy = (from, to) => {
      for (const name of readdirSync(from)) {
        const src = join(from, name)
        if (statSync(src).isDirectory()) {
          mkdirSync(join(to, name), { recursive: true })
          copy(src, join(to, name))
        } else if (name.endsWith('.mdx') || name.endsWith('.md')) {
          const dest = join(to, route(name))
          if (existsSync(dest)) throw new Error(`two reference pages map to ${relative(site, dest)}`)
          writeFileSync(dest, relinkPage(readFileSync(src, 'utf8')))
        }
      }
    }
    copy(join(out, 'src/pages/src'), target)

    // forge writes `export const sidebar = [...]` as plain object literals.
    const body = readFileSync(join(out, 'vocs.sidebar.ts'), 'utf8').replace(/^[\s\S]*?export const sidebar\s*=\s*/, '')
    const generated = new Function(`return ${body.replace(/;\s*$/, '')}`)()
    const relink = (item) => ({
      ...item,
      ...(item.link ? { link: `/reference${route(item.link)}` } : {}),
      ...(item.items ? { items: item.items.map(relink) } : {}),
    })
    const sidebar = generated.map((group) => ({ ...relink(group), text: groupNames[group.text] ?? group.text, collapsed: true }))
    mkdirSync(join(site, 'src/generated'), { recursive: true })
    writeFileSync(
      join(site, 'src/generated/reference-sidebar.ts'),
      `// Generated by scripts/sync.mjs from \`forge doc\`. Do not edit.\nexport const sidebar = ${JSON.stringify(sidebar, null, 2)}\n`,
    )
  } finally {
    rmSync(out, { recursive: true, force: true })
  }
}

syncGuides()
syncReference()
const count = (dir) => (existsSync(dir) ? readdirSync(dir, { recursive: true }).filter((f) => /\.mdx?$/.test(f)).length : 0)
console.log(
  `synced ${Object.keys(routes).length - 1} guides and ${count(join(pages, 'reference/src'))} reference pages into ${relative(repo, pages)}`,
)
