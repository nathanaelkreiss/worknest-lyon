-- Nettoyage des données ajoutées pendant les tests (jeu = 'test').
-- Par défaut : SIMULATION, rien n'est modifié, la fonction compte seulement.
-- Les jeux 'reference' (personas, tests numérotés) et 'demo' (base fictive) ne sont jamais touchés.
create or replace function public.nettoyer_donnees_test(p_simulation boolean default true)
returns table(table_nom text, lignes integer)
language plpgsql security definer set search_path to ''
as $function$
declare
  v_users uuid[]; v_occs uuid[]; v_contrats uuid[];
  n_dem int; n_occ int; n_usr int; n_ctr int;
begin
  select coalesce(array_agg(id), '{}') into v_users from public.utilisateurs where jeu = 'test';
  select coalesce(array_agg(id), '{}') into v_contrats from public.contrats where jeu = 'test';
  select coalesce(array_agg(id), '{}') into v_occs from public.occupations
   where jeu = 'test' or utilisateur_id = any(v_users);

  select count(*) into n_dem from public.demandes
   where jeu = 'test' or utilisateur_id = any(v_users) or occupation_id = any(v_occs);
  n_occ := cardinality(v_occs); n_usr := cardinality(v_users); n_ctr := cardinality(v_contrats);

  if not p_simulation then
    -- Détacher les références de traçabilité vers les fiches de test
    update public.utilisateurs set modifie_par = null where modifie_par = any(v_users) and not (id = any(v_users));
    update public.contrats     set modifie_par = null where modifie_par = any(v_users);
    update public.contrats     set referent_id = null where referent_id = any(v_users) and not (id = any(v_contrats));
    update public.occupations  set saisie_par = null  where saisie_par = any(v_users) and not (id = any(v_occs));
    update public.occupations  set modifie_par = null where modifie_par = any(v_users) and not (id = any(v_occs));

    delete from public.demandes
     where jeu = 'test' or utilisateur_id = any(v_users) or occupation_id = any(v_occs);
    delete from public.occupations where id = any(v_occs);
    delete from public.utilisateurs where id = any(v_users);
    delete from public.contrats where id = any(v_contrats);
  end if;

  return query values ('demandes', n_dem), ('occupations', n_occ), ('utilisateurs', n_usr), ('contrats', n_ctr);
end; $function$;

revoke all on function public.nettoyer_donnees_test(boolean) from public, anon, authenticated;
grant execute on function public.nettoyer_donnees_test(boolean) to service_role;
comment on function public.nettoyer_donnees_test(boolean) is 'Supprime les données de jeu test. Simulation par défaut ; suppression réelle uniquement sur validation du porteur de projet.';