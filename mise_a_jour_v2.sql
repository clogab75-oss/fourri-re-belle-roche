-- =====================================================================
--  FOURRIÈRE DE BELLE ROCHE — Base de données
--  Fichier 9/9 : forces de l'ordre (corps + grades), partenariats,
--                codes de réduction des partenaires
--
--  Ce fichier peut être lancé SEUL sur une base déjà installée (mise à
--  jour) ou faire partie de install_all.sql (installation complète).
--  Il est répétable sans danger : aucune donnée n'est supprimée.
--
--  1. Forces de l'ordre : trois corps (gendarmerie, police nationale,
--     police municipale), deux grades (chef, agent).
--       - L'administrateur crée les chefs.
--       - Un chef ajoute / retire ses agents (comptes déjà inscrits,
--         trouvés par recherche de nom ou de prénom), dans son corps.
--  2. Partenariats : tout utilisateur connecté, gérant d'une entreprise,
--     peut faire une demande ; seul l'administrateur la traite.
--  3. Codes de réduction : une entreprise partenaire demande un code ;
--     l'administrateur l'accepte contre de l'argent RP, puis confirme le
--     paiement : le code ne devient actif qu'à ce moment-là.
-- =====================================================================

-- ---------------------------------------------------------------------
--  1) FORCES DE L'ORDRE : colonnes, contraintes, migration des saisies
-- ---------------------------------------------------------------------
alter table public.profiles add column if not exists corps text;
alter table public.profiles add column if not exists grade text;

do $$
begin
  alter table public.profiles drop constraint if exists profiles_corps_check;
  alter table public.profiles add constraint profiles_corps_check
    check (corps is null or corps in ('gendarmerie', 'police_nationale', 'police_municipale'));
  alter table public.profiles drop constraint if exists profiles_grade_check;
  alter table public.profiles add constraint profiles_grade_check
    check (grade is null or grade in ('chef', 'agent'));
  -- Un corps / grade n'existe que pour les forces de l'ordre.
  alter table public.profiles drop constraint if exists profiles_force_identity_check;
  alter table public.profiles add constraint profiles_force_identity_check
    check (role = 'forces_ordre' or (corps is null and grade is null));
end $$;

-- Quand un compte quitte les forces de l'ordre, son corps et son grade sont effacés.
create or replace function private.profiles_force_clear() returns trigger
language plpgsql set search_path = public as $$
begin
  if new.role <> 'forces_ordre' then new.corps := null; new.grade := null; end if;
  return new;
end $$;
drop trigger if exists profiles_force_clear_trg on public.profiles;
create trigger profiles_force_clear_trg before insert or update on public.profiles
  for each row execute function private.profiles_force_clear();

-- Saisies : trois demandeurs possibles au lieu de deux (l'ancienne « police » devient « police nationale »).
do $$
declare c record;
begin
  for c in select conname from pg_constraint
            where conrelid = 'public.seizures'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) ilike '%agency%' loop
    execute format('alter table public.seizures drop constraint %I', c.conname);
  end loop;
  update public.seizures set agency = 'police_nationale' where agency = 'police';
  alter table public.seizures add constraint seizures_agency_check
    check (agency in ('police_nationale', 'police_municipale', 'gendarmerie'));
end $$;

-- Anciennes fonctions (comptes « forces de l'ordre » créés par les gérants) : remplacées.
drop function if exists public.create_police_account(text, text, text);
drop function if exists public.list_police_accounts();
drop function if exists public.revoke_police_account(uuid);
drop function if exists public.recruit_police_existing(uuid);

-- ---------------------------------------------------------------------
--  Fonctions internes
-- ---------------------------------------------------------------------
create or replace function private.corps_label(p_corps text) returns text
language sql immutable set search_path = '' as $$
  select case p_corps when 'gendarmerie' then 'Gendarmerie'
                      when 'police_nationale' then 'Police nationale'
                      when 'police_municipale' then 'Police municipale'
                      else 'Forces de l''ordre' end;
$$;

create or replace function private.grade_label(p_corps text, p_grade text) returns text
language sql immutable set search_path = '' as $$
  select case when p_grade = 'chef' then
           case p_corps when 'gendarmerie' then 'Chef de la gendarmerie'
                        when 'police_nationale' then 'Chef de la police nationale'
                        when 'police_municipale' then 'Chef de la police municipale'
                        else 'Chef' end
         else
           case p_corps when 'gendarmerie' then 'Gendarme'
                        when 'police_nationale' then 'Policier national'
                        when 'police_municipale' then 'Policier municipal'
                        else 'Forces de l''ordre' end
         end;
$$;

-- Corps du chef connecté (null s'il n'est pas chef).
create or replace function private.my_chief_corps() returns text
language sql stable security definer set search_path = public as $$
  select corps from public.profiles
   where id = auth.uid() and role = 'forces_ordre' and grade = 'chef' and corps is not null;
$$;

create or replace function private.require_admin_or_chief() returns uuid
language plpgsql set search_path = public, private as $$
declare v uuid := private.require_login();
begin
  if not (private.is_main_admin() or private.my_chief_corps() is not null) then
    raise exception 'Accès réservé aux chefs des forces de l''ordre et à l''administrateur.' using errcode = '42501';
  end if;
  return v;
end $$;

grant execute on function private.is_main_admin() to anon, authenticated;

-- ---------------------------------------------------------------------
--  Forces de l'ordre : fonctions publiques
-- ---------------------------------------------------------------------

-- L'administrateur crée un NOUVEAU compte de chef pour un corps.
create or replace function public.admin_create_chief(p_nom text, p_prenom text, p_password text, p_corps text)
returns jsonb
language plpgsql security definer set search_path = public, extensions, private, auth as $$
declare
  v_uid uuid := private.require_admin();
  v_nom text := btrim(coalesce(p_nom, '')); v_prenom text := btrim(coalesce(p_prenom, ''));
  v_nk text; v_pk text; v_id uuid; v_code text;
begin
  if p_corps not in ('gendarmerie', 'police_nationale', 'police_municipale') then
    raise exception 'Choisissez un corps : gendarmerie, police nationale ou police municipale.';
  end if;
  perform private.check_identity(v_nom, v_prenom);
  perform private.check_password(p_password);
  v_nk := private.norm_key(v_nom); v_pk := private.norm_key(v_prenom);
  if private.is_reserved_identity(v_nk, v_pk) then raise exception 'Ce nom RP est réservé.'; end if;
  if exists (select 1 from public.profiles where nom_key = v_nk and prenom_key = v_pk) then
    raise exception 'Une personne porte déjà ce nom et ce prénom RP.';
  end if;
  begin
    v_id := private.create_auth_user(v_nom, v_prenom, p_password);
  exception when unique_violation then
    raise exception 'Une personne porte déjà ce nom et ce prénom RP.';
  end;
  update public.profiles set role = 'forces_ordre', corps = p_corps, grade = 'chef' where id = v_id;
  v_code := private.issue_recovery_code(v_id);
  perform private.log_action('force.create_chief', 'profile', v_id, null,
    format('%s a créé le compte de %s %s (%s)', private.display_name(v_uid),
           initcap(lower(v_prenom)), initcap(lower(v_nom)), private.grade_label(p_corps, 'chef')),
    jsonb_build_object('corps', p_corps));
  return jsonb_build_object('id', v_id, 'recovery_code', v_code);
end $$;

-- L'administrateur place un compte existant (client, ou ancien « forces de l'ordre ») dans un corps avec un grade.
create or replace function public.admin_set_force_member(p_user_id uuid, p_corps text, p_grade text)
returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_admin(); v_t public.profiles;
begin
  if p_corps not in ('gendarmerie', 'police_nationale', 'police_municipale') then
    raise exception 'Choisissez un corps : gendarmerie, police nationale ou police municipale.';
  end if;
  if p_grade not in ('chef', 'agent') then raise exception 'Grade invalide.'; end if;
  select * into v_t from public.profiles where id = p_user_id for update;
  if not found then raise exception 'Compte introuvable.'; end if;
  if v_t.is_main_admin then raise exception 'Ce compte ne peut pas être modifié.' using errcode = '42501'; end if;
  if v_t.role not in ('client', 'forces_ordre') then
    raise exception 'Cette personne fait partie du personnel de la fourrière : retirez-la d''abord du personnel.';
  end if;
  update public.profiles set role = 'forces_ordre', corps = p_corps, grade = p_grade where id = p_user_id;
  perform private.log_action('force.set', 'profile', p_user_id, null,
    format('%s a nommé %s %s : %s', private.display_name(v_uid), v_t.prenom, v_t.nom, private.grade_label(p_corps, p_grade)),
    jsonb_build_object('corps', p_corps, 'grade', p_grade));
  perform private.notify_user(p_user_id, 'staff', 'Forces de l''ordre',
    'Vous êtes maintenant : ' || private.grade_label(p_corps, p_grade) || '.',
    case when p_grade = 'chef' then '#/equipe' else '#/saisies' end);
end $$;

-- Recherche d'un compte client à recruter (nom OU prénom, 2 lettres minimum). Chefs et administrateur.
create or replace function public.force_search_candidates(p_term text)
returns table (id uuid, nom text, prenom text)
language plpgsql stable security definer set search_path = public, private as $$
declare v_k text := private.norm_key(p_term);
begin
  perform private.require_admin_or_chief();
  if char_length(v_k) < 2 then return; end if;
  return query
    select p.id, p.nom, p.prenom from public.profiles p
     where p.role = 'client'
       and (p.nom_key like '%' || v_k || '%' or p.prenom_key like '%' || v_k || '%'
            or (p.prenom_key || ' ' || p.nom_key) like '%' || v_k || '%')
     order by p.nom, p.prenom limit 15;
end $$;

-- Un chef ajoute un compte existant comme agent de SON corps.
create or replace function public.force_add_agent(p_user_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_login(); v_corps text := private.my_chief_corps(); v_t public.profiles;
begin
  if v_corps is null then raise exception 'Accès réservé aux chefs des forces de l''ordre.' using errcode = '42501'; end if;
  select * into v_t from public.profiles where id = p_user_id for update;
  if not found then raise exception 'Compte introuvable.'; end if;
  if v_t.role <> 'client' then raise exception 'Cette personne n''est pas un simple compte client.'; end if;
  update public.profiles set role = 'forces_ordre', corps = v_corps, grade = 'agent' where id = p_user_id;
  perform private.log_action('force.add_agent', 'profile', p_user_id, null,
    format('%s a ajouté %s %s (%s)', private.display_name(v_uid), v_t.prenom, v_t.nom, private.grade_label(v_corps, 'agent')),
    jsonb_build_object('corps', v_corps));
  perform private.notify_user(p_user_id, 'staff', 'Vous rejoignez les forces de l''ordre',
    'Vous êtes maintenant : ' || private.grade_label(v_corps, 'agent') || '.', '#/saisies');
end $$;

-- Retire un membre des forces de l'ordre : l'administrateur (tout le monde) ou un chef (agents de son corps).
create or replace function public.force_remove_member(p_user_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_admin_or_chief(); v_corps text := private.my_chief_corps(); v_t public.profiles;
begin
  select * into v_t from public.profiles where id = p_user_id and role = 'forces_ordre' for update;
  if not found then raise exception 'Compte introuvable.'; end if;
  if p_user_id = v_uid then raise exception 'Vous ne pouvez pas vous retirer vous-même.'; end if;
  if not private.is_main_admin() then
    if v_t.corps is distinct from v_corps then raise exception 'Cette personne n''appartient pas à votre corps.' using errcode = '42501'; end if;
    if v_t.grade = 'chef' then raise exception 'Seul l''administrateur peut retirer un chef.' using errcode = '42501'; end if;
  end if;
  update public.profiles set role = 'client' where id = p_user_id;
  perform private.log_action('force.remove', 'profile', p_user_id, null,
    format('%s a retiré %s %s des forces de l''ordre (%s)', private.display_name(v_uid), v_t.prenom, v_t.nom, private.grade_label(v_t.corps, v_t.grade)));
  perform private.notify_user(p_user_id, 'staff', 'Fin de vos fonctions',
    'Vous ne faites plus partie des forces de l''ordre.', '#/compte');
end $$;

-- Liste : l'administrateur voit tout le monde, un chef voit son corps.
create or replace function public.list_force_members()
returns table (id uuid, nom text, prenom text, corps text, grade text, created_at timestamptz, last_seen_at timestamptz)
language plpgsql stable security definer set search_path = public, private as $$
declare v_corps text := private.my_chief_corps();
begin
  perform private.require_admin_or_chief();
  return query
    select p.id, p.nom, p.prenom, p.corps, p.grade, p.created_at, p.last_seen_at
      from public.profiles p
     where p.role = 'forces_ordre' and (private.is_main_admin() or p.corps = v_corps)
     order by p.corps nulls last, (p.grade = 'chef') desc, p.nom, p.prenom;
end $$;

-- ---------------------------------------------------------------------
--  Saisies : trois demandeurs (gendarmerie, police nationale, police municipale)
-- ---------------------------------------------------------------------
create or replace function public.create_seizure(p_plate text, p_model text, p_color text, p_agency text) returns uuid
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_staff(); v_name text := private.display_name(v_uid);
  v_plate text := upper(btrim(coalesce(p_plate, ''))); v_key text; v_model text := btrim(coalesce(p_model, '')); v_color text := btrim(coalesce(p_color, ''));
  v_id uuid;
begin
  if char_length(v_plate) < 2 then raise exception 'Le numéro de plaque est obligatoire.'; end if;
  if v_model = '' then raise exception 'Le modèle est obligatoire.'; end if;
  if v_color = '' then raise exception 'La couleur est obligatoire.'; end if;
  if p_agency not in ('police_nationale', 'police_municipale', 'gendarmerie') then
    raise exception 'Indiquez qui a demandé la saisie : gendarmerie, police nationale ou police municipale.';
  end if;
  v_key := regexp_replace(v_plate, '[^A-Z0-9]', '', 'g');
  if exists (select 1 from public.seizures where plate_key = v_key and status = 'en_cours') then
    raise exception 'Une saisie est déjà en cours pour cette plaque.';
  end if;
  insert into public.seizures (plate, plate_key, model, color, agency, created_by, created_by_name)
  values (v_plate, v_key, v_model, v_color, p_agency, v_uid, v_name) returning id into v_id;
  perform private.log_action('seizure.create', 'seizure', v_id, null,
    format('%s a enregistré une saisie (%s) pour %s (%s, %s)', v_name, private.corps_label(p_agency), v_plate, v_model, v_color));
  perform private.notify_roles(array['forces_ordre'], 'seizure', 'Nouvelle saisie enregistrée',
    format('%s — %s (%s), demandée par : %s', v_plate, v_model, v_color, private.corps_label(p_agency)), '#/saisies');
  return v_id;
end $$;

create or replace function public.get_seizure_stats() returns jsonb
language plpgsql stable security definer set search_path = public, private as $$
declare v_today date := (now() at time zone 'Europe/Paris')::date; v_daily jsonb;
begin
  perform private.require_police_or_staff();
  select coalesce(jsonb_agg(jsonb_build_object('day', to_char(d.day, 'YYYY-MM-DD'), 'created', coalesce(c.n, 0), 'recovered', coalesce(r.n, 0)) order by d.day), '[]'::jsonb)
    into v_daily
    from (select generate_series((v_today - 29)::timestamp, v_today::timestamp, interval '1 day')::date as day) d
    left join (select (created_at at time zone 'Europe/Paris')::date as day, count(*) as n from public.seizures group by 1) c on c.day = d.day
    left join (select (recovered_at at time zone 'Europe/Paris')::date as day, count(*) as n from public.seizures where recovered_at is not null group by 1) r on r.day = d.day;
  return jsonb_build_object(
    'total', (select count(*) from public.seizures),
    'en_cours', (select count(*) from public.seizures where status = 'en_cours'),
    'recuperees', (select count(*) from public.seizures where status = 'recuperee'),
    'police_nationale', (select count(*) from public.seizures where agency = 'police_nationale'),
    'police_municipale', (select count(*) from public.seizures where agency = 'police_municipale'),
    'gendarmerie', (select count(*) from public.seizures where agency = 'gendarmerie'),
    'today', (select count(*) from public.seizures where (created_at at time zone 'Europe/Paris')::date = v_today),
    'daily', v_daily);
end $$;

-- ---------------------------------------------------------------------
--  2) PARTENARIATS
-- ---------------------------------------------------------------------
create table if not exists public.partnerships (
  id               uuid primary key default gen_random_uuid(),
  applicant_id     uuid references public.profiles (id) on delete set null,
  applicant_name   text not null,
  company_name     text not null check (char_length(btrim(company_name)) between 2 and 80),
  company_key      text not null,
  activity         text not null check (char_length(btrim(activity)) between 2 and 100),
  plans            text not null check (char_length(btrim(plans)) between 10 and 2000),
  contact_rp       text check (contact_rp is null or char_length(contact_rp) <= 60),
  status           text not null default 'en_attente'
                   check (status in ('en_attente', 'acceptee', 'refusee', 'annulee', 'terminee')),
  admin_note       text check (admin_note is null or char_length(admin_note) <= 500),
  created_at       timestamptz not null default now(),
  decided_at       timestamptz,
  decided_by_name  text
);
-- Une entreprise ne peut avoir qu'une demande en attente ou acceptée à la fois.
create unique index if not exists partnerships_company_active_uidx
  on public.partnerships (company_key) where status in ('en_attente', 'acceptee');
create index if not exists partnerships_applicant_idx on public.partnerships (applicant_id, created_at desc);
create index if not exists partnerships_status_idx on public.partnerships (status, created_at desc);

create table if not exists public.partner_code_requests (
  id               uuid primary key default gen_random_uuid(),
  partnership_id   uuid not null references public.partnerships (id) on delete cascade,
  requester_id     uuid references public.profiles (id) on delete set null,
  requester_name   text not null,
  percent          integer not null check (percent between 1 and 100),
  scope            text not null default 'tous' check (scope in ('fourriere', 'vente', 'tous')),
  proposed_amount  numeric(14, 2) not null check (proposed_amount >= 0),
  wanted_code      text check (wanted_code is null or char_length(wanted_code) <= 24),
  reason           text check (reason is null or char_length(reason) <= 500),
  status           text not null default 'en_attente'
                   check (status in ('en_attente', 'acceptee', 'payee', 'refusee', 'annulee')),
  -- Renseignés par l'administrateur à l'acceptation :
  code_id          uuid references public.discount_codes (id) on delete set null,
  code             text,
  final_amount     numeric(14, 2) check (final_amount is null or final_amount >= 0),
  admin_note       text check (admin_note is null or char_length(admin_note) <= 500),
  created_at       timestamptz not null default now(),
  decided_at       timestamptz,
  decided_by_name  text,
  paid_at          timestamptz
);
create index if not exists partner_code_requests_partnership_idx on public.partner_code_requests (partnership_id, created_at desc);
create index if not exists partner_code_requests_status_idx on public.partner_code_requests (status, created_at desc);
create index if not exists partner_code_requests_requester_idx on public.partner_code_requests (requester_id);

-- Sécurité : lecture seule depuis le navigateur ; le demandeur voit les siennes, l'administrateur tout.
alter table public.partnerships           enable row level security;
alter table public.partner_code_requests  enable row level security;
revoke all on public.partnerships, public.partner_code_requests from anon, authenticated;
grant select on public.partnerships, public.partner_code_requests to authenticated;

drop policy if exists partnerships_select on public.partnerships;
create policy partnerships_select on public.partnerships for select to authenticated
  using (applicant_id = (select auth.uid()) or private.is_main_admin());

drop policy if exists partner_code_requests_select on public.partner_code_requests;
create policy partner_code_requests_select on public.partner_code_requests for select to authenticated
  using (requester_id = (select auth.uid()) or private.is_main_admin());

-- Temps réel pour ces deux tables
do $$
declare t text;
begin
  foreach t in array array['partnerships', 'partner_code_requests'] loop
    if not exists (select 1 from pg_publication_tables
                    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
exception when others then
  raise notice 'Temps réel non activé pour les partenariats (%). Ce n''est pas bloquant : le site se rafraîchit aussi seul.', sqlerrm;
end $$;

-- Une demande de partenariat (tout utilisateur connecté)
create or replace function public.submit_partnership(p_company text, p_activity text, p_plans text, p_contact text default null)
returns uuid
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_login(); v_name text := private.display_name(v_uid);
  v_company text := btrim(coalesce(p_company, '')); v_activity text := btrim(coalesce(p_activity, ''));
  v_plans text := btrim(coalesce(p_plans, '')); v_contact text := nullif(btrim(coalesce(p_contact, '')), '');
  v_key text; v_id uuid;
begin
  if char_length(v_company) < 2 or char_length(v_company) > 80 then raise exception 'Le nom de l''entreprise doit faire entre 2 et 80 caractères.'; end if;
  if char_length(v_activity) < 2 or char_length(v_activity) > 100 then raise exception 'Indiquez le type d''activité de l''entreprise (2 à 100 caractères).'; end if;
  if char_length(v_plans) < 10 then raise exception 'Expliquez ce que vous comptez faire avec ce partenariat (10 caractères minimum).'; end if;
  if char_length(v_plans) > 2000 then raise exception 'Texte trop long (2000 caractères maximum).'; end if;
  if v_contact is not null and char_length(v_contact) > 60 then raise exception 'Contact trop long (60 caractères maximum).'; end if;
  v_key := private.norm_key(v_company);
  if v_key = '' then raise exception 'Nom d''entreprise invalide.'; end if;
  if (select count(*) from public.partnerships where applicant_id = v_uid and status = 'en_attente') >= 3 then
    raise exception 'Vous avez déjà 3 demandes en attente : patientez qu''elles soient traitées.';
  end if;
  begin
    insert into public.partnerships (applicant_id, applicant_name, company_name, company_key, activity, plans, contact_rp)
    values (v_uid, v_name, v_company, v_key, v_activity, v_plans, v_contact) returning id into v_id;
  exception when unique_violation then
    raise exception 'Une demande est déjà en cours, ou un partenariat déjà accepté, pour cette entreprise.';
  end;
  perform private.log_action('partnership.submit', 'partnership', v_id, null,
    format('%s a demandé un partenariat pour « %s »', v_name, v_company));
  perform private.notify_roles(array['admin'], 'partnership', 'Nouvelle demande de partenariat',
    format('%s — %s (par %s)', v_company, v_activity, v_name), '#/admin/partenariats');
  return v_id;
end $$;

create or replace function public.cancel_partnership(p_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_login(); v_p public.partnerships;
begin
  select * into v_p from public.partnerships where id = p_id and applicant_id = v_uid for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_p.status <> 'en_attente' then raise exception 'Seule une demande en attente peut être annulée.'; end if;
  update public.partnerships set status = 'annulee', decided_at = now() where id = p_id;
end $$;

create or replace function public.admin_decide_partnership(p_id uuid, p_accept boolean, p_note text default null)
returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid);
  v_p public.partnerships; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if v_note is not null and char_length(v_note) > 500 then raise exception 'Note trop longue (500 caractères maximum).'; end if;
  select * into v_p from public.partnerships where id = p_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_p.status <> 'en_attente' then raise exception 'Cette demande a déjà été traitée.'; end if;
  update public.partnerships
     set status = case when p_accept then 'acceptee' else 'refusee' end,
         admin_note = v_note, decided_at = now(), decided_by_name = v_name
   where id = p_id;
  perform private.log_action('partnership.decide', 'partnership', p_id, null,
    format('%s a %s le partenariat « %s »', v_name, case when p_accept then 'accepté' else 'refusé' end, v_p.company_name));
  perform private.notify_user(v_p.applicant_id, 'partnership',
    case when p_accept then 'Partenariat accepté' else 'Partenariat refusé' end,
    case when p_accept then format('« %s » est partenaire : vous pouvez demander des codes de réduction.', v_p.company_name)
         else format('Votre demande pour « %s » a été refusée.%s', v_p.company_name, coalesce(' ' || v_note, '')) end,
    '#/partenariat');
end $$;

-- Met fin à un partenariat : ses demandes de code en cours sont annulées, ses codes désactivés.
create or replace function public.admin_end_partnership(p_id uuid, p_note text default null) returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid);
  v_p public.partnerships; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if v_note is not null and char_length(v_note) > 500 then raise exception 'Note trop longue (500 caractères maximum).'; end if;
  select * into v_p from public.partnerships where id = p_id for update;
  if not found then raise exception 'Partenariat introuvable.'; end if;
  if v_p.status <> 'acceptee' then raise exception 'Seul un partenariat accepté peut être terminé.'; end if;
  update public.discount_codes set active = false
   where id in (select code_id from public.partner_code_requests where partnership_id = p_id and code_id is not null);
  update public.partner_code_requests set status = 'annulee', decided_at = coalesce(decided_at, now())
   where partnership_id = p_id and status in ('en_attente', 'acceptee');
  update public.partnerships set status = 'terminee', admin_note = coalesce(v_note, admin_note), decided_at = now(), decided_by_name = v_name
   where id = p_id;
  perform private.log_action('partnership.end', 'partnership', p_id, null,
    format('%s a mis fin au partenariat « %s »', v_name, v_p.company_name));
  perform private.notify_user(v_p.applicant_id, 'partnership', 'Partenariat terminé',
    format('Le partenariat « %s » est terminé : ses codes de réduction sont désactivés.', v_p.company_name), '#/partenariat');
end $$;

-- ---------------------------------------------------------------------
--  3) CODES DE RÉDUCTION DES PARTENAIRES
-- ---------------------------------------------------------------------

-- Le gérant d'une entreprise partenaire demande un code.
create or replace function public.request_partner_code(
  p_partnership_id uuid, p_percent integer, p_scope text, p_proposed_amount numeric,
  p_wanted_code text default null, p_reason text default null)
returns uuid
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_login(); v_name text := private.display_name(v_uid);
  v_p public.partnerships; v_code text := nullif(private.norm_code(coalesce(p_wanted_code, '')), '');
  v_reason text := nullif(btrim(coalesce(p_reason, '')), ''); v_id uuid;
begin
  select * into v_p from public.partnerships where id = p_partnership_id and applicant_id = v_uid;
  if not found then raise exception 'Partenariat introuvable.'; end if;
  if v_p.status <> 'acceptee' then raise exception 'Votre partenariat doit être accepté pour demander un code.'; end if;
  if p_percent is null or p_percent not between 1 and 100 then raise exception 'La réduction doit être comprise entre 1 et 100 %%.'; end if;
  if p_scope not in ('fourriere', 'vente', 'tous') then raise exception 'Portée invalide.'; end if;
  if p_proposed_amount is null or p_proposed_amount < 0 or p_proposed_amount > 1000000000 then
    raise exception 'Indiquez le montant en argent RP que vous proposez (0 ou plus).';
  end if;
  if v_code is not null and v_code !~ '^[A-Z0-9][A-Z0-9_-]{2,23}$' then
    raise exception 'Code souhaité invalide : 3 à 24 caractères (lettres, chiffres, tirets), sans espace ni accent.';
  end if;
  if v_reason is not null and char_length(v_reason) > 500 then raise exception 'Texte trop long (500 caractères maximum).'; end if;
  if (select count(*) from public.partner_code_requests where requester_id = v_uid and status in ('en_attente', 'acceptee')) >= 5 then
    raise exception 'Vous avez déjà 5 demandes en cours : patientez qu''elles soient traitées.';
  end if;
  insert into public.partner_code_requests (partnership_id, requester_id, requester_name, percent, scope, proposed_amount, wanted_code, reason)
  values (p_partnership_id, v_uid, v_name, p_percent, p_scope, p_proposed_amount, v_code, v_reason) returning id into v_id;
  perform private.log_action('partner_code.request', 'partner_code_request', v_id, null,
    format('%s (%s) a demandé un code −%s %% contre %s', v_name, v_p.company_name, p_percent, private.fmt_money(p_proposed_amount)));
  perform private.notify_roles(array['admin'], 'partnership', 'Demande de code de réduction',
    format('%s : −%s %% contre %s', v_p.company_name, p_percent, private.fmt_money(p_proposed_amount)), '#/admin/partenariats');
  return v_id;
end $$;

create or replace function public.cancel_code_request(p_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_login(); v_r public.partner_code_requests;
begin
  select * into v_r from public.partner_code_requests where id = p_id and requester_id = v_uid for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_r.status <> 'en_attente' then raise exception 'Seule une demande en attente peut être annulée.'; end if;
  update public.partner_code_requests set status = 'annulee', decided_at = now() where id = p_id;
end $$;

-- L'administrateur accepte : le code est créé mais reste INACTIF jusqu'à la confirmation du paiement RP.
create or replace function public.admin_accept_code_request(
  p_id uuid, p_code text default null, p_final_amount numeric default null, p_max_uses integer default null,
  p_expires_at timestamptz default null, p_once_per_client boolean default true, p_note text default null)
returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid);
  v_r public.partner_code_requests; v_p public.partnerships;
  v_code text; v_amount numeric; v_note text := nullif(btrim(coalesce(p_note, '')), ''); v_cid uuid;
begin
  select * into v_r from public.partner_code_requests where id = p_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_r.status <> 'en_attente' then raise exception 'Cette demande a déjà été traitée.'; end if;
  select * into v_p from public.partnerships where id = v_r.partnership_id;
  if v_p.status <> 'acceptee' then raise exception 'Ce partenariat n''est plus actif.'; end if;
  v_code := private.norm_code(coalesce(nullif(btrim(coalesce(p_code, '')), ''), v_r.wanted_code,
                              upper(substr(regexp_replace(v_p.company_key, '[^a-z0-9]', '', 'g'), 1, 10)) || v_r.percent::text));
  if v_code !~ '^[A-Z0-9][A-Z0-9_-]{2,23}$' then
    raise exception 'Code invalide : 3 à 24 caractères (lettres, chiffres, tirets), sans espace ni accent.';
  end if;
  v_amount := coalesce(p_final_amount, v_r.proposed_amount);
  if v_amount < 0 or v_amount > 1000000000 then raise exception 'Montant invalide.'; end if;
  if p_max_uses is not null and p_max_uses not between 1 and 100000 then raise exception 'Le nombre d''utilisations doit être compris entre 1 et 100000.'; end if;
  if p_expires_at is not null and p_expires_at <= now() then raise exception 'La date de fin doit être dans le futur.'; end if;
  if v_note is not null and char_length(v_note) > 500 then raise exception 'Note trop longue (500 caractères maximum).'; end if;
  begin
    insert into public.discount_codes (code, percent, scope, max_uses, once_per_client, expires_at, active, note, created_by, created_by_name)
    values (v_code, v_r.percent, v_r.scope, p_max_uses, coalesce(p_once_per_client, true), p_expires_at, false,
            left('Partenaire : ' || v_p.company_name, 200), v_uid, v_name)
    returning id into v_cid;
  exception when unique_violation then
    raise exception 'Ce code existe déjà : choisissez-en un autre.';
  end;
  update public.partner_code_requests
     set status = 'acceptee', code_id = v_cid, code = v_code, final_amount = v_amount, admin_note = v_note,
         decided_at = now(), decided_by_name = v_name
   where id = p_id;
  perform private.log_action('partner_code.accept', 'partner_code_request', p_id, null,
    format('%s a accepté le code %s (−%s %%) de « %s » contre %s (en attente de paiement)', v_name, v_code, v_r.percent, v_p.company_name, private.fmt_money(v_amount)));
  perform private.notify_user(v_r.requester_id, 'partnership', 'Code de réduction accepté',
    format('Réglez %s en argent RP : le code s''activera dès que le paiement sera confirmé.', private.fmt_money(v_amount)), '#/partenariat');
end $$;

-- Paiement RP reçu : le code devient actif.
create or replace function public.admin_confirm_code_payment(p_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid); v_r public.partner_code_requests;
begin
  select * into v_r from public.partner_code_requests where id = p_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_r.status <> 'acceptee' or v_r.code_id is null then raise exception 'Cette demande n''attend pas de paiement.'; end if;
  update public.discount_codes set active = true where id = v_r.code_id;
  update public.partner_code_requests set status = 'payee', paid_at = now() where id = p_id;
  perform private.log_action('partner_code.paid', 'partner_code_request', p_id, null,
    format('%s a confirmé le paiement de %s : le code %s est actif', v_name, private.fmt_money(v_r.final_amount), v_r.code));
  perform private.notify_user(v_r.requester_id, 'partnership', 'Code de réduction activé',
    format('Paiement reçu : votre code %s est maintenant actif.', v_r.code), '#/partenariat');
end $$;

-- Refus (ou annulation d'une demande acceptée mais non payée : le code inactif est supprimé).
create or replace function public.admin_refuse_code_request(p_id uuid, p_note text default null) returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid);
  v_r public.partner_code_requests; v_note text := nullif(btrim(coalesce(p_note, '')), '');
begin
  if v_note is not null and char_length(v_note) > 500 then raise exception 'Note trop longue (500 caractères maximum).'; end if;
  select * into v_r from public.partner_code_requests where id = p_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_r.status not in ('en_attente', 'acceptee') then raise exception 'Cette demande ne peut plus être refusée.'; end if;
  if v_r.status = 'acceptee' and v_r.code_id is not null then
    delete from public.discount_codes where id = v_r.code_id and not active
      and not exists (select 1 from public.discount_redemptions where code_id = v_r.code_id);
  end if;
  update public.partner_code_requests
     set status = 'refusee', admin_note = v_note, decided_at = now(), decided_by_name = v_name, code_id = null
   where id = p_id;
  perform private.log_action('partner_code.refuse', 'partner_code_request', p_id, null,
    format('%s a refusé la demande de code de %s', v_name, v_r.requester_name));
  perform private.notify_user(v_r.requester_id, 'partnership', 'Demande de code refusée',
    'Votre demande de code de réduction a été refusée.' || coalesce(' ' || v_note, ''), '#/partenariat');
end $$;

-- Utilisation des codes d'un partenaire (compteurs seulement, jamais les noms des clients).
create or replace function public.my_partner_code_uses()
returns table (request_id uuid, uses integer, used_count integer, state text)
language plpgsql stable security definer set search_path = public, private as $$
declare v_uid uuid := private.require_login();
begin
  return query
    select r.id,
           (select count(*)::integer from public.discount_redemptions x where x.code_id = r.code_id and x.status in ('appliquee', 'utilisee')),
           (select count(*)::integer from public.discount_redemptions x where x.code_id = r.code_id and x.status = 'utilisee'),
           case when d.id is null then null
                when not d.active then 'desactive'
                when d.expires_at is not null and d.expires_at <= now() then 'expire'
                when d.max_uses is not null and (select count(*) from public.discount_redemptions x
                       where x.code_id = d.id and x.status in ('appliquee', 'utilisee')) >= d.max_uses then 'epuise'
                else 'actif' end
      from public.partner_code_requests r
      left join public.discount_codes d on d.id = r.code_id
     where r.requester_id = v_uid and r.code_id is not null;
end $$;

-- Garde-fous sur les codes promo liés à un partenaire (un gérant ne peut ni activer un code
-- non payé, ni supprimer le code d'un partenaire).
create or replace function public.set_discount_code_active(p_id uuid, p_active boolean) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_manager(); v_d public.discount_codes;
begin
  if coalesce(p_active, false) and exists (select 1 from public.partner_code_requests where code_id = p_id and status = 'acceptee') then
    raise exception 'Ce code attend le paiement RP du partenaire : il s''active depuis la page Partenariats.';
  end if;
  if coalesce(p_active, false) and exists (select 1 from public.partner_code_requests r join public.partnerships p on p.id = r.partnership_id
                                            where r.code_id = p_id and p.status <> 'acceptee') then
    raise exception 'Le partenariat de ce code est terminé : le code ne peut pas être réactivé.';
  end if;
  update public.discount_codes set active = coalesce(p_active, false) where id = p_id returning * into v_d;
  if not found then raise exception 'Code introuvable.'; end if;
  perform private.log_action('discount.toggle', 'discount_code', p_id, null,
    format('%s a %s le code promo %s', private.display_name(v_uid), case when v_d.active then 'réactivé' else 'désactivé' end, v_d.code));
end $$;

create or replace function public.delete_discount_code(p_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_manager(); v_d public.discount_codes;
begin
  select * into v_d from public.discount_codes where id = p_id for update;
  if not found then raise exception 'Code introuvable.'; end if;
  if exists (select 1 from public.discount_redemptions where code_id = p_id) then
    raise exception 'Ce code a déjà été utilisé : désactivez-le plutôt que de le supprimer.';
  end if;
  if exists (select 1 from public.partner_code_requests where code_id = p_id) then
    raise exception 'Ce code appartient à un partenaire : désactivez-le, ou refusez la demande depuis la page Partenariats.';
  end if;
  delete from public.discount_codes where id = p_id;
  perform private.log_action('discount.delete', 'discount_code', p_id, null,
    format('%s a supprimé le code promo %s', private.display_name(v_uid), v_d.code));
end $$;

-- ---------------------------------------------------------------------
--  Droits d'exécution des nouvelles fonctions : connecté uniquement
-- ---------------------------------------------------------------------
do $$
declare
  r record;
  fn_auth constant text[] := array[
    'admin_create_chief', 'admin_set_force_member', 'force_search_candidates', 'force_add_agent',
    'force_remove_member', 'list_force_members', 'create_seizure', 'get_seizure_stats',
    'submit_partnership', 'cancel_partnership', 'admin_decide_partnership', 'admin_end_partnership',
    'request_partner_code', 'cancel_code_request', 'admin_accept_code_request',
    'admin_confirm_code_payment', 'admin_refuse_code_request', 'my_partner_code_uses',
    'set_discount_code_active', 'delete_discount_code'];
begin
  for r in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname = any (fn_auth) loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
end $$;

notify pgrst, 'reload schema';
