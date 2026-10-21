-- =====================================================
-- AKST — source provenance & consent (REDRAFT v2 — FOR ANDRE'S REVIEW, NOT APPLIED)
-- Target project: EXTRA Ankhor MasterHub (xhzyavyftgyqzftlqdlz)
-- =====================================================
--
-- Supersedes the earlier akst_text_provenance draft, which was never applied.
-- That draft hung off akst_texts.text_id; the live pipeline creates the
-- akst_source_registry row FIRST (rights review, jobs, adjudication), so
-- provenance and consent belong at the registry stage.
--
-- Fits the live design (read 2026-10-21): registry -> akst_ingestion_jobs ->
-- reviewed local manifest -> private banking (akst_texts, is_public=false,
-- verification 'held') -> human adjudication. Nothing here writes to that flow;
-- it only adds a private record and a consent gate on clearance/publication.
--
-- Why a new table: no oral-teaching, speaker or consent field exists in AKST
-- today. akst_source_registry is writable by the authenticated owner policy and
-- akst_texts is publicly readable for public rows, so speaker/consent details
-- live in their own service-role-only table.
--
-- `medium` never feeds content_tier or any ranking: oral and written witnesses
-- are peers. Unknown stays unknown: descriptive fields are nullable and
-- consent_status defaults to 'unknown' (treated as NOT consented).
-- Additive and idempotent. Functions follow the live convention (akst_internal
-- schema, empty search_path, execute revoked from public/anon/authenticated).
-- =====================================================

create table if not exists public.akst_source_provenance (
  id                   uuid primary key default gen_random_uuid(),
  source_registry_id   uuid not null unique references public.akst_source_registry(id) on delete cascade,

  medium               text not null default 'written'
                       check (medium in ('written', 'oral_transcribed')),

  speaker              text,
  spoken_on            text,   -- free text: partial dates ("1970s") stay honest
  spoken_place         text,
  recorded_by          text,
  transcribed_by       text,

  consent_status       text not null default 'unknown'
                       check (consent_status in
                         ('unknown', 'granted', 'granted_limited', 'withheld', 'not_applicable')),
  consent_note         text,
  consent_recorded_on  date,
  consent_recorded_by  text,

  lineage_note         text,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),

  -- Consent cannot be 'granted' for an oral witness that names no speaker.
  constraint akst_source_provenance_speaker_chk
    check (not (medium = 'oral_transcribed'
                and consent_status in ('granted', 'granted_limited')
                and speaker is null))
);

create index if not exists idx_akst_source_provenance_medium  on public.akst_source_provenance(medium);
create index if not exists idx_akst_source_provenance_consent on public.akst_source_provenance(consent_status);

-- Private: RLS on, service-role only. No anon / authenticated access.
alter table public.akst_source_provenance enable row level security;
revoke all on public.akst_source_provenance from public, anon, authenticated;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'akst_source_provenance'
      and policyname = 'akst service writes source provenance'
  ) then
    create policy "akst service writes source provenance" on public.akst_source_provenance
      for all to service_role using (true) with check (true);
  end if;
end $$;
grant select, insert, update, delete on public.akst_source_provenance to service_role;

-- Consent gate ------------------------------------------------------------
-- Oral teaching may not be cleared for ingestion, or be public, without
-- granted consent. Three triggers because a CHECK cannot span tables. The
-- registry and akst_texts triggers change behavior of existing live tables
-- and are the parts to review most closely.

-- (1) On the provenance row itself.
create or replace function akst_internal.akst_oral_consent_on_provenance() returns trigger
language plpgsql set search_path = '' as $$
declare r public.akst_source_registry%rowtype;
begin
  if new.medium = 'oral_transcribed' and new.consent_status not in ('granted', 'granted_limited') then
    select * into r from public.akst_source_registry where id = new.source_registry_id;
    if r.ingest_status in ('cleared', 'ingesting', 'ingested') then
      raise exception 'akst: oral teaching % is % but consent_status is %',
        new.source_registry_id, r.ingest_status, new.consent_status using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.akst_texts t
               where t.parent_source_registry_id = new.source_registry_id and coalesce(t.is_public, false)) then
      raise exception 'akst: oral teaching % has a public text but consent_status is %',
        new.source_registry_id, new.consent_status using errcode = 'check_violation';
    end if;
  end if;
  new.updated_at := now();
  return new;
end $$;

-- (2) On registry clearance: oral + no consent cannot move to cleared/ingesting/ingested.
create or replace function akst_internal.akst_oral_consent_on_registry() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.ingest_status in ('cleared', 'ingesting', 'ingested')
     and exists (select 1 from public.akst_source_provenance p
                 where p.source_registry_id = new.id
                   and p.medium = 'oral_transcribed'
                   and p.consent_status not in ('granted', 'granted_limited')) then
    raise exception 'akst: cannot clear oral teaching % without granted consent', new.id
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

-- (3) On akst_texts publication (belt and braces beside akst_acquisition_private).
create or replace function akst_internal.akst_oral_consent_on_text() returns trigger
language plpgsql set search_path = '' as $$
begin
  if coalesce(new.is_public, false) and new.parent_source_registry_id is not null
     and exists (select 1 from public.akst_source_provenance p
                 where p.source_registry_id = new.parent_source_registry_id
                   and p.medium = 'oral_transcribed'
                   and p.consent_status not in ('granted', 'granted_limited')) then
    raise exception 'akst: cannot publish oral teaching % without granted consent', new.id
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

revoke all on function akst_internal.akst_oral_consent_on_provenance() from public, anon, authenticated;
revoke all on function akst_internal.akst_oral_consent_on_registry()   from public, anon, authenticated;
revoke all on function akst_internal.akst_oral_consent_on_text()       from public, anon, authenticated;

drop trigger if exists trg_akst_provenance_consent on public.akst_source_provenance;
create trigger trg_akst_provenance_consent
  before insert or update on public.akst_source_provenance
  for each row execute function akst_internal.akst_oral_consent_on_provenance();

drop trigger if exists trg_akst_registry_oral_consent on public.akst_source_registry;
create trigger trg_akst_registry_oral_consent
  before insert or update of ingest_status on public.akst_source_registry
  for each row execute function akst_internal.akst_oral_consent_on_registry();

drop trigger if exists trg_akst_text_oral_consent on public.akst_texts;
create trigger trg_akst_text_oral_consent
  before insert or update of is_public on public.akst_texts
  for each row execute function akst_internal.akst_oral_consent_on_text();

comment on table public.akst_source_provenance is
  'Private witness provenance + consent per registered source. Oral and written witnesses are peers; medium never ranks.';
