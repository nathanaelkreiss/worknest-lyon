-- F1 : à chaque nouvelle réservation confirmée, envoi asynchrone d'un message complet au webhook n8n.
-- Le secret partagé est lu dans le coffre-fort Supabase (Vault, nom : n8n_webhook_secret). Sans secret, rien n'est envoyé.
create extension if not exists pg_net with schema extensions;

create or replace function public.notifier_reservation_confirmee() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_secret text;
  v_jours text[] := array['dimanche','lundi','mardi','mercredi','jeudi','vendredi','samedi'];
  v_debut timestamp := new.debut at time zone 'Europe/Paris';
  v_fin timestamp := new.fin at time zone 'Europe/Paris';
  v_limite timestamp := (new.debut - interval '24 hours') at time zone 'Europe/Paris';
  v_user record;
  v_salle text;
  v_penalite numeric;
begin
  if new.type <> 'reservation' or new.statut <> 'confirmee' then return new; end if;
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
  perform net.http_post(
    url := 'https://VOTRE-INSTANCE.app.n8n.cloud/webhook/worknest-reservation-confirmee',
    headers := jsonb_build_object('Content-Type','application/json','x-worknest-secret', v_secret),
    body := jsonb_build_object(
      'evenement','reservation_confirmee',
      'occupation_id', new.id,
      'prenom', v_user.prenom,
      'email', v_user.email,
      'salle', v_salle,
      'date_fr', v_jours[extract(dow from v_debut)::int + 1] || ' ' || to_char(v_debut,'DD/MM/YYYY'),
      'heure_debut', to_char(v_debut,'HH24:MI'),
      'heure_fin', to_char(v_fin,'HH24:MI'),
      'limite_annulation_fr', v_jours[extract(dow from v_limite)::int + 1] || ' ' || to_char(v_limite,'DD/MM/YYYY') || ' à ' || to_char(v_limite,'HH24:MI'),
      'penalite_h', trim(to_char(v_user.penalite,'FM999990.##'))
    )
  );
  return new;
exception when others then
  -- La réservation ne doit jamais échouer à cause de la notification (F8 traitera les erreurs côté n8n).
  return new;
end; $$;

revoke all on function public.notifier_reservation_confirmee() from public, anon, authenticated;

create trigger notifier_reservation_confirmee
after insert on public.occupations
for each row execute function public.notifier_reservation_confirmee();

comment on function public.notifier_reservation_confirmee() is 'F1 : envoie au webhook n8n les informations de la réservation confirmée (heures de Paris). Asynchrone (pg_net), ne bloque jamais la réservation.';