-- F5 : texte prêt à envoyer des créneaux libres d'un jour (une seule ligne par appel), lecture seule.
create or replace function public.reponse_disponibilite(p_jour date)
returns table(jour_fr text, texte text)
language sql stable security definer set search_path to ''
as $function$
  select (array['dimanche','lundi','mardi','mercredi','jeudi','vendredi','samedi'])[extract(dow from p_jour)::int + 1] || ' ' || to_char(p_jour, 'DD/MM/YYYY'),
         case when extract(isodow from p_jour) >= 6 then 'Le site est fermé le week-end : aucune salle n''est réservable ce jour-là.'
              when p_jour < (now() at time zone 'Europe/Paris')::date then 'Cette date est déjà passée.'
              else coalesce((select string_agg('- ' || c.salle || ' (' || c.capacite || ' places) : ' || coalesce(nullif(c.plages_libres, ''), 'complète'), E'\n')
                               from public.creneaux_libres(p_jour) c), 'Aucune salle disponible.') end
$function$;
revoke all on function public.reponse_disponibilite(date) from public, anon, authenticated;
grant execute on function public.reponse_disponibilite(date) to service_role;