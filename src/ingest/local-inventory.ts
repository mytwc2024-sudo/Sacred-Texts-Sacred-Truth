/**
 * AKST local inventory — READ-ONLY.
 *
 * Walks a folder on this machine and reports what is there. It never touches
 * Supabase, OpenAI or the network, and it never modifies, moves or renames a
 * file. Writing into AKST is NOT done here: the live project's own pipeline
 * (akst_source_registry -> akst_ingestion_jobs -> reviewed local manifest ->
 * private banking -> human adjudication) is the only route in, and this report
 * is input for registering sources there.
 *
 * Usage:
 *   npm run inventory:local -- <folder>
 *   npm run inventory:local -- <folder> --out inventory.json
 *
 * Metadata comes ONLY from an optional `<file>.meta.json` beside each file.
 * Anything missing is reported as "unknown" and listed as a gap — never guessed.
 *
 *   { "title": "...", "author": "...", "translator": "...", "date": "...",
 *     "kind": "public-domain-scripture | own-writing | oral-teaching | copyrighted-book",
 *     "rights": "public_domain | own_ip | licensed | restricted | unverified",
 *     "oral": { "speaker": "...", "spokenOn": "...", "spokenPlace": "...",
 *               "recordedBy": "...", "transcribedBy": "...",
 *               "consent": "granted | granted_limited | withheld | unknown",
 *               "consentNote": "..." } }
 */
import { createHash } from 'node:crypto';
import { readdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';

const READABLE = new Set(['.txt', '.md', '.html', '.htm']);
const RIGHTS = new Set(['public_domain', 'own_ip', 'licensed', 'restricted', 'unverified']);
const KINDS = new Set(['public-domain-scripture', 'own-writing', 'oral-teaching', 'copyrighted-book']);
/** The six texts already in AKST (per Andre); compared by normalized title. */
const KNOWN_IN_AKST = [
  'Psalter',
  'Prayer of Manasses',
  'Gospel of Thomas',
  'Laws of the Mother',
  'Erased Mothers',
  'Declarations',
];

interface Sidecar {
  title?: string;
  author?: string;
  translator?: string;
  date?: string;
  kind?: string;
  rights?: string;
  oral?: {
    speaker?: string;
    spokenOn?: string;
    spokenPlace?: string;
    recordedBy?: string;
    transcribedBy?: string;
    consent?: string;
    consentNote?: string;
  };
}

interface Row {
  path: string;
  format: string;
  bytes: number;
  sha256: string;
  title: string;
  author: string;
  translator: string;
  date: string;
  kind: string;
  rights: string;
  proposedAccess: string;
  oral: Required<NonNullable<Sidecar['oral']>> | null;
  possibleDuplicateOf: string | null;
  gaps: string[];
}

const UNKNOWN = 'unknown';
const norm = (s: string): string => s.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();

async function* walk(dir: string): AsyncGenerator<string> {
  for (const e of await readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, e.name);
    if (e.isDirectory()) yield* walk(full);
    else if (e.isFile()) yield full;
  }
}

async function sidecar(file: string): Promise<Sidecar> {
  try {
    return JSON.parse(await readFile(`${file}.meta.json`, 'utf8')) as Sidecar;
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === 'ENOENT') return {};
    throw new Error(`Bad sidecar for ${file}: ${(err as Error).message}`);
  }
}

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  const root = args.find((a) => !a.startsWith('--') && args[args.indexOf(a) - 1] !== '--out');
  const outIdx = args.indexOf('--out');
  const out = outIdx !== -1 ? args[outIdx + 1] : undefined;
  if (!root) throw new Error('Usage: npm run inventory:local -- <folder> [--out file.json]');
  if (args.includes('--approve')) {
    throw new Error('There is no write mode. Register sources in the live AKST pipeline instead.');
  }

  const rows: Row[] = [];
  for await (const file of walk(root)) {
    if (file.endsWith('.meta.json')) continue;
    const bytes = await readFile(file);
    const ext = path.extname(file).toLowerCase();
    const meta = await sidecar(file);
    const gaps: string[] = [];
    const need = (value: string | undefined, label: string): string => {
      if (value && value.trim()) return value;
      gaps.push(`${label} unknown`);
      return UNKNOWN;
    };

    const title = need(meta.title, 'title');
    const kind = meta.kind && KINDS.has(meta.kind) ? meta.kind : UNKNOWN;
    if (kind === UNKNOWN) gaps.push(meta.kind ? `kind "${meta.kind}" not recognised` : 'kind unknown');
    const rights = meta.rights && RIGHTS.has(meta.rights) ? meta.rights : UNKNOWN;
    if (rights === UNKNOWN) gaps.push(meta.rights ? `rights "${meta.rights}" not recognised` : 'rights unknown');

    let oral: Row['oral'] = null;
    if (kind === 'oral-teaching') {
      const o = meta.oral ?? {};
      oral = {
        speaker: need(o.speaker, 'speaker'),
        spokenOn: need(o.spokenOn, 'date spoken'),
        spokenPlace: need(o.spokenPlace, 'place spoken'),
        recordedBy: need(o.recordedBy, 'recorded by'),
        transcribedBy: need(o.transcribedBy, 'transcribed by'),
        consent: need(o.consent, 'consent'),
        consentNote: o.consentNote ?? UNKNOWN,
      };
    }

    // Internal-only for copyrighted books; nothing is ever proposed as public here.
    const proposedAccess =
      kind === 'copyrighted-book' ? 'internal-only' : 'pending Andre (not proposed public)';

    const t = norm(title);
    const dup =
      t === norm(UNKNOWN)
        ? null
        : (KNOWN_IN_AKST.find((k) => norm(k) === t || t.includes(norm(k))) ?? null);

    if (!READABLE.has(ext)) gaps.push(`format ${ext || '(none)'} not text-readable here`);

    rows.push({
      path: path.relative(root, file).split(path.sep).join('/'),
      format: ext.slice(1) || UNKNOWN,
      bytes: bytes.length,
      sha256: createHash('sha256').update(bytes).digest('hex'),
      title,
      author: need(meta.author, 'author/speaker'),
      translator: need(meta.translator, 'translator'),
      date: need(meta.date, 'date'),
      kind,
      rights,
      proposedAccess,
      oral,
      possibleDuplicateOf: dup,
      gaps,
    });
  }

  rows.sort((a, b) => a.path.localeCompare(b.path));
  console.log(`[inventory] ${root}: ${rows.length} file(s) — read-only, nothing written to AKST`);
  for (const r of rows) {
    console.log(`\n${r.path}  [${r.format}, ${r.bytes} bytes]`);
    console.log(`  sha256 ${r.sha256}`);
    console.log(`  ${r.title} | kind ${r.kind} | rights ${r.rights} | access ${r.proposedAccess}`);
    if (r.possibleDuplicateOf) console.log(`  possible duplicate of AKST text: ${r.possibleDuplicateOf} (title match only)`);
    for (const g of r.gaps) console.log(`  gap: ${g}`);
  }
  const gapCount = rows.reduce((n, r) => n + r.gaps.length, 0);
  console.log(`\n[inventory] ${rows.length} file(s), ${gapCount} gap(s)`);

  if (out) {
    await writeFile(out, JSON.stringify({ root, generatedAt: new Date().toISOString(), rows }, null, 2));
    console.log(`[inventory] wrote ${out}`);
  }
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
