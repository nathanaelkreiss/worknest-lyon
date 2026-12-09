-- Migration 22 : verrous sur les fiches (H47 : fiche anonymisée figée ; H48 : fiches de l'équipe)
create or replace function public.proteger_fiches()
returns trigger language plpgsql
set search_path to ''
as $$
begin
  if old.email like 'anonyme-%@anonyme.invalid'
     and (new.prenom is distinct from old.prenom
       or new.nom is distinct from old.nom
       or new.email is distinct from old.email
       or new.telephone is distinct from old.telephone
       or new.auth_id is distinct from old.auth_id
       or new.role is distinct from old.role) then
    raise exception 'Cette personne est anonymisée : ses informations ne peuvent plus être modifiées.'
      using errcode = 'P0001';
  end if;

  if (select auth.uid()) is not null
     and old.role <> 'membre'
     and coalesce(public.mon_role(), '') <> 'fondatrice'
     and old.id is distinct from public.mon_utilisateur_id() then
    raise exception 'Seule la fondatrice peut modifier la fiche d''un membre de l''équipe.'
      using errcode = '42501';
  end if;

  return new;
end; $$;

create trigger proteger_fiches
before update on public.utilisateurs
for each row execute function public.proteger_fiches();