// Read-only checks against the isolated Nginx container; never targets production.
import test from 'node:test';
import assert from 'node:assert/strict';
const base = process.env.SEO_TEST_URL ?? 'http://127.0.0.1:4476';
assert.ok(['localhost', '127.0.0.1', '[::1]'].includes(new URL(base).hostname));
for (const path of ['/', '/precios', '/funciones', '/facturacion-electronica', '/facturacion-electronica/', '/punto-de-venta-republica-dominicana', '/software-de-facturacion', '/sitemap.xml', '/robots.txt', '/img/devices.webp']) {
  test(`Nginx public SEO ${path}`, async () => {
    const result = await fetch(base + path, { signal: AbortSignal.timeout(10000) });
    assert.equal(result.status, 200);
    assert.ok(!result.headers.get('x-robots-tag')?.includes('noindex'));
    if (path.includes('electronica') || path.includes('dominicana') || path.includes('software-de-facturacion')) {
      const body = await result.text();
      assert.ok(!body.includes('flutter_bootstrap.js'));
      assert.ok(body.includes('<h1>'));
    }
  });
}
for (const path of ['/support', '/contact', '/support/']) {
  test(`old contact redirects permanently ${path}`, async () => {
    const result = await fetch(base + path, { redirect: 'manual' });
    assert.equal(result.status, 301);
    assert.equal(result.headers.get('location'), '/soporte');
    assert.equal(new URL(result.headers.get('location'), base).pathname, '/soporte');
  });
}
for (const path of ['/home', '/pos.html', '/ruta-que-no-existe-seo-20261204']) {
  test(`SPA routing preserved but not indexable ${path}`, async () => {
    const result = await fetch(base + path);
    assert.equal(result.status, 200);
    assert.equal(result.headers.get('x-robots-tag'), 'noindex, follow');
    assert.ok((await result.text()).includes('flutter_bootstrap'));
  });
}
test('registration remains an Astro form and noindex', async () => {
  const result = await fetch(base + '/registro');
  assert.equal(result.status, 200);
  const body = await result.text();
  assert.ok(body.includes('noindex'));
  assert.ok(!body.includes('flutter_bootstrap.js'));
});
