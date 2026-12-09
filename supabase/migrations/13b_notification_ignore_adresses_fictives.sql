do $$
declare v_def text;
begin
  select pg_get_functiondef('public.notifier_reservation_confirmee'::regproc) into v_def;
  if position('.invalid' in v_def) = 0 then
    v_def := replace(v_def,
      '   where u.id = new.utilisateur_id;',
      '   where u.id = new.utilisateur_id;' || chr(10) ||
      '  -- Adresse fictive (domaine réservé .invalid) : aucune notification' || chr(10) ||
      '  if lower(coalesce(v_user.email, '''')) like ''%.invalid'' then return new; end if;');
    execute v_def;
  end if;
end $$;