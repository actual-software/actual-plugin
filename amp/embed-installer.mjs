// embed-installer.mjs - copy hooks/install-cli.sh into amp/actual.ts.
//
// Amp users copy actual.ts on its own, so it carries the installer it runs
// when a session starts without the CLI. `node amp/embed-installer.mjs`
// rewrites the copy after a change to hooks/install-cli.sh; with `--check` it
// changes nothing and exits 1 when the copy differs (hooks/tests/run.sh).
import { readFileSync, writeFileSync } from 'node:fs'

const script = readFileSync(new URL('../hooks/install-cli.sh', import.meta.url), 'utf8')
const target = new URL('actual.ts', import.meta.url)
const ts = readFileSync(target, 'utf8')
const START = 'const INSTALLER = `'
const END = '`\n// end of hooks/install-cli.sh'
const i = ts.indexOf(START)
const j = ts.indexOf(END, i)
if (i < 0 || j < 0) {
  console.error('amp/actual.ts has no INSTALLER block')
  process.exit(1)
}
// As a template literal: backslashes and backticks escaped, and ${ kept literal.
const body = script.replace(/[\\`]/g, '\\$&').replace(/\$\{/g, '\\${')
const next = ts.slice(0, i + START.length) + body + ts.slice(j)
if (process.argv.includes('--check')) {
  if (next !== ts) {
    console.error('amp/actual.ts carries an old copy of hooks/install-cli.sh: run node amp/embed-installer.mjs')
    process.exit(1)
  }
} else {
  writeFileSync(target, next)
}
