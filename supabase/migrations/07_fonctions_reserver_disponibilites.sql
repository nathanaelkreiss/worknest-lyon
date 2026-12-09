-- Étape 4a : réserver, voir les disponibilités, annuler ses propres réservations. Aucune suppression.

-- 1. RÉSERVER : le membre pour lui-même, ou l'équipe pour un membre (téléphone, email). Règles appliquées par la base.
create or replace function public.reserver(
  p_salle_id uuid, p_debut timestamptz, p_fin timestamptz,
  p_membre_id uuid default null, p_canal text default 'site'
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_appelant uuid := public.mon_utilisateur_id();
  v_membre uuid; v_canal text; v_saisie uuid;
  v_tarif numeric; v_remise numeric; v_id uuid;
begin
  if v_appelant is null then
    raise exception 'Compte inactif ou non reconnu : contactez le site.' using errcode = '42501';
  end if;
  if p_membre_id is null or p_membre_id = v_appelant then
    v_membre := v_appelant; v_canal := 'site'; v_saisie := null;
  else
    if not public.est_equipe() then
      raise exception 'Vous ne pouvez réserver que pour vous-même.' using errcode = '42501';
    end if;
    v_membre := p_membre_id; v_canal := coalesce(p_canal, 'telephone'); v_saisie := v_appelant;
  end if;

  -- membre actif, avec une formule (directe ou par son contrat) : tarif figé (option B du 30/11)
  select coalesce(f.tarif_horaire, fc.tarif_horaire), coalesce(f.taux_remise, fc.taux_remise)
    into v_tarif, v_remise
    from public.utilisateurs u
    left join public.formules f on f.id = u.formule_id
    left join public.contrats c on c.id = u.contrat_id and (c.date_fin is null or c.date_fin >= (now() at time zone 'Europe/Paris')::date)
    left join public.formules fc on fc.id = c.formule_id
   where u.id = v_membre and u.role = 'membre'
     and (u.fin_relation is null or u.fin_relation >= (now() at time zone 'Europe/Paris')::date);
  if v_tarif is null then
    raise exception 'Ce membre n''est pas actif ou n''a pas de formule.' using errcode = 'P0001';
  end if;

  if not exists (select 1 from public.salles s where s.id = p_salle_id and s.active) then
    raise exception 'Salle inconnue ou désactivée.' using errcode = 'P0001';
  end if;
  if p_debut <= now() then
    raise exception 'Ce créneau est déjà commencé ou passé.' using errcode = 'P0001';
  end if;
  -- H29 : une réservation à moins de 24 h est acceptée (l'annulation sera alors facturée, rappel dans l'email F1)

  begin
    insert into public.occupations (salle_id, type, utilisateur_id, debut, fin, statut,
                                    tarif_horaire_applique, taux_remise_applique, canal, saisie_par, modifie_par)
    values (p_salle_id, 'reservation', v_membre, p_debut, p_fin, 'confirmee',
            v_tarif, v_remise, v_canal, v_saisie, v_appelant)
    returning id into v_id;
  exception
    when exclusion_violation then
      raise exception 'Créneau déjà pris : le planning a été mis à jour, choisissez un autre créneau.' using errcode = 'P0001';
    when check_violation then
      raise exception 'Créneau invalide : réservez par heures pleines, entre 8 h et 20 h.' using errcode = 'P0001';
  end;
  return v_id;
end; $$;
revoke all on function public.reserver(uuid, timestamptz, timestamptz, uuid, text) from public, anon;
grant execute on function public.reserver(uuid, timestamptz, timestamptz, uuid, text) to authenticated;
comment on function public.reserver(uuid, timestamptz, timestamptz, uuid, text) is 'F1 : réservation confirmée immédiatement si le créneau est libre (contrainte anti-doublon), tarif figé, H24, H29. Le membre réserve pour lui ; l''équipe peut saisir pour un membre (canal téléphone ou email). Déclenche l''email F1.';

-- 2. DISPONIBILITÉS : créneaux occupés d'un jour (heure de Paris). Le membre voit « Réservé » ou « Indisponible » sans nom ni motif, et « Ma réservation » ; l'équipe voit le nom ou le motif.
create or replace function public.disponibilites(p_jour date)
returns table (salle_id uuid, salle_nom text, ordre_affichage int, debut timestamptz, fin timestamptz,
               etat text, libelle text, occupation_id uuid)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_moi uuid := public.mon_utilisateur_id();
  v_equipe boolean := public.est_equipe();
begin
  if v_moi is null then
    raise exception 'Compte inactif ou non reconnu.' using errcode = '42501';
  end if;
  return query
  select s.id, s.nom, s.ordre_affichage, o.debut, o.fin,
         case
           when o.type = 'reservation' and o.utilisateur_id = v_moi then 'ma_reservation'
           when o.type = 'reservation' then 'reserve'
           else 'indisponible'
         end,
         case
           when o.type = 'reservation' and o.utilisateur_id = v_moi then 'Ma réservation'
           when v_equipe and o.type = 'reservation' then u.prenom || ' ' || u.nom
           when v_equipe then o.motif
           when o.type = 'reservation' then 'Réservé'
           else 'Indisponible'
         end,
         case when v_equipe or o.utilisateur_id = v_moi then o.id else null end
    from public.salles s
    join public.occupations o on o.salle_id = s.id
    left join public.utilisateurs u on u.id = o.utilisateur_id
   where s.active
     and o.statut in ('confirmee','active')
     and tstzrange(o.debut, o.fin, '[)') && tstzrange((p_jour::timestamp at time zone 'Europe/Paris'),
                                                      ((p_jour + 1)::timestamp at time zone 'Europe/Paris'), '[)')
   order by s.ordre_affichage, o.debut;
end; $$;
revoke all on function public.disponibilites(date) from public, anon;
grant execute on function public.disponibilites(date) to authenticated;
comment on function public.disponibilites(date) is 'Planning d''un jour : créneaux occupés par salle. Sans nom ni motif pour un membre (matrice des droits), avec nom ou motif pour l''équipe. Les cases libres sont le complément (8 h – 20 h, H24).';

-- 3. ANNULER : le membre annule ses propres réservations à venir ; l'équipe peut annuler pour un membre. H5 inchangée.
create or replace function public.annuler_reservation(p_occupation_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare v_occ public.occupations; v_statut text;
begin
  select * into v_occ from public.occupations where id = p_occupation_id for update;
  if not found then raise exception 'Réservation introuvable'; end if;
  if (select auth.uid()) is not null then
    if public.mon_utilisateur_id() is null then
      raise exception 'Compte inactif ou non reconnu.' using errcode = '42501';
    end if;
    if not public.est_equipe() and v_occ.utilisateur_id is distinct from public.mon_utilisateur_id() then
      raise exception 'Vous ne pouvez annuler que vos réservations.' using errcode = '42501';
    end if;
  end if;
  if v_occ.type <> 'reservation' or v_occ.statut <> 'confirmee' then
    raise exception 'Seule une réservation confirmée peut être annulée';
  end if;
  if v_occ.debut <= now() then
    raise exception 'Ce créneau est déjà commencé ou passé : il ne peut plus être annulé.';
  end if;
  v_statut := case when now() <= v_occ.debut - interval '24 hours' then 'annulee_a_temps' else 'annulee_tardive' end;
  update public.occupations
     set statut = v_statut, annulee_le = now(), modifie_par = public.mon_utilisateur_id()
   where id = p_occupation_id;
  return v_statut;
end; $$;
revoke all on function public.annuler_reservation(uuid) from public, anon;
grant execute on function public.annuler_reservation(uuid) to authenticated;
comment on function public.annuler_reservation(uuid) is 'F2 / H5 : gratuite jusqu''à 24 h avant le créneau (annulee_a_temps), sinon annulee_tardive facturée à la pénalité horaire, même si couverte par le quota. Le membre n''annule que ses réservations à venir ; l''équipe peut annuler pour un membre. Déclenche l''email F2.';