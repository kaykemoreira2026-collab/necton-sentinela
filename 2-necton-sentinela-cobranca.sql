-- =====================================================================
-- Necton Sentinela · TESTE GRÁTIS DE 5 DIAS + COBRANÇA (R$ 20 via PIX)
--
-- COMO USAR (Supabase > SQL Editor > New query > cole tudo > Run):
--   1) Rode ANTES o arquivo necton-sentinela-supabase.sql (cria as tabelas de dados).
--   2) Depois rode ESTE arquivo. Pode rodar de novo sem problema (é seguro repetir).
--
-- COMO FUNCIONA
--   * Quando a pessoa cria a conta, o banco grava a data/hora do início do teste
--     (relógio do SERVIDOR, não do celular, então não dá para burlar mudando a data).
--   * Ela tem 5 dias inteiros (120 horas) de acesso.
--   * Passou disso e sem pagamento, o PRÓPRIO BANCO bloqueia a leitura e a escrita
--     dos dados (RLS). Esconder a tela não bastaria; aqui o bloqueio é de verdade.
--   * Quando o pagamento PIX é confirmado (função do servidor), o acesso é liberado.
-- =====================================================================

-- ---------- 1) Quantos dias de teste (mude aqui se quiser) ----------
create or replace function public.dias_teste()
returns integer language sql immutable
as $$ select 5 $$;

-- ---------- 2) Tabelas ----------
create table if not exists public.assinaturas (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  trial_inicio  timestamptz not null default now(),
  pago_ate      timestamptz,
  isento        boolean not null default false,   -- true = acesso livre (dono do sistema)
  boas_vindas   boolean not null default false,   -- já viu a mensagem dos 5 dias grátis?
  criado_em     timestamptz not null default now()
);

create table if not exists public.pagamentos (
  id           bigint generated always as identity primary key,
  user_id      uuid not null references auth.users(id) on delete cascade,
  mp_id        text not null unique,              -- número do pagamento no Mercado Pago
  valor        numeric(12,2) not null default 0,
  status       text not null default 'pending',   -- pending | approved
  criado_em    timestamptz not null default now(),
  aprovado_em  timestamptz
);
create index if not exists pagamentos_user_idx on public.pagamentos(user_id);

-- Segurança: o app (usuário logado) só pode LER o que é dele. Ninguém grava por fora.
alter table public.assinaturas enable row level security;
alter table public.pagamentos  enable row level security;

drop policy if exists "ver_propria_assinatura" on public.assinaturas;
create policy "ver_propria_assinatura" on public.assinaturas
  for select to authenticated using (user_id = (select auth.uid()));

drop policy if exists "ver_proprios_pagamentos" on public.pagamentos;
create policy "ver_proprios_pagamentos" on public.pagamentos
  for select to authenticated using (user_id = (select auth.uid()));

revoke insert, update, delete, truncate on public.assinaturas from anon, authenticated;
revoke insert, update, delete, truncate on public.pagamentos  from anon, authenticated;
revoke all on public.assinaturas from anon;
revoke all on public.pagamentos  from anon;

-- ---------- 3) Cria a assinatura sozinha quando alguém cria conta ----------
create or replace function public.criar_assinatura()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.assinaturas (user_id) values (new.id) on conflict do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created_assinatura on auth.users;
create trigger on_auth_user_created_assinatura
  after insert on auth.users
  for each row execute function public.criar_assinatura();

-- Quem já tinha conta antes de rodar este arquivo ganha 5 dias a partir de AGORA.
insert into public.assinaturas (user_id)
select id from auth.users
on conflict do nothing;

-- ---------- 4) A regra de acesso (usada pelo bloqueio e pelo app) ----------
create or replace function public.tem_acesso()
returns boolean language sql stable security definer set search_path = ''
as $$
  select coalesce((
    select a.isento
        or now() < greatest(a.trial_inicio + public.dias_teste() * interval '1 day',
                            coalesce(a.pago_ate, '-infinity'::timestamptz))
    from public.assinaturas a
    where a.user_id = (select auth.uid())
  ), false)
$$;

-- O app chama esta função para saber o que mostrar (aviso de dias, bloqueio, etc.)
create or replace function public.meu_acesso()
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  a   public.assinaturas;
  teste_fim timestamptz;
  fim timestamptz;
  pago boolean;
  ativo boolean;
  em_teste boolean;
  dias integer;
begin
  if uid is null then
    return jsonb_build_object('ativo', false, 'logado', false);
  end if;

  select * into a from public.assinaturas where user_id = uid;
  if not found then
    insert into public.assinaturas (user_id) values (uid) on conflict do nothing;
    select * into a from public.assinaturas where user_id = uid;
  end if;

  teste_fim := a.trial_inicio + public.dias_teste() * interval '1 day';
  pago      := a.pago_ate is not null and now() < a.pago_ate;
  fim       := greatest(teste_fim, coalesce(a.pago_ate, teste_fim));
  ativo     := a.isento or now() < fim;
  em_teste  := (not a.isento) and (not pago) and now() < teste_fim;
  dias      := case when now() < fim then ceil(extract(epoch from (fim - now())) / 86400)::int else 0 end;

  return jsonb_build_object(
    'logado', true,
    'ativo', ativo,
    'em_teste', em_teste,
    'isento', a.isento,
    'pago', pago,
    'teste_fim', teste_fim,
    'pago_ate', a.pago_ate,
    'acesso_ate', fim,
    'dias_restantes', dias,
    'dias_teste', public.dias_teste(),
    'boas_vindas', a.boas_vindas,
    'agora', now()
  );
end $$;

-- Marca que a pessoa já viu a mensagem "você tem 5 dias grátis"
create or replace function public.marcar_boas_vindas()
returns void language sql security definer set search_path = ''
as $$
  update public.assinaturas set boas_vindas = true where user_id = (select auth.uid());
$$;

-- Usada SÓ pelo servidor (função PIX/webhook) quando o pagamento é confirmado.
-- É segura para repetir: o mesmo pagamento nunca libera dias duas vezes.
create or replace function public.registrar_pagamento(p_user uuid, p_mp text, p_valor numeric, p_dias integer)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare n integer;
begin
  insert into public.assinaturas (user_id) values (p_user) on conflict do nothing;

  insert into public.pagamentos (user_id, mp_id, valor, status)
  values (p_user, p_mp, p_valor, 'pending')
  on conflict (mp_id) do nothing;

  update public.pagamentos
     set status = 'approved', aprovado_em = now(), valor = p_valor
   where mp_id = p_mp and user_id = p_user and status <> 'approved';
  get diagnostics n = row_count;
  if n = 0 then return false; end if;   -- já tinha sido aprovado antes (ou não é desta pessoa)

  update public.assinaturas a
     set pago_ate = greatest(coalesce(a.pago_ate, now()),
                             a.trial_inicio + public.dias_teste() * interval '1 day',
                             now()) + (p_dias * interval '1 day')
   where a.user_id = p_user;
  return true;
end $$;

-- Quem pode chamar o quê
revoke execute on function public.tem_acesso()                                  from public, anon;
revoke execute on function public.meu_acesso()                                  from public, anon;
revoke execute on function public.marcar_boas_vindas()                          from public, anon;
revoke execute on function public.registrar_pagamento(uuid, text, numeric, integer) from public, anon, authenticated;
revoke execute on function public.criar_assinatura()                            from public, anon, authenticated;
grant  execute on function public.tem_acesso()          to authenticated;
grant  execute on function public.meu_acesso()          to authenticated;
grant  execute on function public.marcar_boas_vindas()  to authenticated;
grant  execute on function public.registrar_pagamento(uuid, text, numeric, integer) to service_role;

-- ---------- 5) O bloqueio de verdade: dados só com acesso ativo ----------
do $$
declare t text;
begin
  foreach t in array array['gro','plano','trein','eso','log'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists "dono_acessa" on public.%I', t);
    execute format('drop policy if exists "dono_com_acesso" on public.%I', t);
    execute format(
      'create policy "dono_com_acesso" on public.%I for all to authenticated
         using (user_id = (select auth.uid()) and (select public.tem_acesso()))
         with check (user_id = (select auth.uid()) and (select public.tem_acesso()))', t);
  end loop;
end $$;

-- =====================================================================
-- PASSO FINAL (importante): deixe a SUA conta com acesso livre, sem limite.
-- Troque o e-mail abaixo pelo e-mail com que VOCÊ se cadastrou no app e rode:
--
--   update public.assinaturas set isento = true
--   where user_id = (select id from auth.users where email = 'kaykemoreira2026@gmail.com');
--
-- Para ver quem está em teste / pago:
--   select u.email, a.trial_inicio, a.pago_ate, a.isento
--   from public.assinaturas a join auth.users u on u.id = a.user_id order by a.criado_em desc;
-- =====================================================================
