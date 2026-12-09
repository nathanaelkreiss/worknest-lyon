-- Étape 3 : règles RLS selon la matrice des droits V2 (30/11) et les arbitrages du 01/12.
-- Tout reste refusé par défaut ; aucune suppression par la clé publique (seules les purges F7 suppriment, avec la clé de service).

-- 1. Fonctions d'identité : relient le compte connecté (Supabase Auth) à sa fiche. Un compte inactif n'a plus de rôle.
create or replace function public.mon_utilisateur_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select u.id from public.utilisateurs u
   where u.auth_id = (select auth.uid())
     and (u.fin_relation is null or u.fin_relation >= (now() at time zone 'Europe/Paris')::date)
$$;
create or replace function public.mon_role() returns text
language sql stable security definer set search_path = '' as $$
  select u.role from public.utilisateurs u
   where u.auth_id = (select auth.uid())
     and (u.fin_relation is null or u.fin_relation >= (now() at time zone 'Europe/Paris')::date)
$$;
create or replace function public.est_equipe() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce(public.mon_role() in ('office_manager','fondatrice'), false)
$$;
revoke all on function public.mon_utilisateur_id(), public.mon_role(), public.est_equipe() from public, anon;
grant execute on function public.mon_utilisateur_id(), public.mon_role(), public.est_equipe() to authenticated;

-- 2. Aucune suppression via la clé publique, aucun accès anonyme aux tables.
revoke delete on public.formules, public.contrats, public.utilisateurs, public.salles, public.occupations, public.demandes from anon, authenticated;
revoke all on public.formules, public.contrats, public.utilisateurs, public.salles, public.occupations, public.demandes from anon;

-- 3. SALLES : tout compte actif lit les salles actives ; l'équipe lit tout, ajoute, modifie.
create policy salles_lecture on public.salles for select to authenticated
  using ((active and public.mon_role() is not null) or public.est_equipe());
create policy salles_ajout_equipe on public.salles for insert to authenticated
  with check (public.est_equipe());
create policy salles_modif_equipe on public.salles for update to authenticated
  using (public.est_equipe()) with check (public.est_equipe());

-- 4. FORMULES : lecture pour tout compte actif ; tarifs modifiables par la fondatrice seule.
create policy formules_lecture on public.formules for select to authenticated
  using (public.mon_role() is not null);
create policy formules_modif_fondatrice on public.formules for update to authenticated
  using (public.mon_role() = 'fondatrice') with check (public.mon_role() = 'fondatrice');

-- 5. UTILISATEURS : le membre lit sa fiche (aucune modification dans le MVP, décision du 01/12) ; l'équipe lit, ajoute, modifie.
create policy utilisateurs_lecture on public.utilisateurs for select to authenticated
  using (id = public.mon_utilisateur_id() or public.est_equipe());
create policy utilisateurs_ajout_equipe on public.utilisateurs for insert to authenticated
  with check (public.est_equipe());
create policy utilisateurs_modif_equipe on public.utilisateurs for update to authenticated
  using (public.est_equipe()) with check (public.est_equipe());

-- Seule la fondatrice attribue un rôle autre que membre (la RLS ne voit pas les colonnes : contrôle par déclencheur).
-- Ne s'applique qu'aux comptes connectés : n8n (clé de service) et l'éditeur SQL ne sont pas concernés.
create or replace function public.controler_attribution_role() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then return new; end if;
  if (tg_op = 'INSERT' and new.role <> 'membre') or (tg_op = 'UPDATE' and new.role is distinct from old.role) then
    if coalesce(public.mon_role(), '') <> 'fondatrice' then
      raise exception 'Seule la fondatrice peut attribuer un rôle (rôle demandé : %)', new.role using errcode = '42501';
    end if;
  end if;
  return new;
end; $$;
revoke all on function public.controler_attribution_role() from public, anon, authenticated;
create trigger controler_attribution_role before insert or update of role on public.utilisateurs
  for each row execute function public.controler_attribution_role();

-- 6. CONTRATS : le référent lit le sien ; l'équipe lit, ajoute, modifie.
create policy contrats_lecture on public.contrats for select to authenticated
  using (referent_id = public.mon_utilisateur_id() or public.est_equipe());
create policy contrats_ajout_equipe on public.contrats for insert to authenticated
  with check (public.est_equipe());
create policy contrats_modif_equipe on public.contrats for update to authenticated
  using (public.est_equipe()) with check (public.est_equipe());

-- 7. OCCUPATIONS : le membre lit uniquement ses réservations (il réserve et annule par les fonctions de l'étape 4) ;
-- le planning des membres passera par une fonction de disponibilités sans nom ni motif. L'équipe lit, ajoute, modifie.
create policy occupations_lecture on public.occupations for select to authenticated
  using ((type = 'reservation' and utilisateur_id = public.mon_utilisateur_id()) or public.est_equipe());
create policy occupations_ajout_equipe on public.occupations for insert to authenticated
  with check (public.est_equipe());
create policy occupations_modif_equipe on public.occupations for update to authenticated
  using (public.est_equipe()) with check (public.est_equipe());

-- 8. DEMANDES : office manager et fondatrice lisent (contenu compris, décision du 01/12) et modifient le statut.
create policy demandes_lecture_equipe on public.demandes for select to authenticated
  using (public.est_equipe());
create policy demandes_modif_equipe on public.demandes for update to authenticated
  using (public.est_equipe()) with check (public.est_equipe());

-- 9. Référent : prénom et nom des salariés de son contrat uniquement (minimisation, décision du 01/12).
create or replace function public.salaries_de_mon_contrat() returns table (prenom text, nom text)
language sql stable security definer set search_path = '' as $$
  select u.prenom, u.nom
    from public.utilisateurs u
    join public.contrats c on c.id = u.contrat_id
   where c.referent_id = public.mon_utilisateur_id()
     and u.id <> c.referent_id
   order by u.nom, u.prenom
$$;
revoke all on function public.salaries_de_mon_contrat() from public, anon;
grant execute on function public.salaries_de_mon_contrat() to authenticated;
comment on function public.salaries_de_mon_contrat() is 'Référent : prénom et nom des salariés de son contrat, sans email ni téléphone (minimisation RGPD).';