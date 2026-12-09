-- F7 : purges RGPD (H26, H31, H41). Réservée à la clé de service. Simulation par défaut.
create or replace function public.purger_donnees_rgpd(p_simulation boolean default true, p_aujourdhui date default null)
returns table(categorie text, lignes integer)
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_jour date := coalesce(p_aujourdhui, (now() at time zone 'Europe/Paris')::date);
  v_users uuid[]; v_auth uuid[]; v_occs uuid[]; v_contrats uuid[];
  n_contenu int; n_dem int; n_occ int; n_usr int; n_exam int; n_ctr int;
begin
  -- 1. Membres : 3 ans après la fin de la relation (H26) ; examinateurs : à leur date de fin (H31)
  select coalesce(array_agg(id), '{}'), coalesce(array_agg(auth_id) filter (where auth_id is not null), '{}')
    into v_users, v_auth
    from public.utilisateurs
   where fin_relation is not null
     and ((examinateur and fin_relation < v_jour)
          or (not examinateur and fin_relation < (v_jour - interval '3 years')::date));
  select count(*) into n_exam from public.utilisateurs where id = any(v_users) and examinateur;
  n_usr := cardinality(v_users) - n_exam;

  select coalesce(array_agg(id), '{}') into v_occs from public.occupations where utilisateur_id = any(v_users);
  n_occ := cardinality(v_occs);
  select count(*) into n_dem from public.demandes where utilisateur_id = any(v_users) or occupation_id = any(v_occs);

  -- 2. Contenu des demandes de plus d'un an (H26), hors demandes supprimées au point 1
  select count(*) into n_contenu from public.demandes
   where (contenu is not null or reponse is not null)
     and coalesce(contenu_purge_le, recue_le + interval '1 year') <= v_jour
     and not (utilisateur_id = any(v_users) or occupation_id = any(v_occs));

  -- 3. Contrats terminés depuis plus de 3 ans et sans salarié restant (H41)
  select coalesce(array_agg(c.id), '{}') into v_contrats from public.contrats c
   where c.date_fin is not null and c.date_fin < (v_jour - interval '3 years')::date
     and not exists (select 1 from public.utilisateurs u where u.contrat_id = c.id and not (u.id = any(v_users)));
  n_ctr := cardinality(v_contrats);

  if not p_simulation then
    update public.demandes set contenu = null, reponse = null
     where (contenu is not null or reponse is not null)
       and coalesce(contenu_purge_le, recue_le + interval '1 year') <= v_jour
       and not (utilisateur_id = any(v_users) or occupation_id = any(v_occs));

    -- Détacher les références de traçabilité vers les fiches purgées
    update public.utilisateurs set modifie_par = null where modifie_par = any(v_users) and not (id = any(v_users));
    update public.contrats     set modifie_par = null where modifie_par = any(v_users);
    update public.contrats     set referent_id = null where referent_id = any(v_users);
    update public.occupations  set saisie_par = null  where saisie_par = any(v_users) and not (id = any(v_occs));
    update public.occupations  set modifie_par = null where modifie_par = any(v_users) and not (id = any(v_occs));

    delete from public.demandes where utilisateur_id = any(v_users) or occupation_id = any(v_occs);
    delete from public.occupations where id = any(v_occs);
    update public.utilisateurs set contrat_id = null where id = any(v_users) and contrat_id = any(v_contrats);
    delete from public.utilisateurs where id = any(v_users);
    delete from auth.users where id = any(v_auth);
    delete from public.contrats where id = any(v_contrats);
  end if;

  return query values
    ('contenu_demandes_plus_1_an', n_contenu),
    ('membres_fin_plus_3_ans', n_usr),
    ('examinateurs_fin_depassee', n_exam),
    ('reservations_des_fiches_purgees', n_occ),
    ('demandes_des_fiches_purgees', n_dem),
    ('contrats_fin_plus_3_ans', n_ctr);
end; $function$;

revoke all on function public.purger_donnees_rgpd(boolean, date) from public, anon, authenticated;
grant execute on function public.purger_donnees_rgpd(boolean, date) to service_role;