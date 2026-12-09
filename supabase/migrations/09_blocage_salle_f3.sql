-- F3 / H10 à H12 : aperçu, blocage et levée de blocage ; notification des membres touchés. Aucune suppression.

-- 1. Aperçu avant validation (écran 2, onglet Blocages)
create or replace function public.apercu_blocage(p_salle_id uuid, p_debut timestamptz, p_fin timestamptz)
returns table (occupation_id uuid, membre text, debut timestamptz, fin timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is not null and not public.est_equipe() then
    raise exception 'Réservé à l''office manager et à la fondatrice.' using errcode = '42501';
  end if;
  return query
  select o.id, u.prenom || ' ' || u.nom, o.debut, o.fin
    from public.occupations o join public.utilisateurs u on u.id = o.utilisateur_id
   where o.salle_id = p_salle_id and o.type = 'reservation' and o.statut = 'confirmee'
     and tstzrange(o.debut, o.fin, '[)') && tstzrange(p_debut, p_fin, '[)')
   order by o.debut;
end; $$;

-- 2. Bloquer une salle : annule les réservations touchées sans facturation (H11), puis enregistre le blocage (H10)
create or replace function public.bloquer_salle(p_salle_id uuid, p_debut timestamptz, p_fin timestamptz, p_motif text)
returns table (blocage_id uuid, reservations_annulees int)
language plpgsql security definer set search_path = '' as $$
declare v_auteur uuid := public.mon_utilisateur_id(); v_id uuid; v_n int;
begin
  if (select auth.uid()) is not null and not public.est_equipe() then
    raise exception 'Seuls l''office manager et la fondatrice peuvent bloquer une salle (H10).' using errcode = '42501';
  end if;
  if nullif(trim(p_motif), '') is null then
    raise exception 'Le motif du blocage est obligatoire.' using errcode = 'P0001';
  end if;
  perform 1 from public.salles where id = p_salle_id for update;   -- évite deux blocages simultanés
  perform set_config('worknest.motif_blocage', trim(p_motif), true); -- lu par la notification (F3)
  update public.occupations
     set statut = 'annulee_blocage', annulee_le = now(), modifie_par = v_auteur
   where salle_id = p_salle_id and type = 'reservation' and statut = 'confirmee'
     and tstzrange(debut, fin, '[)') && tstzrange(p_debut, p_fin, '[)');
  get diagnostics v_n = row_count;
  begin
    insert into public.occupations (salle_id, type, debut, fin, statut, motif, saisie_par, modifie_par)
    values (p_salle_id, 'blocage', p_debut, p_fin, 'active', trim(p_motif), v_auteur, v_auteur)
    returning id into v_id;
  exception
    when exclusion_violation then
      raise exception 'Un autre blocage couvre déjà une partie de cette période.' using errcode = 'P0001';
    when check_violation then
      raise exception 'Période invalide : heures pleines, entre 8 h et 20 h, sur une même journée.' using errcode = 'P0001';
  end;
  return query select v_id, v_n;
end; $$;

-- 3. Lever un blocage : nouvelle heure de fin (à partir de maintenant) ; la salle redevient réservable
create or replace function public.lever_blocage(p_blocage_id uuid, p_nouvelle_fin timestamptz default null)
returns void
language plpgsql security definer set search_path = '' as $$
declare v_b public.occupations; v_fin timestamptz;
begin
  if (select auth.uid()) is not null and not public.est_equipe() then
    raise exception 'Réservé à l''office manager et à la fondatrice.' using errcode = '42501';
  end if;
  select * into v_b from public.occupations where id = p_blocage_id and type = 'blocage' and statut = 'active' for update;
  if not found then raise exception 'Blocage introuvable ou déjà levé.'; end if;
  v_fin := coalesce(p_nouvelle_fin, date_trunc('hour', now()) + interval '1 hour');
  if v_fin <= v_b.debut then
    raise exception 'Le blocage n''a pas encore commencé : indiquez une heure de fin postérieure au début, ou contactez l''administratrice.';
  end if;
  update public.occupations set fin = least(v_fin, v_b.fin), modifie_par = public.mon_utilisateur_id() where id = p_blocage_id;
end; $$;

revoke all on function public.apercu_blocage(uuid, timestamptz, timestamptz), public.bloquer_salle(uuid, timestamptz, timestamptz, text),
                       public.lever_blocage(uuid, timestamptz) from public, anon;
grant execute on function public.apercu_blocage(uuid, timestamptz, timestamptz), public.bloquer_salle(uuid, timestamptz, timestamptz, text),
                          public.lever_blocage(uuid, timestamptz) to authenticated;

-- 4. Notification : ajoute l'événement « réservation annulée pour blocage » (motif, salles libres sur le même créneau)
create or replace function public.notifier_reservation_confirmee() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_secret text;
  v_jours text[] := array['dimanche','lundi','mardi','mercredi','jeudi','vendredi','samedi'];
  v_debut timestamp := new.debut at time zone 'Europe/Paris';
  v_fin timestamp := new.fin at time zone 'Europe/Paris';
  v_limite timestamp := (new.debut - interval '24 hours') at time zone 'Europe/Paris';
  v_limite_fr text;
  v_heures numeric := extract(epoch from (new.fin - new.debut)) / 3600;
  v_user record; v_salle text; v_evenement text; v_cout text; v_regle text; v_pen text;
  v_motif text; v_libres text;
begin
  if new.type <> 'reservation' then return new; end if;
  if tg_op = 'INSERT' and new.statut = 'confirmee' then
    v_evenement := 'reservation_confirmee';
  elsif tg_op = 'UPDATE' and old.statut = 'confirmee' and new.statut in ('annulee_a_temps','annulee_tardive') then
    v_evenement := 'reservation_annulee';
  elsif tg_op = 'UPDATE' and old.statut = 'confirmee' and new.statut = 'annulee_blocage' then
    v_evenement := 'reservation_annulee_blocage';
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
  v_pen := trim(to_char(v_user.penalite,'FM999990.##'));
  v_limite_fr := v_jours[extract(dow from v_limite)::int + 1] || ' ' || to_char(v_limite,'DD/MM/YYYY') || ' à ' || to_char(v_limite,'HH24:MI');
  v_regle := case
    when now() < new.debut - interval '24 hours' then
      'l’annulation est gratuite jusqu’au ' || v_limite_fr || ', soit 24 h avant le créneau. Au-delà, elle est facturée ' || v_pen || ' € par heure réservée, même si ces heures étaient couvertes par votre quota.'
    else
      'ce créneau commence dans moins de 24 h : toute annulation sera facturée ' || v_pen || ' € par heure réservée, même si ces heures sont couvertes par votre quota.'
    end;
  v_cout := case
    when new.statut = 'annulee_tardive' then 'Annulation à moins de 24 h du créneau : ' || trim(to_char(v_heures,'FM990.##')) || ' h × ' || v_pen || ' € = ' || replace(trim(to_char(v_heures * v_user.penalite,'FM999990.00')),'.',',') || ' €, ajoutés à votre récapitulatif du mois, même si ces heures étaient couvertes par votre quota.'
    when new.statut = 'annulee_a_temps' then 'Annulation gratuite : elle a eu lieu plus de 24 h avant le créneau, les heures sont recréditées sur votre solde du mois.'
    when new.statut = 'annulee_blocage' then 'Rien ne vous est facturé et les heures concernées sont recréditées sur votre solde du mois.'
    else null end;
  if v_evenement = 'reservation_annulee_blocage' then
    v_motif := coalesce(nullif(current_setting('worknest.motif_blocage', true), ''), 'indisponibilité de la salle');
    select string_agg(s.nom || ' (' || s.capacite || ' places)', ', ' order by s.ordre_affichage) into v_libres
      from public.salles s
     where s.active and s.id <> new.salle_id
       and not exists (select 1 from public.occupations o
                        where o.salle_id = s.id and o.statut in ('confirmee','active')
                          and tstzrange(o.debut, o.fin, '[)') && tstzrange(new.debut, new.fin, '[)'));
    v_libres := case when v_libres is null
                     then 'Aucune autre salle n’est libre sur ce créneau : l’équipe du site peut vous aider à trouver une autre solution.'
                     else 'Salles libres sur le même créneau : ' || v_libres || '. Vous pouvez en réserver une depuis votre espace membre.' end;
  end if;
  perform net.http_post(
    url := 'https://VOTRE-INSTANCE.app.n8n.cloud/webhook/worknest-reservation-confirmee',
    headers := jsonb_build_object('Content-Type','application/json','x-worknest-secret', v_secret),
    body := jsonb_build_object(
      'evenement', v_evenement, 'occupation_id', new.id, 'statut', new.statut,
      'prenom', v_user.prenom, 'email', v_user.email, 'salle', v_salle,
      'date_fr', v_jours[extract(dow from v_debut)::int + 1] || ' ' || to_char(v_debut,'DD/MM/YYYY'),
      'heure_debut', to_char(v_debut,'HH24:MI'), 'heure_fin', to_char(v_fin,'HH24:MI'),
      'limite_annulation_fr', v_limite_fr,
      'penalite_h', v_pen,
      'regle_annulation_texte', v_regle,
      'cout_texte', v_cout,
      'motif', v_motif,
      'salles_libres_texte', v_libres
    )
  );
  return new;
exception when others then
  return new;
end; $$;
revoke all on function public.notifier_reservation_confirmee() from public, anon, authenticated;