-- Lot 4c : rattachement d'un compte de connexion à sa fiche (invitation, option A) et inscription des examinateurs par code (H31). Aucune suppression.

alter table public.utilisateurs add column if not exists examinateur boolean not null default false;
comment on column public.utilisateurs.examinateur is 'H31 : compte créé par inscription avec code d''accès (examinateur du jury), supprimé au 31/01/2027 par la purge F7.';

create or replace function public.rattacher_compte() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_fiche uuid; v_code text; v_nomade uuid;
  v_prenom text := nullif(trim(new.raw_user_meta_data->>'prenom'), '');
  v_nom text := nullif(trim(new.raw_user_meta_data->>'nom'), '');
begin
  -- 1. Invitation : une fiche existe déjà avec cet email (créée par l'office manager) -> on la rattache
  select id into v_fiche from public.utilisateurs
   where lower(email) = lower(new.email) and auth_id is null
   limit 1;
  if v_fiche is not null then
    update public.utilisateurs set auth_id = new.id where id = v_fiche;
    return new;
  end if;

  -- 2. Inscription examinateur : code d'accès vérifié par la base (jamais par l'interface)
  select decrypted_secret into v_code from vault.decrypted_secrets where name = 'code_examinateur' limit 1;
  if v_code is not null and (new.raw_user_meta_data->>'code_acces') = v_code then
    if exists (select 1 from public.utilisateurs where lower(email) = lower(new.email)) then
      raise exception 'Un compte existe déjà avec cet email.' using errcode = 'P0001';
    end if;
    select id into v_nomade from public.formules where nom = 'Nomade' limit 1;
    insert into public.utilisateurs (auth_id, role, prenom, nom, email, formule_id, debut_relation, fin_relation, examinateur)
    values (new.id, 'membre', coalesce(v_prenom, 'Examinateur'), coalesce(v_nom, 'Jury'), lower(new.email),
            v_nomade, (now() at time zone 'Europe/Paris')::date, date '2027-01-31', true);
    return new;
  end if;

  -- 3. Sinon : aucun compte créé (pas d'inscription libre, décision du 30/11)
  raise exception 'Code d''accès invalide : aucun compte n''a été créé.' using errcode = 'P0001';
end; $$;
revoke all on function public.rattacher_compte() from public, anon, authenticated;

create trigger rattacher_compte after insert on auth.users
  for each row execute function public.rattacher_compte();
comment on function public.rattacher_compte() is 'À la création d''un compte Supabase Auth : rattache la fiche existante (invitation par l''office manager) ou, si le code d''accès est valide, crée une fiche membre Nomade examinateur jusqu''au 31/01/2027 (H31) ; sinon refuse la création du compte.';