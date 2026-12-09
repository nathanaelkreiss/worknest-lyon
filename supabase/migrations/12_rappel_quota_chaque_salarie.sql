-- H37 (décision du 02/12) : chaque salarié d'un contrat reçoit son rappel, avec le solde commun du contrat.
create or replace function public.membres_a_rappeler(p_mois date default null)
returns table (utilisateur_id uuid, prenom text, email text, perimetre text, quota_h numeric, restant_h numeric, fin_mois date)
language plpgsql stable security definer set search_path = '' as $$
declare v_m date := coalesce(p_mois, (now() at time zone 'Europe/Paris')::date); u record; s record;
begin
  for u in
    select ut.id, ut.prenom, ut.email
      from public.utilisateurs ut
     where ut.role = 'membre'
       and (ut.fin_relation is null or ut.fin_relation >= v_m)
  loop
    select * into s from public.solde_quota(u.id, v_m);
    if s.restant_h > 0 then
      return query select u.id, u.prenom, u.email, s.perimetre, s.quota_h, round(s.restant_h, 1), s.fin_mois;
    end if;
  end loop;
end; $$;
revoke all on function public.membres_a_rappeler(date) from public, anon, authenticated;
grant execute on function public.membres_a_rappeler(date) to service_role;