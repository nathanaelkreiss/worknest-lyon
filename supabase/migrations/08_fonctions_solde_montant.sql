-- Étape 4b : solde de quota et montant du mois (H1 à H5, H32 à H35). Calculés, jamais stockés. Aucune suppression.

-- Droit de voir les chiffres d'un compte : lui-même, son référent, l'équipe ; n8n et l'éditeur SQL (pas de compte connecté).
create or replace function public.peut_voir_compte(p_utilisateur uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select (select auth.uid()) is null
      or public.est_equipe()
      or p_utilisateur = public.mon_utilisateur_id()
      or exists (select 1 from public.utilisateurs u join public.contrats c on c.id = u.contrat_id
                  where u.id = p_utilisateur and c.referent_id = public.mon_utilisateur_id())
$$;
revoke all on function public.peut_voir_compte(uuid) from public, anon;
grant execute on function public.peut_voir_compte(uuid) to authenticated;

-- Moteur de calcul (interne, non exposé) : toutes les réservations du mois du « porteur de quota » (le membre, ou son contrat H4),
-- dans l'ordre où elles ont été faites (H36, proposé). Par réservation : heures couvertes par le quota (les premières),
-- heures payantes, heures remisées (position >= seuil dans la réservation, H2/H33/H34), pénalité si annulation tardive (H5/H35).
create or replace function public.calcul_mois_interne(p_utilisateur uuid, p_mois date)
returns table (occupation_id uuid, utilisateur_id uuid, debut timestamptz, fin timestamptz, salle_nom text, statut text,
               heures numeric, heures_quota numeric, heures_payantes numeric, heures_remisees numeric,
               penalite numeric, montant numeric, perimetre text, quota_h numeric)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_mois_loc timestamp := date_trunc('month', p_mois::timestamp);
  v_deb timestamptz := v_mois_loc at time zone 'Europe/Paris';
  v_fin timestamptz := (v_mois_loc + interval '1 month') at time zone 'Europe/Paris';
  v_der_jour date := (v_mois_loc + interval '1 month' - interval '1 day')::date;
  v_contrat uuid; v_quota numeric := 0; v_restant numeric; v_perim text;
  v_seuil int; v_pen numeric;
  o record; h numeric; q numeric; r numeric;
begin
  select c.id into v_contrat
    from public.utilisateurs u join public.contrats c on c.id = u.contrat_id
   where u.id = p_utilisateur and c.date_debut <= v_der_jour and (c.date_fin is null or c.date_fin >= v_mois_loc::date);

  if v_contrat is not null then
    v_perim := 'contrat';
    select f.quota_mensuel_h, f.seuil_remise_h, f.penalite_annulation_h into v_quota, v_seuil, v_pen
      from public.contrats c join public.formules f on f.id = c.formule_id where c.id = v_contrat;
  else
    v_perim := 'membre';
    select case when u.role = 'membre'
                 and coalesce(u.debut_relation, v_mois_loc::date) <= v_der_jour
                 and (u.fin_relation is null or u.fin_relation >= v_mois_loc::date)   -- H32 : actif dans le mois
                then f.quota_mensuel_h else 0 end,
           f.seuil_remise_h, f.penalite_annulation_h
      into v_quota, v_seuil, v_pen
      from public.utilisateurs u left join public.formules f on f.id = u.formule_id where u.id = p_utilisateur;
  end if;
  v_quota := coalesce(v_quota, 0); v_seuil := coalesce(v_seuil, 5); v_pen := coalesce(v_pen, 20);
  v_restant := v_quota;

  for o in
    select oc.id, oc.utilisateur_id, oc.debut, oc.fin, s.nom, oc.statut, oc.tarif_horaire_applique t, oc.taux_remise_applique x
      from public.occupations oc join public.salles s on s.id = oc.salle_id
     where oc.type = 'reservation' and oc.statut in ('confirmee','annulee_tardive')
       and oc.debut >= v_deb and oc.debut < v_fin
       and (case when v_contrat is not null
                 then oc.utilisateur_id in (select id from public.utilisateurs where contrat_id = v_contrat)
                 else oc.utilisateur_id = p_utilisateur end)
     order by oc.created_at, oc.id
  loop
    h := extract(epoch from (o.fin - o.debut)) / 3600;
    if o.statut = 'annulee_tardive' then
      -- H5 + H35 : pénalité sur toutes les heures, le quota n'est pas consommé
      return query select o.id, o.utilisateur_id, o.debut, o.fin, o.nom, o.statut, h, 0::numeric, 0::numeric, 0::numeric,
                          round(h * v_pen, 2), round(h * v_pen, 2), v_perim, v_quota;
    else
      q := least(v_restant, h);                          -- H34 : le quota couvre les premières heures
      v_restant := v_restant - q;
      r := greatest(0, h - greatest(q, v_seuil - 1));    -- H2/H33 : heures payantes situées à partir de la 5e heure de la réservation
      return query select o.id, o.utilisateur_id, o.debut, o.fin, o.nom, o.statut, h, q, h - q, r, 0::numeric,
                          round((h - q - r) * o.t + r * o.t * (1 - o.x), 2), v_perim, v_quota;
    end if;
  end loop;
end; $$;
revoke all on function public.calcul_mois_interne(uuid, date) from public, anon, authenticated;

-- Détail du mois d'un membre (une ligne par réservation comptée)
create or replace function public.detail_mois(p_utilisateur uuid default null, p_mois date default null)
returns table (occupation_id uuid, debut timestamptz, fin timestamptz, salle_nom text, statut text,
               heures numeric, heures_quota numeric, heures_payantes numeric, heures_remisees numeric, penalite numeric, montant numeric)
language plpgsql stable security definer set search_path = '' as $$
declare v_u uuid := coalesce(p_utilisateur, public.mon_utilisateur_id());
begin
  if v_u is null or not public.peut_voir_compte(v_u) then
    raise exception 'Accès refusé à ces chiffres.' using errcode = '42501';
  end if;
  return query
  select c.occupation_id, c.debut, c.fin, c.salle_nom, c.statut, c.heures, c.heures_quota, c.heures_payantes, c.heures_remisees, c.penalite, c.montant
    from public.calcul_mois_interne(v_u, coalesce(p_mois, (now() at time zone 'Europe/Paris')::date)) c
   where c.utilisateur_id = v_u
   order by c.debut;
end; $$;

-- Montant du mois d'un membre
create or replace function public.montant_mois(p_utilisateur uuid default null, p_mois date default null) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce(sum(d.montant), 0) from public.detail_mois(p_utilisateur, p_mois) d
$$;

-- Solde de quota (H3) : du membre, ou commun au contrat (H4)
create or replace function public.solde_quota(p_utilisateur uuid default null, p_mois date default null)
returns table (perimetre text, quota_h numeric, consomme_h numeric, restant_h numeric, fin_mois date)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_u uuid := coalesce(p_utilisateur, public.mon_utilisateur_id());
  v_m date := coalesce(p_mois, (now() at time zone 'Europe/Paris')::date);
  v_perim text; v_quota numeric; v_conso numeric;
begin
  if v_u is null or not public.peut_voir_compte(v_u) then
    raise exception 'Accès refusé à ces chiffres.' using errcode = '42501';
  end if;
  select max(c.perimetre), max(c.quota_h), coalesce(sum(c.heures_quota), 0) into v_perim, v_quota, v_conso
    from public.calcul_mois_interne(v_u, v_m) c;
  if v_perim is null then   -- aucune réservation ce mois : quota entier
    select c2.perimetre, c2.quota into v_perim, v_quota from (
      select case when u.contrat_id is not null then 'contrat' else 'membre' end perimetre,
             coalesce(fc.quota_mensuel_h, f.quota_mensuel_h, 0) quota
        from public.utilisateurs u
        left join public.formules f on f.id = u.formule_id
        left join public.contrats c on c.id = u.contrat_id
        left join public.formules fc on fc.id = c.formule_id
       where u.id = v_u and u.role = 'membre') c2;
  end if;
  return query select coalesce(v_perim, 'membre'), coalesce(v_quota, 0), v_conso, greatest(coalesce(v_quota, 0) - v_conso, 0),
                      (date_trunc('month', v_m::timestamp) + interval '1 month' - interval '1 day')::date;
end; $$;

-- Récapitulatif du mois pour l'équipe (écran 2, export CSV) : une ligne par membre ayant une réservation comptée
create or replace function public.recap_mois(p_mois date default null)
returns table (utilisateur_id uuid, prenom text, nom text, formule text, contrat text,
               heures_reservees numeric, heures_quota numeric, heures_payantes numeric, heures_remisees numeric,
               heures_annulation_tardive numeric, montant numeric)
language plpgsql stable security definer set search_path = '' as $$
declare v_m date := coalesce(p_mois, (now() at time zone 'Europe/Paris')::date); u record;
begin
  if (select auth.uid()) is not null and not public.est_equipe() then
    raise exception 'Récapitulatif réservé à l''office manager et à la fondatrice.' using errcode = '42501';
  end if;
  for u in
    select distinct ut.id, ut.prenom, ut.nom, coalesce(f.nom, fc.nom) fnom, c.raison_sociale
      from public.utilisateurs ut
      left join public.formules f on f.id = ut.formule_id
      left join public.contrats c on c.id = ut.contrat_id
      left join public.formules fc on fc.id = c.formule_id
      join public.occupations o on o.utilisateur_id = ut.id and o.type = 'reservation'
       and o.statut in ('confirmee','annulee_tardive')
       and o.debut >= date_trunc('month', v_m::timestamp) at time zone 'Europe/Paris'
       and o.debut < (date_trunc('month', v_m::timestamp) + interval '1 month') at time zone 'Europe/Paris'
  loop
    return query
    select u.id, u.prenom, u.nom, u.fnom, u.raison_sociale,
           coalesce(sum(c.heures) filter (where c.statut = 'confirmee'), 0),
           coalesce(sum(c.heures_quota), 0), coalesce(sum(c.heures_payantes), 0), coalesce(sum(c.heures_remisees), 0),
           coalesce(sum(c.heures) filter (where c.statut = 'annulee_tardive'), 0),
           coalesce(sum(c.montant), 0)
      from public.calcul_mois_interne(u.id, v_m) c where c.utilisateur_id = u.id;
  end loop;
end; $$;

-- Estimation avant confirmation (écran 1, récapitulatif) : la nouvelle réservation passe après celles déjà faites (H36).
create or replace function public.estimer_reservation(p_debut timestamptz, p_fin timestamptz, p_membre_id uuid default null)
returns table (heures numeric, heures_quota numeric, heures_payantes numeric, heures_remisees numeric, montant numeric, regle_annulation_texte text)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_u uuid := coalesce(p_membre_id, public.mon_utilisateur_id());
  v_restant numeric; v_tarif numeric; v_remise numeric; v_seuil int; v_pen numeric;
  h numeric; q numeric; r numeric; v_limite timestamp;
  v_jours text[] := array['dimanche','lundi','mardi','mercredi','jeudi','vendredi','samedi'];
begin
  if v_u is null or not public.peut_voir_compte(v_u) then
    raise exception 'Accès refusé à ces chiffres.' using errcode = '42501';
  end if;
  select s.restant_h into v_restant from public.solde_quota(v_u, (p_debut at time zone 'Europe/Paris')::date) s;
  select coalesce(fc.tarif_horaire, f.tarif_horaire), coalesce(fc.taux_remise, f.taux_remise),
         coalesce(fc.seuil_remise_h, f.seuil_remise_h, 5), coalesce(fc.penalite_annulation_h, f.penalite_annulation_h, 20)
    into v_tarif, v_remise, v_seuil, v_pen
    from public.utilisateurs u left join public.formules f on f.id = u.formule_id
    left join public.contrats c on c.id = u.contrat_id left join public.formules fc on fc.id = c.formule_id
   where u.id = v_u;
  h := extract(epoch from (p_fin - p_debut)) / 3600;
  q := least(coalesce(v_restant, 0), h);
  r := greatest(0, h - greatest(q, v_seuil - 1));
  v_limite := (p_debut - interval '24 hours') at time zone 'Europe/Paris';
  return query select h, q, h - q, r, round((h - q - r) * v_tarif + r * v_tarif * (1 - v_remise), 2),
    case when now() < p_debut - interval '24 hours'
      then 'Annulation gratuite jusqu’au ' || v_jours[extract(dow from v_limite)::int + 1] || ' ' || to_char(v_limite,'DD/MM/YYYY') || ' à ' || to_char(v_limite,'HH24:MI')
           || ' ; au-delà, ' || trim(to_char(v_pen,'FM999990.##')) || ' € par heure réservée, même si ces heures sont couvertes par votre quota.'
      else 'Ce créneau commence dans moins de 24 h : toute annulation sera facturée ' || trim(to_char(v_pen,'FM999990.##')) || ' € par heure réservée, même si ces heures sont couvertes par votre quota.'
    end;
end; $$;

revoke all on function public.detail_mois(uuid, date), public.montant_mois(uuid, date), public.solde_quota(uuid, date),
                       public.recap_mois(date), public.estimer_reservation(timestamptz, timestamptz, uuid) from public, anon;
grant execute on function public.detail_mois(uuid, date), public.montant_mois(uuid, date), public.solde_quota(uuid, date),
                          public.recap_mois(date), public.estimer_reservation(timestamptz, timestamptz, uuid) to authenticated;