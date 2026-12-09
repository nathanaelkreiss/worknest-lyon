-- H46 (04/12) : site ouvert du lundi au vendredi ; aucune occupation (réservation ou blocage) le samedi ni le dimanche.
alter table public.occupations
  add constraint occupations_jours_ouvres
  check (extract(isodow from (debut at time zone 'Europe/Paris')) between 1 and 5);
comment on constraint occupations_jours_ouvres on public.occupations is 'H46 : réservations et blocages du lundi au vendredi uniquement (heure de Paris).';