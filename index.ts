// =====================================================================
// Função "webhook-mp"  ·  Necton Sentinela
// O Mercado Pago chama esta função sozinho quando um PIX é pago.
// Importante: NÃO confiamos no que chega na chamada. Só pegamos o número do
// pagamento e CONSULTAMOS o Mercado Pago com a nossa chave para confirmar.
// Esta função precisa estar com "Verify JWT" DESLIGADO (o Mercado Pago não tem login).
// =====================================================================
const SUPABASE_URL = Deno.env.get('SUPABASE_URL')!;
const SERVICE_KEY = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
const MP_TOKEN = Deno.env.get('MP_ACCESS_TOKEN') ?? '';
const VALOR = Number(Deno.env.get('VALOR_PAGAMENTO') ?? '20');
const DIAS = Number(Deno.env.get('DIAS_POR_PAGAMENTO') ?? '30');
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const ok = (body: unknown = { ok: true }, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json' } });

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
  try {
    if (!MP_TOKEN) return ok({ ignorado: 'sem configuração' });
    const url = new URL(req.url);
    const body = await req.json().catch(() => ({}));
    const tipo = body?.type ?? body?.topic ?? url.searchParams.get('type') ?? url.searchParams.get('topic');
    if (tipo && tipo !== 'payment') return ok({ ignorado: 'não é pagamento' });

    const id = String(body?.data?.id ?? url.searchParams.get('data.id') ?? url.searchParams.get('id') ?? '');
    if (!/^\d{3,20}$/.test(id)) return ok({ ignorado: 'sem número de pagamento' });

    const r = await fetch(`https://api.mercadopago.com/v1/payments/${id}`, { headers: { Authorization: `Bearer ${MP_TOKEN}` } });
    if (r.status === 404) return ok({ ignorado: 'pagamento não existe' });
    if (!r.ok) return ok({ erro: 'falha ao consultar o Mercado Pago' }, 502);   // 5xx faz o Mercado Pago tentar de novo
    const p = await r.json();

    const userId = String(p?.external_reference ?? '');
    if (!UUID.test(userId)) return ok({ ignorado: 'referência inválida' });
    const liberou = await aplicar(p, userId);
    return ok({ ok: true, liberou });
  } catch (e) {
    console.error(e);
    return ok({ erro: 'erro interno' }, 500);
  }
});
