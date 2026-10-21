import { createHash } from 'node:crypto';
import { readdir, readFile } from 'node:fs/promises';
import path from 'node:path';
import * as cheerio from 'cheerio';
import type { LocalText, TextSource } from './types.js';

const TEXT_EXT = new Set(['.txt', '.md']);
const RIGHTS = new Set(['public_domain', 'own_ip', 'licensed', 'restricted', 'unverified']);
const HTML_EXT = new Set(['.html', '.htm']);

/**
 * Optional `<file>.meta.json` beside each text. Every field is optional; a
 * missing field is recorded as a gap, never guessed.
 *
 *   { "title": "...", "author": "...", "translator": "...",
 *     "civilization": "...", "tradition": "...", "language": "en",
 *     "originalLanguage": "...", "estimatedDate": "...",
 *     "kind": "oral-teaching", "rights": "public_domain",
 *     "approved": true }
 *
 * `approved: true` is Andre's per-file yes. Without it the file is only read.
 */
interface Sidecar {
  title?: string;
  author?: string;
  translator?: string;
  civilization?: string;
  tradition?: string;
  language?: string;
  originalLanguage?: string;
  estimatedDate?: string;
  kind?: string;
  rights?: string;
  approved?: boolean;
}

async function* walk(dir: string): AsyncGenerator<string> {
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) yield* walk(full);
    else if (entry.isFile()) yield full;
  }
}

function htmlToText(html: string): string {
  const $ = cheerio.load(html);
  $('script, style, head, nav, header, footer, form, noscript').remove();
  return $('body').text();
}

function normalize(text: string): string {
  return text
    .replace(/\r/g, '')
    .replace(/[ \t]+\n/g, '\n')
    .replace(/\n{3,}/g, '\n\n')
    .replace(/[ \t]{2,}/g, ' ')
    .trim();
}

async function readSidecar(file: string): Promise<Sidecar> {
  try {
    return JSON.parse(await readFile(`${file}.meta.json`, 'utf8')) as Sidecar;
  } catch (err) {
    if ((err as NodeJS.ErrnoException).code === 'ENOENT') return {};
    throw new Error(`Bad sidecar ${file}.meta.json: ${(err as Error).message}`);
  }
}

/**
 * Read texts from a local folder (read-only). Returns loadable texts plus the
 * files that were skipped as unsupported, so nothing disappears silently.
 */
export async function loadLocalTexts(
  root: string,
): Promise<{ texts: LocalText[]; skipped: string[] }> {
  const texts: LocalText[] = [];
  const skipped: string[] = [];

  for await (const file of walk(root)) {
    const ext = path.extname(file).toLowerCase();
    const rel = path.relative(root, file).split(path.sep).join('/');
    if (file.endsWith('.meta.json')) continue;
    if (!TEXT_EXT.has(ext) && !HTML_EXT.has(ext)) {
      skipped.push(rel);
      continue;
    }

    const bytes = await readFile(file);
    const sha256 = createHash('sha256').update(bytes).digest('hex');
    const raw = bytes.toString('utf8');
    const text = normalize(HTML_EXT.has(ext) ? htmlToText(raw) : raw);
    const meta = await readSidecar(file);

    const gaps: string[] = [];
    if (!meta.title) gaps.push('title unknown (filename used as placeholder)');
    if (!meta.author) gaps.push('author/speaker unknown');
    if (!meta.translator) gaps.push('translator unknown');
    if (!meta.estimatedDate) gaps.push('date unknown');
    if (meta.rights && !RIGHTS.has(meta.rights)) {
      gaps.push(`rights "${meta.rights}" not in live vocabulary (treated as unverified)`);
    }
    if (!meta.rights) gaps.push('rights status unknown (stored private)');
    if (!meta.civilization || !meta.tradition) gaps.push('civilization/tradition unknown');

    const rightsStatus = meta.rights && RIGHTS.has(meta.rights) ? meta.rights : 'unverified';
    // Public only when Andre states public domain; the live DB also forbids
    // public for restricted/unverified, so this can never trip that gate.
    const isPublic = rightsStatus === 'public_domain';

    const source: TextSource = {
      title: meta.title ?? path.basename(file, ext),
      author: meta.author,
      translator: meta.translator,
      civilization: meta.civilization,
      tradition: meta.tradition,
      language: meta.language,
      originalLanguage: meta.originalLanguage,
      estimatedDate: meta.estimatedDate,
      // Path-relative key: re-ingesting the same file upserts, never duplicates.
      sourceUrl: `local://${rel}`,
      contentUrls: [],
      sourceName: "Andre's local library",
      isPublic,
      rightsStatus,
      accessScope: isPublic ? 'public' : 'private',
      sourceChecksumSha256: sha256,
      sourceFormat: ext.slice(1),
      sourceFileName: path.basename(file),
    };

    texts.push({ source, text, sha256, relPath: rel, approved: meta.approved === true, gaps });
  }

  return { texts, skipped };
}
