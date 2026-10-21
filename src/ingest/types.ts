/** A single sacred text to ingest, described declaratively. */
export interface TextSource {
  /** Human title, e.g. "Bhagavad Gita". */
  title: string;
  subtitle?: string;
  author?: string;
  translator?: string;
  /** Must match a seeded row in akst_civilizations.name. */
  civilization?: string;
  /** Must match a seeded row in akst_traditions.name. */
  tradition?: string;
  language?: string;
  originalLanguage?: string;
  estimatedDate?: string;
  /**
   * Canonical page on sacred-texts.com. Used as the unique upsert key and as
   * the attribution link. For multi-page works this is the index/landing page.
   */
  sourceUrl: string;
  /**
   * Content page URLs to fetch and concatenate, in reading order. When a work
   * lives on a single page, this is just `[sourceUrl]`.
   */
  contentUrls: string[];
  featured?: boolean;
  /** Attribution label stored in source_name. Defaults to Sacred-Texts.com. */
  sourceName?: string;
  /** Defaults to true for the public catalog; local files default to false. */
  isPublic?: boolean;
  /**
   * Live akst_texts rights vocabulary: public_domain | own_ip | licensed |
   * restricted | unverified. The database forbids is_public for the last two.
   * Left undefined for scraped texts so the column default applies.
   */
  rightsStatus?: string;
  accessScope?: 'public' | 'private';
  sourceChecksumSha256?: string;
  sourceFormat?: string;
  sourceFileName?: string;
}

/** A text read from Andre's local folder (see local.ts). */
export interface LocalText {
  source: TextSource;
  text: string;
  sha256: string;
  relPath: string;
  /** Per-file yes from the sidecar; required before any write. */
  approved: boolean;
  /** Fields that are unknown — reported, never guessed. */
  gaps: string[];
}

/** Cleaned text extracted from one source page. */
export interface ScrapedPage {
  url: string;
  text: string;
  wordCount: number;
}

/** A chunk ready to embed and store. */
export interface Chunk {
  chunkIndex: number;
  content: string;
  wordCount: number;
}
