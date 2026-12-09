-- Fonctions appelées par n8n (clé de service) pour F4 et F5. Lecture et ajout uniquement : aucune suppression. La purge F7 sera traitée à part.

-- ===== F4 · Rappel de quota (H3, H21) =====
create or replace function public.jour_rappel_quota(p_mois date default null) returns date
language sql stable set search_path = '' as $$
  with bornes as (
    select date_trunc('month', coalesce(p_mois, (now() at time zone 'Europe/Paris')::date))::date as d1,
           (date_trunc('month', coalesce(p_mois, (now() at time zone 'Europe/Paris')::date)) + interval '1 month - 1 day')::date as dn
  ), ouvres as (
    select g::date j from bornes, generate_series(bornes.d1, bornes.dn, interval '1 day') g
     where extract(isodow from g) < 6
  )
  select j from ouvres order by j desc offset 4 limit 1
$$;

create or replace function public.membres_a_rappeler(p_mois date default null)
returns table (utilisateur_id uuid, prenom text, email text, perimetre text, quota_h numeric, restant_h numeric, fin_mois date)
language plpgsql stable security definer set search_path = '' as $$
declare v_m date := coalesce(p_mois, (now() at time zone 'Europe/Paris')::date); u record; s record;
begin
  for u in
    select ut.id, ut.prenom, ut.email
      from public.utilisateurs ut
      left join public.contrats c on c.id = ut.contrat_id
     where ut.role = 'membre'
       and (ut.fin_relation is null or ut.fin_relation >= v_m)
       and (ut.contrat_id is null or c.referent_id = ut.id)
  loop
    select * into s from public.solde_quota(u.id, v_m);
    if s.restant_h > 0 then
      return query select u.id, u.prenom, u.email, s.perimetre, s.quota_h, round(s.restant_h, 1), s.fin_mois;
    end if;
  end loop;
end; $$;

-- ===== F5 · Demandes entrantes (H14 à H16) =====
create or replace function public.identifier_expediteur(p_email text)
returns table (utilisateur_id uuid, prenom text, statut_expediteur text)
language sql stable security definer set search_path = '' as $$
  select u.id, u.prenom,
         case when u.role <> 'membre' then 'equipe'
              when u.fin_relation is null or u.fin_relation >= (now() at time zone 'Europe/Paris')::date then 'membre_actif'
              else 'inactif' end
    from public.utilisateurs u where lower(u.email) = lower(trim(p_email))
  union all
  select null, null, 'inconnu'
   where not exists (select 1 from public.utilisateurs u where lower(u.email) = lower(trim(p_email)))
  limit 1
$$;

create or replace function public.enregistrer_demande(p_email text, p_contenu text, p_canal text default 'email')
returns table (demande_id uuid, utilisateur_id uuid, prenom text, statut_expediteur text)
language plpgsql security definer set search_path = '' as $$
declare e record; v_id uuid;
begin
  select * into e from public.identifier_expediteur(p_email);
  if e.statut_expediteur = 'equipe' then
    raise exception 'Email de l''équipe WorkNest : ne pas traiter comme une demande de membre.' using errcode = 'P0001';
  end if;
  insert into public.demandes (utilisateur_id, canal, expediteur_email, statut_expediteur, statut, contenu, recue_le)
  values (e.utilisateur_id, p_canal, lower(trim(p_email)), e.statut_expediteur, 'recue', p_contenu, now())
  returning id into v_id;
  return query select v_id, e.utilisateur_id, e.prenom, e.statut_expediteur;
end; $$;

create or replace function public.mettre_a_jour_demande(p_demande_id uuid, p_intention text, p_reponse_mode text, p_statut text, p_reponse text default null)
returns void
language sql security definer set search_path = '' as $$
  update public.demandes
     set intention = p_intention, reponse_mode = p_reponse_mode, statut = p_statut, reponse = coalesce(p_reponse, reponse)
   where id = p_demande_id
$$;

create or replace function public.creneaux_libres(p_jour date)
returns table (salle text, capacite int, plages_libres text)
language sql stable security definer set search_path = '' as $$
  with h as (
    select s.id, g as heure,
           not exists (select 1 from public.occupations o
                        where o.salle_id = s.id and o.statut in ('confirmee','active')
                          and tstzrange(o.debut, o.fin, '[)') &&
                              tstzrange((p_jour + make_interval(hours => g))::timestamp at time zone 'Europe/Paris',
                                        (p_jour + make_interval(hours => g + 1))::timestamp at time zone 'Europe/Paris', '[)')) as libre
      from public.salles s, generate_series(8, 19) g
     where s.active
  ), ilots as (
    select id, heure, heure - row_number() over (partition by id order by heure) as grp from h where libre
  ), plages as (
    select id, min(heure) a, max(heure) + 1 b from ilots group by id, grp
  )
  select s.nom, s.capacite,
         coalesce((select string_agg(lpad(p.a::text, 2, '0') || ':00–' || lpad(p.b::text, 2, '0') || ':00', ', ' order by p.a)
                     from plages p where p.id = s.id), 'aucune plage libre')
    from public.salles s where s.active order by s.ordre_affichage
$$;

revoke all on function public.jour_rappel_quota(date), public.membres_a_rappeler(date), public.identifier_expediteur(text),
                       public.enregistrer_demande(text, text, text), public.mettre_a_jour_demande(uuid, text, text, text, text),
                       public.creneaux_libres(date) from public, anon, authenticated;
grant execute on function public.jour_rappel_quota(date), public.membres_a_rappeler(date), public.identifier_expediteur(text),
                          public.enregistrer_demande(text, text, text), public.mettre_a_jour_demande(uuid, text, text, text, text),
                          public.creneaux_libres(date) to service_role;