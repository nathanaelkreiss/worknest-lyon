-- F2 : annulation par la base (H5) et notification n8n. Aucune suppression : la fonction est mise à jour, un déclencheur est ajouté.
create or replace function public.annuler_reservation(p_occupation_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare v_occ public.occupations; v_statut text;
begin
  select * into v_occ from public.occupations where id = p_occupation_id for update;
  if not found then raise exception 'Réservation introuvable'; end if;
  if v_occ.type <> 'reservation' or v_occ.statut <> 'confirmee' then
    raise exception 'Seule une réservation confirmée peut être annulée';
  end if;
  v_statut := case when now() <= v_occ.debut - interval '24 hours' then 'annulee_a_temps' else 'annulee_tardive' end;
  update public.occupations set statut = v_statut, annulee_le = now() where id = p_occupation_id;
  return v_statut;
end; $$;
revoke all on function public.annuler_reservation(uuid) from public, anon, authenticated;
comment on function public.annuler_reservation(uuid) is 'H5 : gratuite jusqu''à 24 h avant le créneau (annulee_a_temps), sinon annulee_tardive facturée à la pénalité horaire, même si les heures étaient couvertes par le quota. Droits d''appel ajoutés à l''étape RLS.';

create or replace function public.notifier_reservation_confirmee() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_secret text;
  v_jours text[] := array['dimanche','lundi','mardi','mercredi','jeudi','vendredi','samedi'];
  v_debut timestamp := new.debut at time zone 'Europe/Paris';
  v_fin timestamp := new.fin at time zone 'Europe/Paris';
  v_limite timestamp := (new.debut - interval '24 hours') at time zone 'Europe/Paris';
  v_heures numeric := extract(epoch from (new.fin - new.debut)) / 3600;
  v_user record; v_salle text; v_evenement text; v_cout text;
begin
  if new.type <> 'reservation' then return new; end if;
  if tg_op = 'INSERT' and new.statut = 'confirmee' then
    v_evenement := 'reservation_confirmee';
  elsif tg_op = 'UPDATE' and old.statut = 'confirmee' and new.statut in ('annulee_a_temps','annulee_tardive') then
    v_evenement := 'reservation_annulee';
  else
    return new;
  end if;
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'n8n_webhook_secret' limit 1;
  if v_secret is null then return new; end if;
  select u.prenom, u.email, coalesce(f.penalite_annulation_h, fc.penalite_annulation_h, 20) as penalite
    into v_user
    from public.utilisateurs u
    left join public.formules f on f.id = u.formule_id
    left join public.contrats c on c.id = u.contrat_id
    left join public.formules fc on fc.id = c.formule_id
   where u.id = new.utilisateur_id;
  select s.nom into v_salle from public.salles s where s.id = new.salle_id;
  v_cout := case
    when new.statut = 'annulee_tardive' then 'Annulation à moins de 24 h du créneau : ' || trim(to_char(v_heures,'FM990.##')) || ' h × ' || trim(to_char(v_user.penalite,'FM999990.##')) || ' € = ' || replace(trim(to_char(v_heures * v_user.penalite,'FM999990.00')),'.',',') || ' €, ajoutés à votre récapitulatif du mois, même si ces heures étaient couvertes par votre quota.'
    when new.statut = 'annulee_a_temps' then 'Annulation gratuite : elle a eu lieu plus de 24 h avant le créneau, les heures sont recréditées sur votre solde du mois.'
    else null end;
  perform net.http_post(
    url := 'https://VOTRE-INSTANCE.app.n8n.cloud/webhook/worknest-reservation-confirmee',
    headers := jsonb_build_object('Content-Type','application/json','x-worknest-secret', v_secret),
    body := jsonb_build_object(
      'evenement', v_evenement, 'occupation_id', new.id, 'statut', new.statut,
      'prenom', v_user.prenom, 'email', v_user.email, 'salle', v_salle,
      'date_fr', v_jours[extract(dow from v_debut)::int + 1] || ' ' || to_char(v_debut,'DD/MM/YYYY'),
      'heure_debut', to_char(v_debut,'HH24:MI'), 'heure_fin', to_char(v_fin,'HH24:MI'),
      'limite_annulation_fr', v_jours[extract(dow from v_limite)::int + 1] || ' ' || to_char(v_limite,'DD/MM/YYYY') || ' à ' || to_char(v_limite,'HH24:MI'),
      'penalite_h', trim(to_char(v_user.penalite,'FM999990.##')),
      'cout_texte', v_cout
    )
  );
  return new;
exception when others then
  return new;
end; $$;
revoke all on function public.notifier_reservation_confirmee() from public, anon, authenticated;

create trigger notifier_reservation_statut
after update of statut on public.occupations
for each row execute function public.notifier_reservation_confirmee();
comment on function public.notifier_reservation_confirmee() is 'F1 (insertion) et F2 (changement de statut) : envoie au webhook n8n la réservation confirmée ou annulée, heures de Paris, coût d''annulation calculé par la base. Asynchrone, ne bloque jamais l''opération.';