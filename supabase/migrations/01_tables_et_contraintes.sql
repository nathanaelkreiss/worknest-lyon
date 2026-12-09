-- WorkNest MVP Lyon · Étape 1 : tables, contraintes, RLS activée (aucune politique = tout refusé)
create extension if not exists btree_gist with schema extensions;

create or replace function public.maj_modifie_le() returns trigger
language plpgsql set search_path = '' as $$
begin new.modifie_le := now(); return new; end; $$;

create or replace function public.calcul_purge_demande() returns trigger
language plpgsql set search_path = '' as $$
begin new.contenu_purge_le := new.recue_le + interval '1 year'; return new; end; $$;

create table public.formules (
  id uuid primary key default gen_random_uuid(),
  nom text not null unique,
  quota_mensuel_h numeric(5,2) not null check (quota_mensuel_h >= 0),
  tarif_horaire numeric(8,2) not null default 20 check (tarif_horaire >= 0),
  seuil_remise_h int not null default 5 check (seuil_remise_h > 0),
  taux_remise numeric(4,2) not null default 0.20 check (taux_remise between 0 and 1),
  penalite_annulation_h numeric(8,2) not null default 20 check (penalite_annulation_h >= 0),
  delai_annulation_h int not null default 24 check (delai_annulation_h >= 0),
  created_at timestamptz not null default now()
);
comment on table public.formules is 'Formules d''abonnement et tarifs en vigueur (H1 à H5). Le tarif est recopié sur chaque réservation.';

create table public.contrats (
  id uuid primary key default gen_random_uuid(),
  raison_sociale text not null,
  referent_id uuid,
  formule_id uuid not null references public.formules(id),
  nombre_postes int not null check (nombre_postes > 0),
  date_debut date not null,
  date_fin date,
  modifie_par uuid,
  modifie_le timestamptz not null default now(),
  created_at timestamptz not null default now(),
  check (date_fin is null or date_fin >= date_debut)
);
comment on table public.contrats is 'Contrats entreprise : quota de 10 h par contrat quel que soit le nombre de postes (H4).';

create table public.utilisateurs (
  id uuid primary key default gen_random_uuid(),
  auth_id uuid unique references auth.users(id) on delete set null,
  role text not null default 'membre' check (role in ('membre','office_manager','fondatrice')),
  prenom text not null,
  nom text not null,
  email text not null,
  telephone text,
  formule_id uuid references public.formules(id),
  contrat_id uuid references public.contrats(id),
  debut_relation date not null default current_date,
  fin_relation date,
  modifie_par uuid references public.utilisateurs(id),
  modifie_le timestamptz not null default now(),
  created_at timestamptz not null default now(),
  check (fin_relation is null or fin_relation >= debut_relation),
  check (role <> 'membre' or formule_id is not null or contrat_id is not null)
);
create unique index utilisateurs_email_unique on public.utilisateurs (lower(email));
comment on table public.utilisateurs is 'Membres et équipe du site. Statut actif ou inactif calculé à partir de fin_relation, jamais saisi.';
comment on column public.utilisateurs.auth_id is 'Compte Supabase Auth, rempli à l''invitation (écart à l''ERD V3 validé le 30/11).';

alter table public.contrats
  add constraint contrats_referent_fk foreign key (referent_id) references public.utilisateurs(id),
  add constraint contrats_modifie_par_fk foreign key (modifie_par) references public.utilisateurs(id);

create table public.salles (
  id uuid primary key default gen_random_uuid(),
  nom text not null unique,
  capacite int not null check (capacite > 0),
  equipements text[] not null default '{}',
  photo_url text,
  photo_alt text,
  ordre_affichage int not null default 1,
  active boolean not null default true,
  created_at timestamptz not null default now(),
  check (photo_url is null or nullif(trim(photo_alt),'') is not null)
);
comment on table public.salles is 'Salles du site. Capacités, équipements et photos fictifs (H25). Texte alternatif obligatoire si une photo est renseignée.';

create table public.occupations (
  id uuid primary key default gen_random_uuid(),
  salle_id uuid not null references public.salles(id),
  type text not null check (type in ('reservation','blocage')),
  utilisateur_id uuid references public.utilisateurs(id),
  debut timestamptz not null,
  fin timestamptz not null,
  statut text not null,
  motif text,
  tarif_horaire_applique numeric(8,2),
  taux_remise_applique numeric(4,2),
  canal text not null default 'site' check (canal in ('site','email','telephone')),
  saisie_par uuid references public.utilisateurs(id),
  annulee_le timestamptz,
  modifie_par uuid references public.utilisateurs(id),
  modifie_le timestamptz not null default now(),
  created_at timestamptz not null default now(),
  constraint occupations_periode check (fin > debut),
  constraint occupations_heures_pleines check (
    date_trunc('hour', debut at time zone 'Europe/Paris') = debut at time zone 'Europe/Paris'
    and date_trunc('hour', fin at time zone 'Europe/Paris') = fin at time zone 'Europe/Paris'),
  constraint occupations_plage_8h_20h check (
    (debut at time zone 'Europe/Paris')::time >= time '08:00'
    and (fin at time zone 'Europe/Paris') <= date_trunc('day', debut at time zone 'Europe/Paris') + interval '20 hours'),
  constraint occupations_coherence_type check (
    (type = 'reservation' and utilisateur_id is not null and tarif_horaire_applique is not null
       and taux_remise_applique is not null
       and statut in ('confirmee','annulee_a_temps','annulee_tardive','annulee_blocage'))
    or (type = 'blocage' and nullif(trim(motif),'') is not null and statut = 'active')),
  constraint occupations_sans_chevauchement exclude using gist (
    salle_id with =, tstzrange(debut, fin, '[)') with &&) where (statut in ('confirmee','active'))
);
comment on table public.occupations is 'Réservations (membre) et blocages (motif) d''une salle. Aucun chevauchement actif possible. Rien n''est supprimé : changement de statut uniquement.';
comment on constraint occupations_sans_chevauchement on public.occupations is 'Anti-doublon (Must 2) : deux occupations actives ne peuvent pas se chevaucher sur une même salle.';

create table public.demandes (
  id uuid primary key default gen_random_uuid(),
  utilisateur_id uuid references public.utilisateurs(id),
  occupation_id uuid references public.occupations(id),
  canal text not null check (canal in ('email','formulaire')),
  expediteur_email text not null,
  statut_expediteur text not null check (statut_expediteur in ('membre_actif','inactif','inconnu')),
  intention text check (intention in ('disponibilite','cout','annulation','autre')),
  reponse_mode text check (reponse_mode in ('envoi_auto','draft','transmise')),
  statut text not null default 'recue' check (statut in ('recue','repondue','draft_cree','transmise_office_manager')),
  contenu text,
  reponse text,
  recue_le timestamptz not null default now(),
  contenu_purge_le timestamptz
);
comment on table public.demandes is 'Demandes entrantes (email, formulaire). Contenu et réponse purgés après 1 an (contenu_purge_le, calculé à l''insertion).';
create trigger calcul_purge before insert or update of recue_le on public.demandes for each row execute function public.calcul_purge_demande();

create index on public.contrats (referent_id);
create index on public.contrats (formule_id);
create index on public.utilisateurs (formule_id);
create index on public.utilisateurs (contrat_id);
create index on public.occupations (utilisateur_id);
create index on public.occupations (salle_id, debut);
create index on public.demandes (utilisateur_id);
create index on public.demandes (occupation_id);

create trigger maj_modifie_le before update on public.utilisateurs for each row execute function public.maj_modifie_le();
create trigger maj_modifie_le before update on public.contrats for each row execute function public.maj_modifie_le();
create trigger maj_modifie_le before update on public.occupations for each row execute function public.maj_modifie_le();

alter table public.formules enable row level security;
alter table public.contrats enable row level security;
alter table public.utilisateurs enable row level security;
alter table public.salles enable row level security;
alter table public.occupations enable row level security;
alter table public.demandes enable row level security;