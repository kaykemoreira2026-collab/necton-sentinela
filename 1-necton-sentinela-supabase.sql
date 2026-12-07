-- =====================================================================
-- Necton Sentinela · tabelas do Supabase (plano gratuito)
-- Como usar: Supabase > SQL Editor > New query > cole tudo > Run.
-- Cada pessoa logada só enxerga e altera os PRÓPRIOS registros (RLS).
-- =====================================================================

-- GRO · Inventário de riscos
create table if not exists public.gro (
  id        bigint generated always as identity primary key,
  user_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  setor     text not null default '',
  cargo     text not null default '',
  exp       integer not null default 0,
  perigo    text not null default '',
  grupo     text not null default 'Físico',
  agravo    text not null default '',
  tipo      text not null default 'Qualitativa',
  medidas   text not null default '',
  sev       smallint not null default 1 check (sev between 1 and 3),
  prob      smallint not null default 1 check (prob between 1 and 3),
  acao      text not null default '',
  esocial   text not null default '',
  limite    text not null default '',
  valor     text not null default '',
  insal     text not null default 'Não',
  apos      text not null default 'Não',
  ca        text not null default '',
  reg       date
);

-- Plano de ação (NR-1.5.5.2)
create table if not exists public.plano (
  id        bigint generated always as identity primary key,
  user_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  setor     text not null default '',
  risco     text not null default '',
  medida    text not null default '',
  hier      text not null default '',
  resp      text not null default '',
  ini       date,
  lim       date,
  status    text not null default 'Planejado',
  custo     numeric(12,2) not null default 0
);

-- Matriz de treinamentos
create table if not exists public.trein (
  id        bigint generated always as identity primary key,
  user_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  nr        text not null default '',
  carga     text not null default '',
  period    text not null default 'Anual',
  ultimo    date,
  venc      date
);

-- Laudos técnicos e eventos eSocial
create table if not exists public.eso (
  id        bigint generated always as identity primary key,
  user_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  doc       text not null default '',
  evento    text not null default '',
  resp      text not null default '',
  art       text not null default '',
  emissao   date,
  rev       date,
  status    text not null default ''
);

-- Sync Activity (histórico de ações)
create table if not exists public.log (
  id        bigint generated always as identity primary key,
  user_id   uuid not null default auth.uid() references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  texto     text not null default '',
  ts        bigint not null default (extract(epoch from now()) * 1000)::bigint,
  autor     text not null default ''
);

-- Índices
create index if not exists gro_user_idx   on public.gro(user_id);
create index if not exists plano_user_idx on public.plano(user_id);
create index if not exists trein_user_idx on public.trein(user_id);
create index if not exists eso_user_idx   on public.eso(user_id);
create index if not exists log_user_idx   on public.log(user_id, ts desc);

-- Segurança (RLS): cada usuário só acessa as próprias linhas
do $$
declare t text;
begin
  foreach t in array array['gro','plano','trein','eso','log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists "dono_acessa" on public.%I', t);
    execute format(
      'create policy "dono_acessa" on public.%I for all to authenticated
         using (user_id = (select auth.uid()))
         with check (user_id = (select auth.uid()))', t);
  end loop;
end $$;
