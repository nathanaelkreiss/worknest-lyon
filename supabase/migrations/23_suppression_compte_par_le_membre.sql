-- 23 : suppression de son compte par le membre lui-même (décision de WorkNest du 10/12, droit à l'effacement).
-- La logique d'anonymisation est extraite dans une fonction interne, appelée par :
--   - anonymiser_utilisateur(p_utilisateur) : réservée à l'équipe (inchangée pour l'interface) ;
--   - supprimer_mon_compte() : réservée au membre connecté, pour sa propre fiche.
-- Corrige aussi le search_path de la migration 21 (public → '' avec noms qualifiés), relevé au contrôle R1.

create or replace function public.anonymiser_fiche_interne(p_utilisateur uuid)
returns void
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_fiche public.utilisateurs%rowtype;
  v_futures int;
  v_jour date := (now() at time zone 'Europe/Paris')::date;
begin
  select * into v_fiche from public.utilisateurs where id = p_utilisateur for update;
  if not found then
    raise exception 'Fiche introuvable.';
  end if;
  if v_fiche.role <> 'membre' then
    raise exception 'Seule la fiche d''un membre peut être anonymisée.';
  end if;
  if v_fiche.email like 'anonyme-%@anonyme.invalid' then
    raise exception 'Cette personne est déjà anonymisée.';
  end if;

  select count(*) into v_futures
    from public.occupations
   where utilisateur_id = p_utilisateur and type = 'reservation' and statut = 'confirmee' and fin > now();
  if v_futures > 0 then
    raise exception 'Il reste % réservation(s) à venir : annulez-les avant la suppression des données.', v_futures;
  end if;

  update public.demandes
     set contenu = null,
         reponse = null,
         expediteur_email = 'anonyme-' || p_utilisateur || '@anonyme.invalid'
   where utilisateur_id = p_utilisateur;

  if v_fiche.auth_id is not null then
    delete from auth.users where id = v_fiche.auth_id;
  end if;

  update public.utilisateurs
     set prenom = 'Anonyme',
         nom = 'Membre ' || left(p_utilisateur::text, 8),
         email = 'anonyme-' || p_utilisateur || '@anonyme.invalid',
         telephone = null,
         auth_id = null,
         fin_relation = least(coalesce(fin_relation, v_jour), v_jour)
   where id = p_utilisateur;
end;
$$;

revoke all on function public.anonymiser_fiche_interne(uuid) from public, anon, authenticated;

create or replace function public.anonymiser_utilisateur(p_utilisateur uuid)
returns text
language plpgsql
security definer
set search_path to ''
as $$
begin
  if not public.est_equipe() then
    raise exception 'Seuls l''office manager et la fondatrice peuvent anonymiser une personne.';
  end if;
  perform public.anonymiser_fiche_interne(p_utilisateur);
  return 'Personne anonymisée : nom, prénom, email et téléphone effacés, compte supprimé ; ses réservations passées sont conservées pour les montants.';
end;
$$;

create or replace function public.supprimer_mon_compte()
returns text
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_id uuid := public.mon_utilisateur_id();
begin
  if v_id is null then
    raise exception 'Compte introuvable ou inactif.';
  end if;
  if coalesce(public.mon_role(), '') <> 'membre' then
    raise exception 'Un compte de l''équipe ne peut pas être supprimé depuis l''application : contactez la fondatrice.';
  end if;
  perform public.anonymiser_fiche_interne(v_id);
  return 'Votre compte est supprimé : nom, prénom, email et téléphone effacés. Vos réservations passées sont conservées sans votre nom pour le calcul des montants.';
end;
$$;

revoke all on function public.supprimer_mon_compte() from public, anon;
grant execute on function public.supprimer_mon_compte() to authenticated;
revoke all on function public.anonymiser_utilisateur(uuid) from public, anon;
grant execute on function public.anonymiser_utilisateur(uuid) to authenticated;

comment on function public.supprimer_mon_compte() is 'Le membre connecté supprime son compte (anonymisation de sa fiche, suppression du compte de connexion). Refusé s''il reste des réservations à venir ou pour un compte de l''équipe.';