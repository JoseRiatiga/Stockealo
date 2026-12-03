// 0.18.14: retirada. Las cuentas del sistema anterior ya pasaron al actual.
Deno.serve(() =>
  new Response(JSON.stringify({ migrated: false, error: 'gone' }), {
    status: 410,
    headers: { 'Content-Type': 'application/json' },
  }),
);
