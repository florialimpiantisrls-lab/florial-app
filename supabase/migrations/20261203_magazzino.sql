-- Florial (03/12/2026) · Magazzino nell'app: articoli, giacenze, prelievi per tecnico e per commessa
-- Nell'app: Home → «Magazzino».
--   · tutti i ruoli vedono articoli e giacenze, prelevano e rendono materiale (anche con il QR dell'etichetta);
--   · admin e ufficio caricano materiale, creano e modificano articoli, importano l'Excel, stampano le etichette;
--   · solo l'admin fa le rettifiche d'inventario e cancella.
-- Il materiale prelevato da un tecnico compare da solo nel suo rapporto del giorno (Nuovo rapporto → «Materiale
-- prelevato») e al salvataggio resta agganciato al rapporto (colonna rapporti.materiale + movimenti.rapporto_id).
--
-- Questo script crea solo tabelle vuote e permessi: l'anagrafica degli articoli NON sta in questo repository
-- (che è pubblico) — si carica dall'app con «Importa Excel» o a mano.
--
-- Da eseguire una volta nel SQL Editor di Supabase (progetto "florial prova").
-- Solo aggiunte: non tocca né cancella dati esistenti. Si può rieseguire senza problemi.

-- 1) Articoli ----------------------------------------------------------------------------------------
create table if not exists public.magazzino_articoli (
  id              uuid primary key default gen_random_uuid(),
  codice          text not null unique,                 -- es. «MAG-0001»: è quello stampato nel QR
  descrizione     text not null,
  categoria       text,
  marca           text,
  codice_fornitore text,
  unita           text not null default 'pz',           -- pz, m, conf, kg…
  scorta_min      numeric not null default 0,
  ubicazione      text,                                 -- scaffale / ripiano
  prezzo          numeric,                              -- costo unitario (lo vedono solo admin e ufficio)
  attivo          boolean not null default true,
  note            text,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

comment on table public.magazzino_articoli is
  'Anagrafica articoli del magazzino Florial. codice = testo del QR sull''etichetta. '
  'prezzo = costo unitario, mostrato nell''app solo ad admin e ufficio.';

create index if not exists magazzino_articoli_desc_idx on public.magazzino_articoli (lower(descrizione));

-- 2) Movimenti ---------------------------------------------------------------------------------------
-- tipo: carico (+), reso (+), prelievo (−), rettifica (± : quantità con segno, solo admin).
create table if not exists public.magazzino_movimenti (
  id            uuid primary key default gen_random_uuid(),
  articolo_id   uuid not null references public.magazzino_articoli(id) on delete cascade,
  tipo          text not null check (tipo in ('carico', 'prelievo', 'reso', 'rettifica')),
  quantita      numeric not null check (quantita <> 0),
  data          date not null default current_date,
  commessa      text,                                   -- codice o nome della commessa / cantiere
  cliente       text,
  tecnico_nome  text,
  tecnico_id    uuid default auth.uid(),
  rapporto_id   text,                                   -- rapporto a cui è stato agganciato il prelievo
  documento     text,                                   -- per i carichi: DDT / fattura fornitore
  note          text,
  created_at    timestamptz not null default now(),
  constraint magazzino_mov_segno check (tipo = 'rettifica' or quantita > 0)
);

comment on table public.magazzino_movimenti is
  'Registro carichi, prelievi, resi e rettifiche del magazzino. La giacenza è la somma con segno '
  '(carico e reso +, prelievo −, rettifica con il suo segno).';

create index if not exists magazzino_mov_art_idx  on public.magazzino_movimenti (articolo_id);
create index if not exists magazzino_mov_data_idx on public.magazzino_movimenti (data desc, created_at desc);
create index if not exists magazzino_mov_tec_idx  on public.magazzino_movimenti (tecnico_id, data);

-- 3) Giacenze (vista) ----------------------------------------------------------------------------------
create or replace view public.magazzino_giacenze
with (security_invoker = true) as
select a.*,
       coalesce(sum(case m.tipo when 'prelievo' then -m.quantita else m.quantita end), 0) as giacenza
  from public.magazzino_articoli a
  left join public.magazzino_movimenti m on m.articolo_id = a.id
 group by a.id;

comment on view public.magazzino_giacenze is 'Articoli con la giacenza calcolata dai movimenti.';

-- 4) Materiale sul rapporto ------------------------------------------------------------------------------
alter table public.rapporti add column if not exists materiale jsonb not null default '[]'::jsonb;
comment on column public.rapporti.materiale is
  'Materiale prelevato dal magazzino e usato nell''intervento: [{codice, descrizione, quantita, unita}]. Senza prezzi.';

-- 5) Permessi ------------------------------------------------------------------------------------------
alter table public.magazzino_articoli  enable row level security;
alter table public.magazzino_movimenti enable row level security;

-- articoli: tutti leggono; admin e ufficio scrivono; solo admin cancella
drop policy if exists mag_art_lettura on public.magazzino_articoli;
create policy mag_art_lettura on public.magazzino_articoli
  for select to authenticated using (public.mio_ruolo() is not null);

drop policy if exists mag_art_inserimento on public.magazzino_articoli;
create policy mag_art_inserimento on public.magazzino_articoli
  for insert to authenticated with check (public.mio_ruolo() in ('admin', 'ufficio'));

drop policy if exists mag_art_modifica on public.magazzino_articoli;
create policy mag_art_modifica on public.magazzino_articoli
  for update to authenticated
  using (public.mio_ruolo() in ('admin', 'ufficio'))
  with check (public.mio_ruolo() in ('admin', 'ufficio'));

drop policy if exists mag_art_cancellazione on public.magazzino_articoli;
create policy mag_art_cancellazione on public.magazzino_articoli
  for delete to authenticated using (public.mio_ruolo() = 'admin');

-- movimenti: tutti leggono (serve per la giacenza);
-- il tecnico registra solo prelievi e resi a suo nome; admin e ufficio anche i carichi; la rettifica solo l'admin
drop policy if exists mag_mov_lettura on public.magazzino_movimenti;
create policy mag_mov_lettura on public.magazzino_movimenti
  for select to authenticated using (public.mio_ruolo() is not null);

drop policy if exists mag_mov_inserimento on public.magazzino_movimenti;
create policy mag_mov_inserimento on public.magazzino_movimenti
  for insert to authenticated
  with check (
    (public.mio_ruolo() = 'admin')
    or (public.mio_ruolo() = 'ufficio' and tipo <> 'rettifica')
    or (public.mio_ruolo() = 'tecnico' and tipo in ('prelievo', 'reso') and tecnico_id = auth.uid())
  );

-- modifica: admin e ufficio tutto; il tecnico solo i suoi prelievi/resi (per agganciarli al rapporto)
drop policy if exists mag_mov_modifica on public.magazzino_movimenti;
create policy mag_mov_modifica on public.magazzino_movimenti
  for update to authenticated
  using (public.mio_ruolo() in ('admin', 'ufficio') or tecnico_id = auth.uid())
  with check (
    public.mio_ruolo() = 'admin'
    or (public.mio_ruolo() = 'ufficio' and tipo <> 'rettifica')
    or (tecnico_id = auth.uid() and tipo in ('prelievo', 'reso'))
  );

drop policy if exists mag_mov_cancellazione on public.magazzino_movimenti;
create policy mag_mov_cancellazione on public.magazzino_movimenti
  for delete to authenticated using (public.mio_ruolo() = 'admin');

grant select on public.magazzino_giacenze to authenticated;

-- Esito: 2 tabelle, 1 vista, 8 permessi, colonna materiale = pronto
select 'Magazzino: script eseguito' as esito,
       (select count(*) from information_schema.tables
         where table_schema = 'public' and table_name in ('magazzino_articoli', 'magazzino_movimenti')) as tabelle_su_2,
       (select count(*) from information_schema.views
         where table_schema = 'public' and table_name = 'magazzino_giacenze')                           as vista_su_1,
       (select count(*) from pg_policies
         where schemaname = 'public' and tablename in ('magazzino_articoli', 'magazzino_movimenti'))     as permessi_su_8,
       (select count(*) from information_schema.columns
         where table_schema = 'public' and table_name = 'rapporti' and column_name = 'materiale')       as colonna_materiale;
