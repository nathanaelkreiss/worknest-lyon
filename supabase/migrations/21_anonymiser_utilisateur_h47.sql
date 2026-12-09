-- H47 (06/12) : droit à l'effacement. Anonymisation irréversible d'un membre par l'équipe.
-- Réservations conservées (montants déjà calculés, tarif figé) ; identité, contact et contenu des demandes effacés ; compte de connexion supprimé.
create or replace function public.anonymiser_utilisateur(p_utilisateur uuid)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_fiche utilisateurs%rowtype;
  v_futures int;
  v_jour date := (now() at time zone 'Europe/Paris')::date;
begin
  if not est_equipe() then
    raise exception 'Seuls l''office manager et la fondatrice peuvent anonymiser une personne.';
  end if;

  select * into v_fiche from utilisateurs where id = p_utilisateur for update;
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
  from occupations
  where utilisateur_id = p_utilisateur and type = 'reservation' and statut = 'confirmee' and fin > now();
  if v_futures > 0 then
    raise exception 'Ce membre a % réservation(s) à venir : annulez-les avant l''anonymisation.', v_futures;
  end if;

  update demandes
     set contenu = null,
         reponse = null,
         expediteur_email = 'anonyme-' || p_utilisateur || '@anonyme.invalid'
   where utilisateur_id = p_utilisateur;

  if v_fiche.auth_id is not null then
    delete from auth.users where id = v_fiche.auth_id;
  end if;

  update utilisateurs
     set prenom = 'Anonyme',
         nom = 'Membre ' || left(p_utilisateur::text, 8),
         email = 'anonyme-' || p_utilisateur || '@anonyme.invalid',
         telephone = null,
         auth_id = null,
         fin_relation = least(coalesce(fin_relation, v_jour), v_jour)
   where id = p_utilisateur;

  return 'Personne anonymisée : nom, prénom, email et téléphone effacés, compte supprimé ; ses réservations passées sont conservées pour les montants.';
end;
$$;

revoke all on function public.anonymiser_utilisateur(uuid) from public, anon;
grant execute on function public.anonymiser_utilisateur(uuid) to authenticated;
comment on function public.anonymiser_utilisateur(uuid) is 'H47 : anonymisation irréversible d''un membre (équipe seulement), réservations conservées.';