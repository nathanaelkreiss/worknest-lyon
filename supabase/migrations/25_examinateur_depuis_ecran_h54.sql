-- Migration 25 (14/12/2026) : compte examinateur marqué depuis l'écran 3 (H54, anomalie A20).
-- Pour toute fiche examinatrice : fin de relation au 31/01/2027 au plus tard (H31).
-- Pour une fiche de membre examinatrice : jeu « test » (purges et nettoyage).
-- La case ne peut jamais être décochée (H54, option A).
-- Les comptes d'administration du jury (équipe, jeu « reference », T51) restent tels quels.

create or replace function public.imposer_examinateur()
returns trigger
language plpgsql
set search_path to ''
as $function$
begin
  if tg_op = 'UPDATE' and old.examinateur and not new.examinateur then
    raise exception 'Un compte examinateur ne peut pas redevenir un compte membre : anonymisez la fiche puis recréez-la si besoin.'
      using errcode = 'P0001';
  end if;
  if new.examinateur then
    new.fin_relation := least(coalesce(new.fin_relation, date '2027-01-31'), date '2027-01-31');
    if new.role = 'membre' then
      new.jeu := 'test';
    end if;
  end if;
  return new;
end;
$function$;

revoke all on function public.imposer_examinateur() from public, anon, authenticated;

create trigger imposer_examinateur
  before insert or update of examinateur, role, fin_relation, jeu on public.utilisateurs
  for each row execute function public.imposer_examinateur();

comment on function public.imposer_examinateur() is
  'H54 (A20) : fiche examinatrice = fin de relation au 31/01/2027 au plus tard ; jeu test pour une fiche de membre ; case jamais décochée.';
