-- 1. Marquage du jeu de données : reference (personas et tests numérotés), demo (base fictive), test (tout ajout ultérieur)
alter table public.utilisateurs add column if not exists jeu text not null default 'test';
alter table public.contrats     add column if not exists jeu text not null default 'test';
alter table public.occupations  add column if not exists jeu text not null default 'test';
alter table public.demandes     add column if not exists jeu text not null default 'test';
alter table public.utilisateurs add constraint utilisateurs_jeu_check check (jeu in ('reference','demo','test'));
alter table public.contrats     add constraint contrats_jeu_check     check (jeu in ('reference','demo','test'));
alter table public.occupations  add constraint occupations_jeu_check  check (jeu in ('reference','demo','test'));
alter table public.demandes     add constraint demandes_jeu_check     check (jeu in ('reference','demo','test'));
update public.utilisateurs set jeu = 'reference';
update public.contrats     set jeu = 'reference';
update public.occupations  set jeu = 'reference';
update public.demandes     set jeu = 'reference';
comment on column public.utilisateurs.jeu is 'reference = personas et tests numérotés (conservés) ; demo = base fictive de démonstration ; test = ajout ultérieur, nettoyable';

-- 2. Aucun rappel F4 vers une adresse fictive (domaine réservé .invalid, RFC 2606)
create or replace function public.membres_a_rappeler(p_mois date default null::date)
 returns table(utilisateur_id uuid, prenom text, email text, perimetre text, quota_h numeric, restant_h numeric, fin_mois date)
 language plpgsql stable security definer set search_path to ''
as $function$
declare v_m date := coalesce(p_mois, (now() at time zone 'Europe/Paris')::date); u record; s record;
begin
  for u in
    select ut.id, ut.prenom, ut.email
      from public.utilisateurs ut
     where ut.role = 'membre'
       and (ut.fin_relation is null or ut.fin_relation >= v_m)
       and lower(ut.email) not like '%.invalid'
  loop
    select * into s from public.solde_quota(u.id, v_m);
    if s.restant_h > 0 then
      return query select u.id, u.prenom, u.email, s.perimetre, s.quota_h, round(s.restant_h, 1), s.fin_mois;
    end if;
  end loop;
end; $function$;