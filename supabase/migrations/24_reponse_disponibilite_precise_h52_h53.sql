-- Migration 24 (14/12/2026) : réponse de disponibilité précise (A2, A21).
-- H52 : date absente, impossible ou passée -> aucun créneau, la réponse demande de préciser la date.
-- H53a : capacité (salle trop petite jamais proposée, signalée si demandée nommément).
-- H53b : créneau précis (libre / prise sur ce créneau, avec les plages libres de la salle prise).
-- H53c : plus de personnes que la plus grande salle -> aucune salle, demande transmise à l'office manager.
-- Compatibilité : la colonne texte garde le format de la migration 16 (liste de la journée) pour la version
-- de F5 encore publiée ; la nouvelle version de F5 lit la colonne message.

drop function if exists public.reponse_disponibilite(date);

create function public.reponse_disponibilite(
  p_jour date default null,
  p_salle text default null,
  p_heure_debut integer default null,
  p_heure_fin integer default null,
  p_personnes integer default null)
returns table(jour_fr text, texte text, message text, transmettre boolean)
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_jour_fr text;
  v_texte text;
  v_creneau boolean;
  v_personnes integer;
  v_salle_id uuid;
  v_cap_max integer;
  v_salle_max text;
  v_lignes text := '';
  v_exclues text := '';
  v_intro text;
  v_libre boolean;
  v_plages text;
  r record;
begin
  -- H52 : date absente ou impossible (une date impossible arrive vide depuis F5)
  if p_jour is null then
    return query select null::text, null::text,
      'Nous n''avons pas pu identifier la date de votre demande. Merci de la préciser en répondant à cet email (par exemple : mardi 15/12 de 10 h à 12 h pour 4 personnes).'::text,
      false;
    return;
  end if;

  v_jour_fr := (array['dimanche','lundi','mardi','mercredi','jeudi','vendredi','samedi'])[extract(dow from p_jour)::int + 1]
               || ' ' || to_char(p_jour, 'DD/MM/YYYY');

  -- Colonne texte : format historique (migration 16), conservé pour la compatibilité
  v_texte := case
    when extract(isodow from p_jour) >= 6 then 'Le site est fermé le week-end : aucune salle n''est réservable ce jour-là.'
    when p_jour < (now() at time zone 'Europe/Paris')::date then 'Cette date est déjà passée.'
    else coalesce((select string_agg('- ' || c.salle || ' (' || c.capacite || ' places) : ' || coalesce(nullif(c.plages_libres, ''), 'complète'), E'\n')
                     from public.creneaux_libres(p_jour) c), 'Aucune salle disponible.') end;

  -- H52 : date passée
  if p_jour < (now() at time zone 'Europe/Paris')::date then
    return query select v_jour_fr, v_texte,
      'La date demandée (' || v_jour_fr || ') est déjà passée. Merci de préciser une date à venir en répondant à cet email.',
      false;
    return;
  end if;

  -- H46 : week-end fermé
  if extract(isodow from p_jour) >= 6 then
    return query select v_jour_fr, v_texte,
      'Le site est fermé le week-end : aucune salle n''est réservable le ' || v_jour_fr || '. Merci de choisir un jour du lundi au vendredi.',
      false;
    return;
  end if;

  v_creneau := p_heure_debut is not null and p_heure_fin is not null
               and p_heure_debut between 8 and 19 and p_heure_fin between 9 and 20
               and p_heure_fin > p_heure_debut;
  v_personnes := case when p_personnes between 1 and 100 then p_personnes end;

  if p_salle is not null and btrim(p_salle) <> '' then
    select s.id into v_salle_id from public.salles s
     where s.active and s.nom ilike '%' || btrim(p_salle) || '%'
     order by s.ordre_affichage limit 1;
  end if;

  -- H53c : aucune salle assez grande
  select s.capacite, s.nom into v_cap_max, v_salle_max
    from public.salles s where s.active order by s.capacite desc, s.ordre_affichage limit 1;
  if v_personnes is not null and v_personnes > v_cap_max then
    return query select v_jour_fr, v_texte,
      'Aucune de nos salles n''accueille ' || v_personnes || ' personnes : la plus grande, la ' || lower(left(v_salle_max, 1)) || substr(v_salle_max, 2)
      || ', compte ' || v_cap_max || ' places. Votre demande est transmise à l''équipe WorkNest Lyon, qui vous répondra sous 24 heures ouvrées.',
      true;
    return;
  end if;

  v_intro := case when v_creneau then 'Disponibilité le ' || v_jour_fr || ' de ' || p_heure_debut || ' h à ' || p_heure_fin || ' h'
                  else 'Voici les créneaux libres le ' || v_jour_fr end
             || case when v_personnes is not null then ' pour ' || v_personnes || case when v_personnes > 1 then ' personnes' else ' personne' end else '' end
             || ' :';

  for r in
    select s.id, s.nom, s.capacite, c.plages_libres
      from public.salles s
      join public.creneaux_libres(p_jour) c on c.salle = s.nom
     where s.active
     order by (s.id = v_salle_id) desc nulls last, s.ordre_affichage
  loop
    -- H53a : salle trop petite
    if v_personnes is not null and r.capacite < v_personnes then
      v_exclues := v_exclues || E'\n' || 'La ' || lower(left(r.nom, 1)) || substr(r.nom, 2) || ' (' || r.capacite || ' places) est trop petite pour '
                   || v_personnes || ' personnes.';
      continue;
    end if;

    v_plages := coalesce(nullif(r.plages_libres, ''), 'aucune plage libre');

    if v_creneau then
      -- H53b : créneau précis
      v_libre := not exists (
        select 1 from public.occupations o
         where o.salle_id = r.id and o.statut in ('confirmee', 'active')
           and tstzrange(o.debut, o.fin, '[)') &&
               tstzrange((p_jour + make_interval(hours => p_heure_debut))::timestamp at time zone 'Europe/Paris',
                         (p_jour + make_interval(hours => p_heure_fin))::timestamp at time zone 'Europe/Paris', '[)'));
      v_lignes := v_lignes || E'\n' || '- ' || r.nom || ' (' || r.capacite || ' places) : '
                  || case when v_libre then 'libre de ' || p_heure_debut || ' h à ' || p_heure_fin || ' h.'
                          else 'prise sur ce créneau ; plages libres ce jour : ' || v_plages || '.' end;
    else
      v_lignes := v_lignes || E'\n' || '- ' || r.nom || ' (' || r.capacite || ' places) : ' || v_plages;
    end if;
  end loop;

  return query select v_jour_fr, v_texte,
    v_intro || v_lignes || case when v_exclues <> '' then E'\n' || v_exclues else '' end,
    false;
end;
$function$;

revoke all on function public.reponse_disponibilite(date, text, integer, integer, integer) from public, anon, authenticated;
grant execute on function public.reponse_disponibilite(date, text, integer, integer, integer) to service_role;

comment on function public.reponse_disponibilite(date, text, integer, integer, integer) is
  'F5, réponse automatique de disponibilité (A2, A21, H46, H52, H53). Colonne message : texte de la réponse ; transmettre = vrai si la demande doit être étoilée pour l''office manager (H53c). Colonne texte : format historique (migration 16).';