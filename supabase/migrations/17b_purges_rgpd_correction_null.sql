do $do$
declare v_def text;
begin
  v_def := pg_get_functiondef('public.purger_donnees_rgpd(boolean,date)'::regprocedure);
  v_def := replace(v_def,
    'and not (utilisateur_id = any(v_users) or occupation_id = any(v_occs))',
    'and not coalesce(utilisateur_id = any(v_users), false) and not coalesce(occupation_id = any(v_occs), false)');
  execute v_def;
end $do$;
revoke all on function public.purger_donnees_rgpd(boolean, date) from public, anon, authenticated;
grant execute on function public.purger_donnees_rgpd(boolean, date) to service_role;