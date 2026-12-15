-- Migration 26 (15/12/2026) : un créneau ne peut pas commencer après la date de fin de relation du membre (H55, anomalie A23, test T70).
-- Avant : reserver() vérifiait que le membre était actif aujourd'hui, pas à la date du créneau.
-- Le reste de la fonction est inchangé (migration 07, puis H29).
create or replace function public.reserver(p_salle_id uuid, p_debut timestamp with time zone, p_fin timestamp with time zone, p_membre_id uuid default null::uuid, p_canal text default 'site'::text)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_appelant uuid := public.mon_utilisateur_id();
  v_membre uuid; v_canal text; v_saisie uuid;
  v_tarif numeric; v_remise numeric; v_id uuid; v_fin date;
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
  select coalesce(f.tarif_horaire, fc.tarif_horaire), coalesce(f.taux_remise, fc.taux_remise), u.fin_relation
    into v_tarif, v_remise, v_fin
    from public.utilisateurs u
    left join public.formules f on f.id = u.formule_id
    left join public.contrats c on c.id = u.contrat_id and (c.date_fin is null or c.date_fin >= (now() at time zone 'Europe/Paris')::date)
    left join public.formules fc on fc.id = c.formule_id
   where u.id = v_membre and u.role = 'membre'
     and (u.fin_relation is null or u.fin_relation >= (now() at time zone 'Europe/Paris')::date);
  if v_tarif is null then
    raise exception 'Ce membre n''est pas actif ou n''a pas de formule.' using errcode = 'P0001';
  end if;

  -- H55 : le créneau doit commencer au plus tard le jour de fin de relation
  if v_fin is not null and (p_debut at time zone 'Europe/Paris')::date > v_fin then
    raise exception 'Créneau après la fin de relation (%) : réservation impossible.', to_char(v_fin, 'DD/MM/YYYY') using errcode = 'P0001';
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
end; $function$;

comment on function public.reserver(uuid, timestamptz, timestamptz, uuid, text) is 'Réservation d''une salle (Must 2) ; H55 : refus d''un créneau postérieur à la fin de relation du membre.';
