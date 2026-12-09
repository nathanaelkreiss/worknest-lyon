-- H45 : annuler un blocage futur créé par erreur. Traçabilité conservée (statut 'annule', aucune suppression).
alter table public.occupations drop constraint occupations_coherence_type;
alter table public.occupations add constraint occupations_coherence_type check (
  ((type = 'reservation') and (utilisateur_id is not null) and (tarif_horaire_applique is not null) and (taux_remise_applique is not null)
    and (statut = any (array['confirmee','annulee_a_temps','annulee_tardive','annulee_blocage'])))
  or ((type = 'blocage') and (nullif(trim(motif), '') is not null) and (statut = any (array['active','annule']))));

create or replace function public.annuler_blocage(p_blocage_id uuid)
returns void language plpgsql security definer set search_path to ''
as $$
declare v_b public.occupations;
begin
  if (select auth.uid()) is not null and not public.est_equipe() then
    raise exception 'Réservé à l''office manager et à la fondatrice.' using errcode = '42501';
  end if;
  select * into v_b from public.occupations where id = p_blocage_id and type = 'blocage' and statut = 'active' for update;
  if not found then raise exception 'Blocage introuvable ou déjà annulé.'; end if;
  if v_b.debut <= now() then
    raise exception 'Ce blocage a déjà commencé : utilisez « Lever le blocage ».';
  end if;
  update public.occupations set statut = 'annule', modifie_par = public.mon_utilisateur_id() where id = p_blocage_id;
end; $$;
revoke all on function public.annuler_blocage(uuid) from public, anon;
grant execute on function public.annuler_blocage(uuid) to authenticated;