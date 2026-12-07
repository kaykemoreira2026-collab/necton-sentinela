// =====================================================================
// Função "pix"  ·  Necton Sentinela
// Chamada pelo app (usuário logado). Duas ações:
//   { acao: "criar" }     -> gera um PIX de R$ 20 no Mercado Pago e devolve o QR Code
//   { acao: "verificar" } -> consulta o Mercado Pago e libera o acesso se já houver pagamento
// O acesso só é liberado aqui no servidor, depois de CONSULTAR o pagamento no
// Mercado Pago. O app (navegador) nunca consegue se liberar sozinho.
// =====================================================================
const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const ANON_KEY = Deno.env.get('SUPABASE_ANON_KEY')!;
const MP_TOKEN = Deno.env.get('MP_ACCESS_TOKEN') ?? '';
const VALOR = Number(Deno.env.get('VALOR_PAGAMENTO') ?? '20');          // R$
const DIAS = Number(Deno.env.get('DIAS_POR_PAGAMENTO') ?? '30');        // dias de acesso por pagamento

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...CORS, 'Content-Type': 'application/json' } });

async function getUser(jwt: string): Promise<{ id: string; email: string } | null> {
  if (!jwt) return null;
  const r = await fetch(`${SUPABASE_URL}/auth/v1/user`, { headers: { apikey: ANON_KEY, Authorization: `Bearer ${jwt}` } });
  if (!r.ok) return null;
  const u = await r.json();
  return u?.id ? { id: u.id, email: u.email } : null;
}

// Só libera se o pagamento for REAL: aprovado, desta pessoa, em reais e com o valor certo.
async function aplicar(p: any, userId: string): Promise<boolean> {
  if (!p || p.status !== 'approved') return false;
  if (p.external_reference !== userId) return false;
  if (p.currency_id && p.currency_id !== 'BRL') return false;
  if (!(Number(p.transaction_amount) >= VALOR)) return false;
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/registrar_pagamento`, {
    method: 'POST',
    headers: { apikey: SERVICE_KEY, Authorization: `Bearer ${SERVICE_KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_user: userId, p_mp: String(p.id), p_valor: Number(p.transaction_amount), p_dias: DIAS }),
  });
  if (!r.ok) throw new Error(`registrar_pagamento falhou: ${r.status} ${await r.text()}`);
  return (await r.json()) === true;
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS });
  try {
    if (req.method !== 'POST') return json({ erro: 'Método não permitido.' }, 405);
    const jwt = (req.headers.get('Authorization') || '').replace(/^Bearer\s+/i, '');
    const user = await getUser(jwt);
    if (!user) return json({ erro: 'Sessão expirada. Entre novamente.' }, 401);
    if (!MP_TOKEN) return json({ erro: 'O pagamento ainda não foi configurado. Fale com o administrador.' }, 503);

    const body = await req.json().catch(() => ({}));

    if (body.acao === 'criar') {
      const r = await fetch('https://api.mercadopago.com/v1/payments', {
        method: 'POST',
        headers: { Authorization: `Bearer ${MP_TOKEN}`, 'Content-Type': 'application/json', 'X-Idempotency-Key': crypto.randomUUID() },
        body: JSON.stringify({
          transaction_amount: VALOR,
          description: 'Necton Sentinela - acesso',
          payment_method_id: 'pix',
          payer: { email: user.email },
          external_reference: user.id,
          notification_url: `${SUPABASE_URL}/functions/v1/webhook-mp`,
        }),
      });
      const p = await r.json().catch(() => ({}));
      const td = p?.point_of_interaction?.transaction_data;
      if (!r.ok || !td?.qr_code) {
        console.error('Mercado Pago recusou a criação do PIX', r.status, JSON.stringify(p));
        return json({ erro: 'Não foi possível gerar o PIX agora. Tente novamente em instantes.' }, 502);
      }
      return json({ id: String(p.id), qr_code: td.qr_code, qr_code_base64: td.qr_code_base64, valor: VALOR });
    }

    if (body.acao === 'verificar') {
      const r = await fetch(
        `https://api.mercadopago.com/v1/payments/search?external_reference=${encodeURIComponent(user.id)}&sort=date_created&criteria=desc&limit=10`,
        { headers: { Authorization: `Bearer ${MP_TOKEN}` } });
      if (!r.ok) return json({ erro: 'Não foi possível consultar o pagamento agora.' }, 502);
      const lista = (await r.json())?.results ?? [];
      let liberou = false;
      for (const p of lista) if (await aplicar(p, user.id)) liberou = true;
      return json({ ok: true, liberou });
    }

    return json({ erro: 'Ação inválida.' }, 400);
  } catch (e) {
    console.error(e);
    return json({ erro: 'Erro interno. Tente novamente.' }, 500);
  }
});
