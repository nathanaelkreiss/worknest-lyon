-- F5 : annulation demandée par email, traitée automatiquement (décision du porteur de projet du 02/12, remplace le draft H16).
-- n8n transmet l'email de l'expéditeur et les indications extraites par Mistral (date, heure, salle).
-- La base retrouve la réservation : une seule correspondance -> annulation (gratuite ou facturée selon H5),
-- l'email d'attestation avec le coût part par F2 (déclencheur existant). Zéro ou plusieurs -> rien n'est annulé.
create or replace function public.annuler_reservation_par_email(
  p_email text, p_date date, p_heure_debut int default null, p_salle text default null, p_demande_id uuid default null)
returns table(resultat text, occupation_id uuid, message text)
language plpgsql security definer set search_path to ''
as $function$
declare v_user record; v_ids uuid[]; v_statut text; v_liste text;
begin
  select * into v_user from public.identifier_expediteur(p_email);
  if v_user.statut_expediteur <> 'membre_actif' then
    return query select 'refuse'::text, null::uuid, 'Expéditeur non reconnu comme membre actif : aucune annulation automatique.'::text; return;
  end if;

  select coalesce(array_agg(o.id order by o.debut), '{}') into v_ids
    from public.occupations o join public.salles s on s.id = o.salle_id
   where o.type = 'reservation' and o.statut = 'confirmee' and o.utilisateur_id = v_user.utilisateur_id
     and o.debut > now()
     and (p_date is null or (o.debut at time zone 'Europe/Paris')::date = p_date)
     and (p_heure_debut is null or extract(hour from o.debut at time zone 'Europe/Paris') = p_heure_debut)
     and (p_salle is null or s.nom ilike '%' || p_salle || '%');

  -- Réservations à venir du membre, pour la réponse en cas d'introuvable ou d'ambiguïté
  select string_agg(s.nom || ' le ' || to_char(o.debut at time zone 'Europe/Paris', 'DD/MM/YYYY') || ' de '
                    || to_char(o.debut at time zone 'Europe/Paris', 'HH24:MI') || ' à ' || to_char(o.fin at time zone 'Europe/Paris', 'HH24:MI'), ' ; ' order by o.debut)
    into v_liste
    from (select * from public.occupations o2 where o2.type = 'reservation' and o2.statut = 'confirmee'
            and o2.utilisateur_id = v_user.utilisateur_id and o2.debut > now() order by o2.debut limit 5) o
    join public.salles s on s.id = o.salle_id;

  if cardinality(v_ids) = 0 then
    return query select 'introuvable'::text, null::uuid,
      coalesce('Aucune réservation ne correspond à votre demande. Vos prochaines réservations : ' || v_liste || '.',
               'Vous n''avez aucune réservation à venir.'); return;
  elsif cardinality(v_ids) > 1 then
    return query select 'ambigu'::text, null::uuid,
      'Plusieurs réservations correspondent à votre demande : ' || v_liste || '. Précisez la salle et l''heure, ou annulez depuis votre espace membre.'; return;
  end if;

  v_statut := public.annuler_reservation(v_ids[1]);   -- règle des 24 h (H5), décidée par la base ; déclenche l'email F2
  update public.occupations set modifie_par = v_user.utilisateur_id where id = v_ids[1];
  if p_demande_id is not null then
    update public.demandes set occupation_id = v_ids[1] where id = p_demande_id;
  end if;
  return query select v_statut, v_ids[1],
    case when v_statut = 'annulee_a_temps' then 'Réservation annulée gratuitement. Un email de confirmation vous est envoyé.'
         else 'Réservation annulée à moins de 24 h : elle est facturée selon la règle d''annulation. Un email de confirmation détaille le coût.' end;
end; $function$;

revoke all on function public.annuler_reservation_par_email(text, date, int, text, uuid) from public, anon, authenticated;
grant execute on function public.annuler_reservation_par_email(text, date, int, text, uuid) to service_role;