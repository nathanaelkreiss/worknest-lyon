-- H44 : le référent d'un contrat voit, en lecture seule, les réservations du mois des salariés de son contrat, avec leur montant.
create or replace function public.reservations_de_mon_contrat(p_mois date default null)
returns table(utilisateur_id uuid, prenom text, nom text, est_moi boolean, occupation_id uuid, salle_nom text,
              debut timestamptz, fin timestamptz, statut text, montant numeric)
language plpgsql stable security definer set search_path to ''
as $$
declare
  v_moi uuid := public.mon_utilisateur_id();
  v_contrat uuid;
  v_mois date := coalesce(p_mois, (now() at time zone 'Europe/Paris')::date);
  u record;
begin
  if v_moi is null then
    raise exception 'Compte inactif ou non reconnu.' using errcode = '42501';
  end if;
  select c.id into v_contrat from public.contrats c
   where c.referent_id = v_moi and (c.date_fin is null or c.date_fin >= (now() at time zone 'Europe/Paris')::date)
   limit 1;
  if v_contrat is null then
    raise exception 'Réservé au référent d''un contrat.' using errcode = '42501';
  end if;
  for u in select x.id, x.prenom, x.nom from public.utilisateurs x where x.contrat_id = v_contrat order by x.nom, x.prenom loop
    return query
      select u.id, u.prenom, u.nom, (u.id = v_moi), d.occupation_id, d.salle_nom, d.debut, d.fin, d.statut, d.montant
        from public.detail_mois(p_utilisateur => u.id, p_mois => v_mois) d;
  end loop;
end; $$;

revoke all on function public.reservations_de_mon_contrat(date) from public, anon;
grant execute on function public.reservations_de_mon_contrat(date) to authenticated;