-- =====================================================
-- AKST — text provenance & consent (DRAFT FOR ANDRE'S REVIEW — NOT APPLIED)
-- Target project: EXTRA Ankhor MasterHub (xhzyavyftgyqzftlqdlz)
-- =====================================================
--
-- Why: transcribed oral teaching is a witness in its own right. AKST needs to
-- record whose voice it is, when/where it was spoken, who recorded and
-- transcribed it, and what consent was given — and to keep that private.
--
-- What is NOT here, because the live akst_texts already has it (verified
-- read-only 2026-10-21): rights_status, rights_note, access_scope,
-- content_tier, source_checksum_sha256, source_format, source_file_name,
-- source_acquired_at, work_key, witness_key, verification_status.
--
-- Design choices:
--  * Separate table, not new columns on akst_texts: akst_texts is publicly
--    readable for is_public rows, so speaker/consent details must not live
--    there. This table is service-role only (no public or authenticated read).
--  * `medium` never feeds content_tier or any ranking. Oral and written
--    witnesses are peers; nothing here orders them.
--  * Unknown stays unknown: every descriptive field is nullable and
--    consent_status defaults to 'unknown'. Nothing is guessed.
--  * Additive and idempotent (if not exists / existence guards).
-- =====================================================

create table if not exists akst_text_provenance (
  id                   uuid primary key default gen_random_uuid(),
  text_id              uuid not null unique references akst_texts(id) on delete cascade,

  -- How this witness came to us. Peers, not a hierarchy.
  medium               text not null default 'written'
                       check (medium in ('written', 'oral_transcribed')),

  -- Oral teaching: whose voice, when, where, who recorded / transcribed.
  speaker              text,
  spoken_on            text,   -- free text so partial dates ("1970s", "unknown") are honest
  spoken_place         text,
  recorded_by          text,
  transcribed_by       text,

  -- Consent. 'unknown' is the default and is treated as NOT consented.
  consent_status       text not null default 'unknown'
                       check (consent_status in
                         ('unknown', 'granted', 'granted_limited', 'withheld', 'not_applicable')),
  consent_note         text,   -- scope/limits in the speaker's/holder's own terms
  consent_recorded_on  date,
  consent_recorded_by  text,

  lineage_note         text,
  created_at           timestamptz default now(),
  updated_at           timestamptz default now(),

  -- An oral witness must name its speaker before consent can be 'granted'.
  constraint akst_text_provenance_speaker_chk
    check (not (medium = 'oral_transcribed'
                and consent_status in ('granted', 'granted_limited')
                and speaker is null))
);

create index if not exists idx_akst_text_provenance_medium  on akst_text_provenance(medium);
create index if not exists idx_akst_text_provenance_consent on akst_text_provenance(consent_status);

-- Private: RLS on, service-role only. No anon / authenticated policy.
alter table akst_text_provenance enable row level security;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where tablename = 'akst_text_provenance' and policyname = 'akst service writes provenance'
  ) then
    create policy "akst service writes provenance" on akst_text_provenance
      for all to service_role using (true) with check (true);
  end if;
end $$;

-- Consent gate on publication --------------------------------------------
-- An oral-teaching text may not be made public unless consent is granted.
-- Implemented as two triggers (one per table) because a CHECK cannot span
-- tables. This is the only part of the draft that changes behavior of an
-- existing live table (akst_texts) — review it closely.

create or replace function akst_enforce_oral_consent_on_provenance()
returns trigger language plpgsql as $$
begin
  if new.medium = 'oral_transcribed'
     and new.consent_status not in ('granted', 'granted_limited')
     and exists (select 1 from akst_texts t where t.id = new.text_id and coalesce(t.is_public, false)) then
    raise exception 'akst: oral teaching % is public but consent_status is %', new.text_id, new.consent_status
      using errcode = 'check_violation';
  end if;
  new.updated_at := now();
  return new;
end $$;

create or replace function akst_enforce_oral_consent_on_text()
returns trigger language plpgsql as $$
begin
  if coalesce(new.is_public, false)
     and exists (
       select 1 from akst_text_provenance p
       where p.text_id = new.id
         and p.medium = 'oral_transcribed'
         and p.consent_status not in ('granted', 'granted_limited')
     ) then
    raise exception 'akst: cannot publish oral teaching % without granted consent', new.id
      using errcode = 'check_violation';
  end if;
  return new;
end $$;

drop trigger if exists trg_akst_provenance_consent on akst_text_provenance;
create trigger trg_akst_provenance_consent
  before insert or update on akst_text_provenance
  for each row execute function akst_enforce_oral_consent_on_provenance();

drop trigger if exists trg_akst_text_oral_consent on akst_texts;
create trigger trg_akst_text_oral_consent
  before insert or update of is_public on akst_texts
  for each row execute function akst_enforce_oral_consent_on_text();

comment on table akst_text_provenance is
  'Private witness provenance + consent per akst_texts row. Oral and written witnesses are peers; medium never ranks.';
