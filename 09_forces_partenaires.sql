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
--  3. Codes de réduction : l'administrateur choisit, partenaire par partenaire,
--     s'il peut en demander. Une entreprise partenaire demande un code ;
--     l'administrateur l'accepte contre de l'argent RP, puis confirme le
--     paiement : le code ne devient actif qu'à ce moment-là.
--  4. Conversation partenaire ↔ administrateur, ouverte à l'acceptation.
--  5. Achat d'un véhicule : la conversation de l'acheteur reste ouverte pour la
--     livraison ; la fourrière la ferme quand le véhicule est remis en jeu.
--  6. Pages publiques des partenaires (gérées par chaque partenaire).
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
  codes_allowed    boolean not null default false,   -- l'administrateur choisit si ce partenaire peut demander des codes
  admin_note       text check (admin_note is null or char_length(admin_note) <= 500),
  created_at       timestamptz not null default now(),
  decided_at       timestamptz,
  decided_by_name  text
);
-- Mise à jour d'une base existante : les partenaires déjà acceptés gardent le droit de demander des codes.
do $$
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'partnerships' and column_name = 'codes_allowed') then
    alter table public.partnerships add column codes_allowed boolean not null default false;
    update public.partnerships set codes_allowed = true where status = 'acceptee';
  end if;
end $$;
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

-- Ancienne version (3 paramètres) remplacée par la version avec le choix des codes.
drop function if exists public.admin_decide_partnership(uuid, boolean, text);
create or replace function public.admin_decide_partnership(p_id uuid, p_accept boolean, p_note text default null, p_allow_codes boolean default false)
returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid);
  v_p public.partnerships; v_note text := nullif(btrim(coalesce(p_note, '')), ''); v_conv uuid;
begin
  if v_note is not null and char_length(v_note) > 500 then raise exception 'Note trop longue (500 caractères maximum).'; end if;
  select * into v_p from public.partnerships where id = p_id for update;
  if not found then raise exception 'Demande introuvable.'; end if;
  if v_p.status <> 'en_attente' then raise exception 'Cette demande a déjà été traitée.'; end if;
  update public.partnerships
     set status = case when p_accept then 'acceptee' else 'refusee' end,
         codes_allowed = case when p_accept then coalesce(p_allow_codes, false) else false end,
         admin_note = v_note, decided_at = now(), decided_by_name = v_name
   where id = p_id;
  if p_accept then
    -- Page publique (non publiée tant que le partenaire ne l'a pas décidé) et conversation avec l'administrateur
    insert into public.partner_pages (partnership_id, display_name) values (p_id, v_p.company_name)
    on conflict (partnership_id) do nothing;
    v_conv := private.open_partner_conversation(p_id);
    perform private.post_system_message(v_conv,
      case when coalesce(p_allow_codes, false)
           then 'Partenariat accepté. Vous pouvez demander des codes de réduction depuis la page « Partenariat », et personnaliser votre page publique.'
           else 'Partenariat accepté. Vous pouvez personnaliser votre page publique depuis la page « Partenariat ». Les codes de réduction ne sont pas activés pour le moment : demandez-les ici si vous en avez besoin.' end);
  end if;
  perform private.log_action('partnership.decide', 'partnership', p_id, null,
    format('%s a %s le partenariat « %s »%s', v_name, case when p_accept then 'accepté' else 'refusé' end, v_p.company_name,
           case when p_accept then case when coalesce(p_allow_codes, false) then ' (codes autorisés)' else ' (codes non autorisés)' end else '' end));
  perform private.notify_user(v_p.applicant_id, 'partnership',
    case when p_accept then 'Partenariat accepté' else 'Partenariat refusé' end,
    case when p_accept then format('« %s » est partenaire. Une conversation avec l''administrateur est ouverte.', v_p.company_name)
         else format('Votre demande pour « %s » a été refusée.%s', v_p.company_name, coalesce(' ' || v_note, '')) end,
    case when p_accept then '#/messages/' || v_conv else '#/partenariat' end, v_conv);
end $$;

-- L'administrateur autorise ou retire le droit de demander des codes de réduction.
create or replace function public.admin_set_partner_codes(p_id uuid, p_allow boolean) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid); v_p public.partnerships; v_conv uuid;
begin
  select * into v_p from public.partnerships where id = p_id for update;
  if not found then raise exception 'Partenariat introuvable.'; end if;
  if v_p.status <> 'acceptee' then raise exception 'Ce partenariat n''est pas actif.'; end if;
  update public.partnerships set codes_allowed = coalesce(p_allow, false) where id = p_id;
  select id into v_conv from public.conversations where partnership_id = p_id and type = 'partenariat' and status = 'ouverte';
  if v_conv is not null then
    perform private.post_system_message(v_conv, case when coalesce(p_allow, false)
      then 'Les demandes de codes de réduction sont maintenant autorisées pour votre entreprise.'
      else 'Les demandes de codes de réduction ne sont plus autorisées pour votre entreprise. Vos codes déjà actifs restent valables.' end);
  end if;
  perform private.log_action('partnership.codes', 'partnership', p_id, null,
    format('%s a %s les codes de réduction pour « %s »', v_name, case when coalesce(p_allow, false) then 'autorisé' else 'retiré' end, v_p.company_name));
  perform private.notify_user(v_p.applicant_id, 'partnership',
    case when coalesce(p_allow, false) then 'Codes de réduction autorisés' else 'Codes de réduction non autorisés' end,
    format('Partenariat « %s »', v_p.company_name), '#/partenariat', v_conv);
end $$;

-- Met fin à un partenariat : ses demandes de code en cours sont annulées, ses codes désactivés.
create or replace function public.admin_end_partnership(p_id uuid, p_note text default null) returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_admin(); v_name text := private.display_name(v_uid);
  v_p public.partnerships; v_note text := nullif(btrim(coalesce(p_note, '')), ''); r record;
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
  for r in select id from public.conversations where partnership_id = p_id and type = 'partenariat' and status = 'ouverte' loop
    perform private.close_conv(r.id, v_uid, 'Le partenariat est terminé : la conversation est fermée.');
  end loop;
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
  if not v_p.codes_allowed then
    raise exception 'Les codes de réduction ne sont pas activés pour votre entreprise. Écrivez à l''administrateur dans la conversation du partenariat.';
  end if;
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
--  4) CONVERSATION PARTENAIRE ↔ ADMINISTRATEUR
--     Une conversation s'ouvre automatiquement quand un partenariat est accepté.
--     Elle n'est visible que du partenaire et de l'administrateur.
-- ---------------------------------------------------------------------
alter table public.conversations alter column vehicle_id drop not null;
alter table public.conversations add column if not exists partnership_id uuid references public.partnerships (id) on delete cascade;
alter table public.conversations add column if not exists title text;

do $$
declare c record;
begin
  for c in select conname from pg_constraint
            where conrelid = 'public.conversations'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) ilike '%''claim''%' loop
    execute format('alter table public.conversations drop constraint %I', c.conname);
  end loop;
  alter table public.conversations drop constraint if exists conversations_target_check;
  alter table public.conversations add constraint conversations_type_check
    check (type in ('claim', 'vente', 'partenariat'));
  alter table public.conversations add constraint conversations_target_check
    check ((type = 'partenariat' and partnership_id is not null) or (type in ('claim', 'vente') and vehicle_id is not null));
end $$;

create unique index if not exists conversations_one_open_partnership
  on public.conversations (partnership_id) where type = 'partenariat' and status = 'ouverte';

-- Règles de lecture et d'écriture : les conversations de partenariat sont réservées au partenaire et à l'administrateur.
drop policy if exists conversations_select on public.conversations;
create policy conversations_select on public.conversations for select to authenticated
  using (client_id = (select auth.uid())
         or (private.is_staff() and type <> 'partenariat')
         or (type = 'partenariat' and private.is_main_admin()));

drop policy if exists participants_select on public.conversation_participants;
create policy participants_select on public.conversation_participants for select to authenticated
  using (user_id = (select auth.uid())
         or (private.is_staff() and exists (select 1 from public.conversations c where c.id = conversation_participants.conversation_id)));

drop policy if exists messages_select on public.messages;
create policy messages_select on public.messages for select to authenticated
  using (exists (select 1 from public.conversations c where c.id = messages.conversation_id));

drop policy if exists messages_insert on public.messages;
create policy messages_insert on public.messages for insert to authenticated
  with check (sender_id = (select auth.uid()) and kind = 'text'
              and exists (select 1 from public.conversations c where c.id = conversation_id and c.status = 'ouverte'));

-- Notifications après un message : pour un partenariat, seul l'administrateur est prévenu côté fourrière.
create or replace function private.messages_after_insert() returns trigger
language plpgsql security definer set search_path = public, private as $$
declare
  v_c public.conversations;
  v_preview text := left(regexp_replace(new.content, '\s+', ' ', 'g'), 120);
  v_recipients uuid[];
  v_to uuid;
begin
  select * into v_c from public.conversations where id = new.conversation_id;
  update public.conversations
     set last_message_at = new.created_at, last_message_preview = v_preview
   where id = new.conversation_id;
  if new.kind = 'system' then return new; end if;

  insert into public.conversation_participants (conversation_id, user_id, participant_role, last_read_at)
  values (new.conversation_id, new.sender_id,
          case when new.sender_id = v_c.client_id then 'client' else 'staff' end, now())
  on conflict (conversation_id, user_id) do update set last_read_at = now();

  if v_c.type = 'partenariat' then
    if new.sender_id = v_c.client_id then
      select array_agg(id) into v_recipients from public.profiles where role = 'admin' and id <> new.sender_id;
    else
      v_recipients := array[v_c.client_id];
    end if;
  elsif new.sender_id = v_c.client_id then
    -- Vers le personnel : ceux qui suivent déjà la conversation, sinon tout le personnel
    select array_agg(cp.user_id) into v_recipients
      from public.conversation_participants cp
      join public.profiles p on p.id = cp.user_id
     where cp.conversation_id = new.conversation_id and cp.participant_role = 'staff'
       and p.role in ('employe', 'gerant', 'admin') and cp.user_id <> new.sender_id;
    if v_recipients is null then
      select array_agg(id) into v_recipients from public.profiles
       where role in ('employe', 'gerant', 'admin') and id <> new.sender_id;
    end if;
  else
    -- Vers le client et les autres membres du personnel impliqués
    select array_agg(x) into v_recipients from (
      select v_c.client_id as x
      union
      select cp.user_id from public.conversation_participants cp
       where cp.conversation_id = new.conversation_id and cp.participant_role = 'staff'
         and cp.user_id <> new.sender_id
    ) t where x is not null and x <> new.sender_id;
  end if;

  foreach v_to in array coalesce(v_recipients, '{}') loop
    perform private.notify_user(v_to, 'message', 'Nouveau message',
      new.sender_name || ' : ' || v_preview, '#/messages/' || new.conversation_id,
      new.conversation_id, v_c.vehicle_id, true);
  end loop;
  return new;
end $$;

-- Discord : les conversations de partenariat ne sont jamais envoyées au salon du personnel.
create or replace function private.discord_on_message() returns trigger
language plpgsql security definer set search_path = public, private as $$
declare v_c public.conversations; v_v public.vehicles; v_client boolean; v_role text;
begin
  begin
    select * into v_c from public.conversations where id = new.conversation_id;
    if v_c.type = 'partenariat' then return null; end if;
    select * into v_v from public.vehicles where id = v_c.vehicle_id;
    v_client := new.sender_role = 'client';
    v_role := case new.sender_role when 'client' then 'client' when 'employe' then 'employé'
              when 'gerant' then 'gérant' else 'administrateur' end;
    perform private.discord_enqueue_staff(
      case when v_client then 'messages_client' else 'messages_staff' end,
      case when v_client then '💬 Message de ' || new.sender_name else '↩️ Réponse de ' || new.sender_name end,
      new.content,
      jsonb_build_array(
        jsonb_build_object('name', 'Véhicule', 'value', left(coalesce(v_v.plate || ' · ' || v_v.model, 'Inconnu'), 200), 'inline', true),
        jsonb_build_object('name', 'Type', 'value', case v_c.type when 'claim' then 'Récupération' else 'Achat' end, 'inline', true),
        jsonb_build_object('name', 'Client', 'value', left(v_c.client_name, 200), 'inline', true)),
      case when v_client then x'F5B400'::int else x'6B7785'::int end,
      '#/messages/' || new.conversation_id, v_client,
      new.sender_name || ' (' || v_role || ')', null);
  exception when others then null;
  end;
  return null;
end $$;

-- Ouvre (ou retrouve) la conversation d'un partenariat
create or replace function private.open_partner_conversation(p_partnership uuid) returns uuid
language plpgsql security definer set search_path = public, private as $$
declare v_p public.partnerships; v_conv uuid;
begin
  select * into v_p from public.partnerships where id = p_partnership;
  if not found or v_p.applicant_id is null then raise exception 'Partenariat introuvable.'; end if;
  select id into v_conv from public.conversations
   where partnership_id = p_partnership and type = 'partenariat' and status = 'ouverte';
  if found then return v_conv; end if;
  insert into public.conversations (type, partnership_id, client_id, client_name, title)
  values ('partenariat', p_partnership, v_p.applicant_id, v_p.applicant_name, v_p.company_name)
  returning id into v_conv;
  insert into public.conversation_participants (conversation_id, user_id, participant_role, last_read_at)
  values (v_conv, v_p.applicant_id, 'client', now());
  perform private.post_system_message(v_conv,
    format('Conversation ouverte entre « %s » et l''administrateur de la fourrière. Échangez ici à propos de votre partenariat.', v_p.company_name));
  return v_conv;
end $$;

-- Le partenaire (ou l'administrateur) ouvre la conversation d'un partenariat accepté.
create or replace function public.open_partner_conversation(p_partnership_id uuid) returns uuid
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_login(); v_p public.partnerships;
begin
  select * into v_p from public.partnerships where id = p_partnership_id;
  if not found or (v_p.applicant_id is distinct from v_uid and not private.is_main_admin()) then
    raise exception 'Partenariat introuvable.' using errcode = '42501';
  end if;
  if v_p.status <> 'acceptee' then raise exception 'Le partenariat doit être accepté pour ouvrir une conversation.'; end if;
  return private.open_partner_conversation(p_partnership_id);
end $$;

-- ---------------------------------------------------------------------
--  Fermeture, suppression, lecture et compteurs des conversations
-- ---------------------------------------------------------------------
-- Règles de fermeture :
--   • partenariat : seul l'administrateur ferme ;
--   • achat réalisé : seul le personnel ferme (une fois la livraison faite en jeu) ;
--   • autres conversations : le client ou le personnel.
create or replace function public.close_conversation(p_conversation_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_login(); v_c public.conversations; v_name text := private.display_name(v_uid); v_plate text;
begin
  select * into v_c from public.conversations where id = p_conversation_id;
  if not found then raise exception 'Conversation introuvable.'; end if;
  if v_c.type = 'partenariat' then
    if not private.is_main_admin() then
      raise exception 'Seul l''administrateur peut fermer une conversation de partenariat.' using errcode = '42501';
    end if;
  else
    if v_c.client_id is distinct from v_uid and not private.is_staff() then
      raise exception 'Vous ne pouvez pas fermer cette conversation.' using errcode = '42501';
    end if;
    if v_c.type = 'vente' and not private.is_staff()
       and (select s.buyer_id from public.vehicle_sales s
             where s.vehicle_id = v_c.vehicle_id and s.status = 'vendue' order by s.sold_at desc limit 1) is not distinct from v_uid then
      raise exception 'Après un achat, c''est la fourrière qui ferme la conversation, une fois le véhicule livré.' using errcode = '42501';
    end if;
  end if;
  if v_c.status = 'fermee' then return; end if;
  perform private.close_conv(p_conversation_id, v_uid, format('Conversation fermée par %s.', v_name));
  select plate into v_plate from public.vehicles where id = v_c.vehicle_id;
  perform private.log_action('conversation.close', 'conversation', p_conversation_id, v_c.vehicle_id,
    format('%s a fermé la conversation de %s (%s)', v_name, v_c.client_name, coalesce(v_plate, v_c.title, 'partenariat')));
end $$;

create or replace function public.delete_conversation(p_conversation_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_manager(); v_c public.conversations; v_plate text;
begin
  select * into v_c from public.conversations where id = p_conversation_id;
  if not found then raise exception 'Conversation introuvable.'; end if;
  if v_c.type = 'partenariat' and not private.is_main_admin() then
    raise exception 'Seul l''administrateur peut supprimer une conversation de partenariat.' using errcode = '42501';
  end if;
  perform private.close_conv(p_conversation_id, v_uid, null);  -- remet le véhicule en fourrière si besoin
  select plate into v_plate from public.vehicles where id = v_c.vehicle_id;
  perform private.log_action('conversation.delete', 'conversation', p_conversation_id, v_c.vehicle_id,
    format('%s a supprimé définitivement la conversation de %s (%s)', private.display_name(v_uid), v_c.client_name, coalesce(v_plate, v_c.title, 'partenariat')));
  delete from public.conversations where id = p_conversation_id;
end $$;

create or replace function public.mark_conversation_read(p_conversation_id uuid) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_login(); v_c public.conversations;
begin
  select * into v_c from public.conversations where id = p_conversation_id;
  if not found then return; end if;
  if v_c.client_id is distinct from v_uid and not private.is_staff() then return; end if;
  if v_c.type = 'partenariat' and v_c.client_id is distinct from v_uid and not private.is_main_admin() then return; end if;
  insert into public.conversation_participants (conversation_id, user_id, participant_role, last_read_at)
  values (p_conversation_id, v_uid, case when v_uid = v_c.client_id then 'client' else 'staff' end, now())
  on conflict (conversation_id, user_id) do update set last_read_at = now();
  update public.notifications set read_at = now()
   where user_id = v_uid and conversation_id = p_conversation_id and read_at is null;
end $$;

create or replace function public.get_unread_summary() returns jsonb
language plpgsql stable security definer set search_path = public, private as $$
declare v_uid uuid := auth.uid(); v_staff boolean; v_admin boolean; v_conv jsonb; v_total integer; v_notif integer;
begin
  if v_uid is null then
    return jsonb_build_object('conversations', '{}'::jsonb, 'messages', 0, 'notifications', 0);
  end if;
  v_staff := private.is_staff();
  v_admin := private.is_main_admin();
  select coalesce(jsonb_object_agg(t.cid::text, t.n), '{}'::jsonb), coalesce(sum(t.n), 0)
    into v_conv, v_total
    from (
      select c.id as cid, count(*) as n
        from public.conversations c
        join public.messages m on m.conversation_id = c.id and m.kind = 'text' and m.sender_id is distinct from v_uid
        left join public.conversation_participants cp on cp.conversation_id = c.id and cp.user_id = v_uid
       where c.status = 'ouverte'
         and (c.client_id = v_uid or (v_staff and (c.type <> 'partenariat' or v_admin)))
         and m.created_at > coalesce(cp.last_read_at, '-infinity'::timestamptz)
       group by c.id
    ) t;
  select count(*) into v_notif from public.notifications where user_id = v_uid and read_at is null;
  return jsonb_build_object('conversations', v_conv, 'messages', v_total, 'notifications', v_notif);
end $$;

-- ---------------------------------------------------------------------
--  5) VÉHICULE ACHETÉ : la conversation de l'acheteur RESTE OUVERTE
--     (livraison à organiser). Le personnel la ferme une fois le véhicule remis en jeu.
-- ---------------------------------------------------------------------
create or replace function public.buy_vehicle_now(p_conversation_id uuid, p_option_ids uuid[] default '{}') returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_login();
  v_c public.conversations; v_v public.vehicles; v_s public.vehicle_sales;
  v_base numeric; v_pct integer; v_code text; v_price numeric; v_items jsonb; v_opts_total numeric;
  v_opt_txt text; v_note text := ''; r record;
begin
  select * into v_c from public.conversations where id = p_conversation_id for update;
  if not found or v_c.client_id is distinct from v_uid or v_c.type <> 'vente' then
    raise exception 'Conversation introuvable.' using errcode = '42501';
  end if;
  if v_c.status <> 'ouverte' then raise exception 'Cette conversation est fermée.'; end if;
  select * into v_v from public.vehicles where id = v_c.vehicle_id for update;
  if not found or v_v.status <> 'a_vendre' then raise exception 'Ce véhicule n''est plus à vendre.'; end if;
  select * into v_s from public.vehicle_sales where vehicle_id = v_v.id and status = 'a_vendre' for update;
  if not found then raise exception 'Cette annonce n''est plus disponible.'; end if;

  v_base := case when v_s.promo_percent is null then v_s.price else round(v_s.price * (100 - v_s.promo_percent) / 100) end;
  if v_c.discount_redemption_id is not null
     and exists (select 1 from public.discount_redemptions where id = v_c.discount_redemption_id and status = 'appliquee') then
    v_pct := v_c.discount_percent; v_code := v_c.discount_code;
  end if;
  select items, total into v_items, v_opts_total from private.options_snapshot(p_option_ids, true);
  v_price := (case when v_pct is null then v_base else round(v_base * (100 - v_pct) / 100) end) + v_opts_total;

  update public.vehicle_sales
     set status = 'vendue', sold_at = now(), sold_price = v_price, buyer_id = v_uid, buyer_name = v_c.client_name,
         sold_by = null, sold_by_name = v_c.client_name || ' (achat direct)',
         discount_code = v_code, discount_percent = v_pct, options = v_items, options_total = v_opts_total
   where id = v_s.id;
  if v_c.discount_redemption_id is not null then
    update public.discount_redemptions
       set status = 'utilisee', used_at = now(), original_amount = v_base, final_amount = v_price - v_opts_total
     where id = v_c.discount_redemption_id and status = 'appliquee';
  end if;
  update public.vehicles set status = 'vendue', status_changed_at = now() where id = v_v.id;

  select string_agg(format('%s (%s)', o ->> 'label', private.fmt_money((o ->> 'price')::numeric)), ', ') into v_opt_txt
    from jsonb_array_elements(v_items) o;
  if v_opt_txt is not null then v_note := format(' + options : %s', v_opt_txt); end if;

  -- Les autres personnes intéressées sont informées et leur conversation est fermée ;
  -- celle de l'acheteur reste ouverte pour organiser la livraison.
  for r in select id, client_id from public.conversations where vehicle_id = v_v.id and type = 'vente' and status = 'ouverte' loop
    if r.id = p_conversation_id then
      perform private.post_system_message(r.id,
        format('Achat confirmé pour %s%s. Merci ! Cette conversation reste ouverte : échangez ici avec la fourrière pour organiser la livraison. Elle sera fermée par la fourrière une fois le véhicule remis en jeu.',
               private.fmt_money(v_price), v_note));
    else
      perform private.close_conv(r.id, v_uid, 'Ce véhicule a été vendu. La conversation est fermée.');
      perform private.notify_user(r.client_id, 'sale', 'Vente clôturée',
        format('Le véhicule %s a été vendu.', v_v.model), '#/messages/' || r.id, r.id, v_v.id);
    end if;
  end loop;
  perform private.notify_roles(array['employe', 'gerant', 'admin'], 'sale', 'Achat direct : livraison à organiser',
    format('%s a acheté %s (%s) pour %s', v_c.client_name, v_v.model, v_v.color, private.fmt_money(v_price)),
    '#/messages/' || p_conversation_id, p_conversation_id, v_v.id, v_uid);

  perform private.log_action('sale.sold', 'vehicle', v_v.id, v_v.id,
    format('%s a acheté directement le véhicule %s (%s) pour %s%s%s', v_c.client_name, v_v.plate, v_v.model, private.fmt_money(v_price),
           case when v_pct is null then '' else format(' (code %s, −%s %%)', v_code, v_pct) end, v_note),
    jsonb_build_object('price', v_price, 'buyer', v_c.client_name, 'self_service', true, 'options_total', v_opts_total));
end $$;

-- Remettre un véhicule vendu en vente : la conversation de livraison de l'ancien acheteur est fermée.
create or replace function public.relist_after_sale(
  p_vehicle_id uuid, p_price numeric default null, p_description text default null, p_promo_percent integer default null)
returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_manager(); v_name text := private.display_name(v_uid);
  v_v public.vehicles; v_last public.vehicle_sales; v_price numeric; v_desc text; r record;
begin
  select * into v_v from public.vehicles where id = p_vehicle_id for update;
  if not found then raise exception 'Véhicule introuvable.'; end if;
  if v_v.status <> 'vendue' then raise exception 'Seul un véhicule vendu peut être remis en vente.'; end if;
  select * into v_last from public.vehicle_sales where vehicle_id = p_vehicle_id and status = 'vendue' order by sold_at desc limit 1;
  v_price := coalesce(p_price, v_last.price); v_desc := coalesce(nullif(btrim(coalesce(p_description, '')), ''), v_last.description);
  if v_price is null or v_price <= 0 or v_price > 1000000000 then raise exception 'Indiquez un prix de vente valide.'; end if;
  if v_desc is null or char_length(v_desc) < 3 then raise exception 'Ajoutez une description.'; end if;
  if p_promo_percent is not null and p_promo_percent not between 1 and 99 then
    raise exception 'La promotion affichée doit être comprise entre 1 et 99 %%.';
  end if;
  for r in select id from public.conversations where vehicle_id = p_vehicle_id and type = 'vente' and status = 'ouverte' loop
    perform private.close_conv(r.id, v_uid, 'La vente a été annulée : le véhicule est remis en vente. La conversation est fermée.');
  end loop;
  insert into public.vehicle_sales (vehicle_id, price, description, promo_percent, listed_by, listed_by_name)
  values (p_vehicle_id, v_price, v_desc, p_promo_percent, v_uid, v_name);
  update public.vehicles set status = 'a_vendre', status_changed_at = now(), updated_by = v_uid, updated_by_name = v_name where id = p_vehicle_id;
  perform private.log_action('sale.relist', 'vehicle', p_vehicle_id, p_vehicle_id,
    format('%s a remis en vente %s (%s, %s) à %s', v_name, v_v.plate, v_v.model, v_v.color, private.fmt_money(v_price)),
    jsonb_build_object('price', v_price));
end $$;

-- ---------------------------------------------------------------------
--  6) PAGES PUBLIQUES DES PARTENAIRES
--     Chaque partenaire gère sa page (nom affiché, présentation, images, contact).
--     La page n'apparaît publiquement que si le partenaire l'a publiée, si le
--     partenariat est actif et si l'administrateur ne l'a pas masquée.
-- ---------------------------------------------------------------------
create table if not exists public.partner_pages (
  partnership_id  uuid primary key references public.partnerships (id) on delete cascade,
  display_name    text not null check (char_length(btrim(display_name)) between 2 and 80),
  tagline         text check (tagline is null or char_length(tagline) <= 120),
  description     text check (description is null or char_length(description) <= 3000),
  address         text check (address is null or char_length(address) <= 120),
  phone           text check (phone is null or char_length(phone) <= 40),
  hours           text check (hours is null or char_length(hours) <= 120),
  discord_url     text check (discord_url is null or char_length(discord_url) <= 200),
  logo_path       text check (logo_path is null or char_length(logo_path) <= 200),
  cover_path      text check (cover_path is null or char_length(cover_path) <= 200),
  published       boolean not null default false,
  hidden_by_admin boolean not null default false,
  updated_at      timestamptz not null default now()
);
alter table public.partner_pages enable row level security;
revoke all on public.partner_pages from anon, authenticated;
grant select on public.partner_pages to authenticated;
drop policy if exists partner_pages_select on public.partner_pages;
create policy partner_pages_select on public.partner_pages for select to authenticated
  using (private.is_main_admin()
         or exists (select 1 from public.partnerships p
                     where p.id = partner_pages.partnership_id and p.applicant_id = (select auth.uid())));

-- Les partenariats déjà acceptés reçoivent une page (non publiée) avec le nom de l'entreprise.
insert into public.partner_pages (partnership_id, display_name)
select id, company_name from public.partnerships where status = 'acceptee'
on conflict (partnership_id) do nothing;

-- Images des pages partenaires : dossier = identifiant du partenariat (le partenaire n'écrit que dans le sien).
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('partner-images', 'partner-images', true, 3145728, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = true, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

create or replace function private.can_edit_partner_files(p_name text) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.partnerships p
                  where p.id::text = split_part(p_name, '/', 1) and p.status = 'acceptee'
                    and (p.applicant_id = auth.uid() or private.is_main_admin()));
$$;
grant execute on function private.can_edit_partner_files(text) to authenticated;

drop policy if exists partner_images_insert on storage.objects;
create policy partner_images_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'partner-images' and private.can_edit_partner_files(name));
drop policy if exists partner_images_select on storage.objects;
create policy partner_images_select on storage.objects for select to authenticated
  using (bucket_id = 'partner-images' and private.can_edit_partner_files(name));
drop policy if exists partner_images_update on storage.objects;
create policy partner_images_update on storage.objects for update to authenticated
  using (bucket_id = 'partner-images' and private.can_edit_partner_files(name))
  with check (bucket_id = 'partner-images' and private.can_edit_partner_files(name));
drop policy if exists partner_images_delete on storage.objects;
create policy partner_images_delete on storage.objects for delete to authenticated
  using (bucket_id = 'partner-images' and private.can_edit_partner_files(name));

-- Le partenaire modifie sa page (l'administrateur aussi).
create or replace function public.save_partner_page(
  p_partnership_id uuid, p_display_name text, p_tagline text, p_description text, p_address text,
  p_phone text, p_hours text, p_discord_url text, p_logo_path text, p_cover_path text, p_published boolean)
returns void
language plpgsql security definer set search_path = public, private as $$
declare
  v_uid uuid := private.require_login(); v_p public.partnerships;
  v_name text := btrim(coalesce(p_display_name, ''));
  v_tag text := nullif(btrim(coalesce(p_tagline, '')), '');
  v_desc text := nullif(btrim(coalesce(p_description, '')), '');
  v_addr text := nullif(btrim(coalesce(p_address, '')), '');
  v_phone text := nullif(btrim(coalesce(p_phone, '')), '');
  v_hours text := nullif(btrim(coalesce(p_hours, '')), '');
  v_disc text := nullif(btrim(coalesce(p_discord_url, '')), '');
  v_logo text := nullif(btrim(coalesce(p_logo_path, '')), '');
  v_cover text := nullif(btrim(coalesce(p_cover_path, '')), '');
begin
  select * into v_p from public.partnerships where id = p_partnership_id;
  if not found or (v_p.applicant_id is distinct from v_uid and not private.is_main_admin()) then
    raise exception 'Partenariat introuvable.' using errcode = '42501';
  end if;
  if v_p.status <> 'acceptee' then raise exception 'Votre partenariat doit être actif pour modifier sa page.'; end if;
  if char_length(v_name) < 2 or char_length(v_name) > 80 then raise exception 'Le nom affiché doit faire entre 2 et 80 caractères.'; end if;
  if v_tag is not null and char_length(v_tag) > 120 then raise exception 'Le slogan est limité à 120 caractères.'; end if;
  if v_desc is not null and char_length(v_desc) > 3000 then raise exception 'La description est limitée à 3000 caractères.'; end if;
  if v_addr is not null and char_length(v_addr) > 120 then raise exception 'L''adresse est limitée à 120 caractères.'; end if;
  if v_phone is not null and char_length(v_phone) > 40 then raise exception 'Le téléphone est limité à 40 caractères.'; end if;
  if v_hours is not null and char_length(v_hours) > 120 then raise exception 'Les horaires sont limités à 120 caractères.'; end if;
  if v_disc is not null and (char_length(v_disc) > 200 or v_disc !~ '^https://[^[:space:]<>"]{3,190}$') then
    raise exception 'Le lien doit commencer par https:// (200 caractères maximum).';
  end if;
  if v_logo is not null and v_logo !~ ('^' || p_partnership_id::text || '/[A-Za-z0-9._-]{1,120}$') then raise exception 'Image du logo invalide.'; end if;
  if v_cover is not null and v_cover !~ ('^' || p_partnership_id::text || '/[A-Za-z0-9._-]{1,120}$') then raise exception 'Image de couverture invalide.'; end if;
  if coalesce(p_published, false) and (v_desc is null or char_length(v_desc) < 10) then
    raise exception 'Ajoutez une description (10 caractères minimum) avant de publier votre page.';
  end if;
  insert into public.partner_pages (partnership_id, display_name, tagline, description, address, phone, hours, discord_url,
                                    logo_path, cover_path, published, updated_at)
  values (p_partnership_id, v_name, v_tag, v_desc, v_addr, v_phone, v_hours, v_disc, v_logo, v_cover, coalesce(p_published, false), now())
  on conflict (partnership_id) do update
    set display_name = excluded.display_name, tagline = excluded.tagline, description = excluded.description,
        address = excluded.address, phone = excluded.phone, hours = excluded.hours, discord_url = excluded.discord_url,
        logo_path = excluded.logo_path, cover_path = excluded.cover_path, published = excluded.published, updated_at = now();
  perform private.log_action('partner_page.save', 'partnership', p_partnership_id, null,
    format('%s a mis à jour la page de « %s » (%s)', private.display_name(v_uid), v_p.company_name,
           case when coalesce(p_published, false) then 'publiée' else 'non publiée' end));
end $$;

-- L'administrateur masque ou ré-affiche une page (modération).
create or replace function public.admin_set_partner_page_hidden(p_partnership_id uuid, p_hidden boolean) returns void
language plpgsql security definer set search_path = public, private as $$
declare v_uid uuid := private.require_admin(); v_p public.partnerships;
begin
  select * into v_p from public.partnerships where id = p_partnership_id;
  if not found then raise exception 'Partenariat introuvable.'; end if;
  update public.partner_pages set hidden_by_admin = coalesce(p_hidden, false) where partnership_id = p_partnership_id;
  if not found then raise exception 'Ce partenaire n''a pas encore de page.'; end if;
  perform private.log_action('partner_page.hide', 'partnership', p_partnership_id, null,
    format('%s a %s la page de « %s »', private.display_name(v_uid), case when coalesce(p_hidden, false) then 'masqué' else 're-affiché' end, v_p.company_name));
  if coalesce(p_hidden, false) then
    perform private.notify_user(v_p.applicant_id, 'partnership', 'Page partenaire masquée',
      'L''administrateur a masqué la page publique de votre entreprise. Contactez-le pour en savoir plus.', '#/partenariat');
  end if;
end $$;

-- Pages publiques (lisibles sans compte)
create or replace function public.list_public_partners()
returns table (partnership_id uuid, display_name text, tagline text, description text, activity text, address text,
               phone text, hours text, discord_url text, logo_path text, cover_path text, since timestamptz)
language sql stable security definer set search_path = public as $$
  select g.partnership_id, g.display_name, g.tagline, g.description, p.activity, g.address, g.phone, g.hours,
         g.discord_url, g.logo_path, g.cover_path, p.decided_at
    from public.partner_pages g join public.partnerships p on p.id = g.partnership_id
   where g.published and not g.hidden_by_admin and p.status = 'acceptee'
   order by lower(g.display_name);
$$;

create or replace function public.get_public_partner(p_id uuid)
returns table (partnership_id uuid, display_name text, tagline text, description text, activity text, address text,
               phone text, hours text, discord_url text, logo_path text, cover_path text, since timestamptz)
language sql stable security definer set search_path = public as $$
  select g.partnership_id, g.display_name, g.tagline, g.description, p.activity, g.address, g.phone, g.hours,
         g.discord_url, g.logo_path, g.cover_path, p.decided_at
    from public.partner_pages g join public.partnerships p on p.id = g.partnership_id
   where g.partnership_id = p_id and g.published and not g.hidden_by_admin and p.status = 'acceptee';
$$;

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
    'set_discount_code_active', 'delete_discount_code', 'admin_set_partner_codes', 'open_partner_conversation',
    'close_conversation', 'delete_conversation', 'mark_conversation_read', 'get_unread_summary', 'buy_vehicle_now',
    'relist_after_sale', 'save_partner_page', 'admin_set_partner_page_hidden'];
  fn_public constant text[] := array['list_public_partners', 'get_public_partner'];
begin
  for r in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname = any (fn_auth) loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
    execute format('grant execute on function %s to authenticated', r.sig);
  end loop;
  -- Pages publiques des partenaires : lisibles sans compte
  for r in select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.proname = any (fn_public) loop
    execute format('revoke all on function %s from public, anon, authenticated', r.sig);
    execute format('grant execute on function %s to anon, authenticated', r.sig);
  end loop;
end $$;

notify pgrst, 'reload schema';
