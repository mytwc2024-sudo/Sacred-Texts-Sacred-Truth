-- =====================================================
-- AKST — stop publishing the local disc path (DRAFT FOR ANDRE'S REVIEW — NOT APPLIED)
-- Target project: EXTRA Ankhor MasterHub (xhzyavyftgyqzftlqdlz)
-- =====================================================
--
-- Problem (verified read-only 2026-10-21): akst_ingest_local_witness writes an
-- absolute Windows path, including the account's user name, into
-- labels->'source_path'. akst_texts.labels is readable by `anon`, and the
-- loader publishes the text, so that path is visible to anyone who queries
-- public texts. The same labels object is copied into
-- akst_source_assets.metadata and akst_ingestion_events.facts.
--
-- This migration does two things and nothing else:
--   1. Scrubs existing rows: replaces labels.source_path with
--      labels.disc_relative_path (the path relative to the disc root, e.g.
--      "tao/taote.htm"), which keeps the provenance without the user name.
--   2. Patches the loader so new loads write disc_relative_path instead.
--
-- The loader is patched by rewriting its own current definition (not by
-- retyping it), so the rest of the function is left exactly as it is. If the
-- loader has already been changed and no longer contains 'source_path', step 2
-- is a no-op. Safe to run more than once.
--
-- NOT done here (see review note): hiding `labels` from anon entirely. That
-- needs a table-level grant change that could break `select *` in the Lovable
-- frontend, so it is a separate decision.
--
-- Limits: scrubbing stops future reads. It cannot recall anything already read
-- or copied while the path was public, and the original loader migration still
-- sits in the project's private migration history.
-- =====================================================

-- 1) Scrub existing rows ---------------------------------------------------

update public.akst_texts
   set labels = (labels - 'source_path')
                || jsonb_build_object(
                     'disc_relative_path',
                     replace(regexp_replace(labels->>'source_path', '^.*USB Drive[\\/]', ''), '\', '/'))
 where labels ? 'source_path';

update public.akst_source_assets
   set metadata = jsonb_set(
         metadata, '{labels}',
         ((metadata->'labels') - 'source_path')
         || jsonb_build_object(
              'disc_relative_path',
              replace(regexp_replace(metadata->'labels'->>'source_path', '^.*USB Drive[\\/]', ''), '\', '/')))
 where metadata->'labels' ? 'source_path';

update public.akst_ingestion_events
   set facts = jsonb_set(
         facts, '{labels}',
         ((facts->'labels') - 'source_path')
         || jsonb_build_object(
              'disc_relative_path',
              replace(regexp_replace(facts->'labels'->>'source_path', '^.*USB Drive[\\/]', ''), '\', '/')))
 where facts->'labels' ? 'source_path';

-- 2) Patch the loader in place ----------------------------------------------

do $patch$
declare
  v_old text;
  v_new text;
begin
  v_old := pg_get_functiondef('public.akst_ingest_local_witness(uuid,jsonb,text)'::regprocedure);

  if position('''source_path''' in v_old) = 0 then
    raise notice 'akst_ingest_local_witness has no source_path label; nothing to patch';
    return;
  end if;

  -- Replace everything from the 'source_path' key up to the next 'documents'
  -- key (the first one, inside the label object) with a relative-path label.
  v_new := regexp_replace(
    v_old,
    '''source_path'',[\s\S]*?''documents''',
    '''disc_relative_path'', regexp_replace(j.reg_url, ''^https?://(www[.]|original[.])?sacred-texts[.]com/'', ''''), ''documents''');

  if v_new = v_old or position('''source_path''' in v_new) > 0 then
    raise exception 'loader patch did not apply cleanly; aborting without changes';
  end if;

  execute v_new;   -- CREATE OR REPLACE keeps owner, grants and security definer settings
end
$patch$;

-- Verification (run after applying; expect 0, 0, 0 and 0):
--   select count(*) from public.akst_texts           where labels ? 'source_path';
--   select count(*) from public.akst_source_assets   where metadata->'labels' ? 'source_path';
--   select count(*) from public.akst_ingestion_events where facts->'labels' ? 'source_path';
--   select position('source_path' in pg_get_functiondef('public.akst_ingest_local_witness(uuid,jsonb,text)'::regprocedure));
