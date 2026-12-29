import { execFileSync } from 'node:child_process'
import { lstatSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

// Only final, fixed-name packages may leave the runner. No globs, trees or user-supplied paths.
const targets = new Map([
  ['unsigned', ['unsigned.zip', 'RaumScan-unsigned', 1]],
  ['adhoc', ['RaumScan.ipa', 'RaumScan-AdHoc', 3]]
])
const spec = targets.get(process.env.INPUT_KIND)
if (!spec || process.env.GITHUB_EVENT_NAME !== 'workflow_dispatch' || process.env.GITHUB_ACTOR !== 'p1337') {
  throw Error('Manual owner dispatch required')
}
const [name, artifactName, retentionDays] = spec
const root = realpathSync(process.env.GITHUB_WORKSPACE)
const file = join(root, name)
const info = lstatSync(file)
if (!info.isFile() || info.nlink !== 1 || info.size < 1024 || info.size > 180000000) {
  throw Error('Unexpected package')
}
const listing = execFileSync('/usr/bin/unzip', ['-Z1', file], { encoding: 'utf8' }).trim().split('\n')
const prefix = (name === 'unsigned.zip' ? '' : 'Payload/') + 'RaumScan.app/'
const valid = listing.every(s => (s.startsWith(prefix) || (s === 'Payload/' && name === 'RaumScan.ipa')) &&
  !s.includes('..') && !/\.(p12|p8|pem|cer|keychain-db|key)$/i.test(s))
if (!valid || !listing.includes(prefix + 'RaumScan') ||
    (listing.includes(prefix + 'embedded.mobileprovision') !== (name === 'RaumScan.ipa'))) {
  throw Error('Mismatched or unsafe package contents')
}
// Use GitHub's documented artifact SDK. No checkout or other workflow is executed.
// Install only the locked integrity-checked dependencies, with lifecycle scripts disabled.
const cwd = fileURLToPath(new URL('.', import.meta.url))
const { HOME, PATH, TMPDIR } = process.env
execFileSync('npm', ['ci','--ignore-scripts','--no-fund','--no-audit','--fetch-retries=2'], {
  cwd, env: { HOME, PATH, TMPDIR }, stdio: 'inherit'
})
const { DefaultArtifactClient } = await import('@actions/artifact')
const result = await new DefaultArtifactClient().uploadArtifact(artifactName, [file], root, {
  retentionDays, compressionLevel: 0
})
if (!result.id) throw Error('Missing GitHub artifact ID')
console.log(artifactName + ' · GitHub artifact ' + result.id)
